import test from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { mkdtemp, readFile, readdir, rm, symlink, writeFile } from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { createPublicBranding } from '../src/public-branding.mjs';

const CATALOGUE = 'https://www.busconnect.fr/api/networks/logos';
const STAR = 'https://logos.example/star.png?v=1';
const TBM = 'https://logos.example/tbm.png?v=2';
const HOUR = 3_600_000;
const PNG = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+kRZ8AAAAASUVORK5CYII=', 'base64');
const hash = bytes => createHash('sha256').update(bytes).digest('hex');
const thumbnail = bytes => Buffer.concat([Buffer.from('RIFF0000WEBP'), Buffer.from(hash(bytes))]);
const image = (bytes = PNG, type = 'image/png') => new Response(bytes, { headers: { 'content-type': type } });
const json = value => Response.json(value);

async function fixture(t, options = {}) {
  const directory = await mkdtemp(path.join(os.tmpdir(), 'gtfs-branding-'));
  const calls = [];
  let clock = 0, catalogue = { logos: { STAR, tbm: TBM } };
  const sources = new Map([[STAR, () => image()], [TBM, () => image()]]);
  const fetchSource = async (url, init) => {
    calls.push({ url, signal: init.signal });
    if (url === CATALOGUE) return typeof catalogue === 'function' ? catalogue(init) : json(catalogue);
    const source = sources.get(url);
    assert.ok(source, `Unexpected request: ${url}`);
    return source(init);
  };
  const cache = createPublicBranding({ directory, fetchSource, now: () => clock,
    createThumbnail: async bytes => thumbnail(bytes), ...options });
  t.after(async () => { cache.close(); await rm(directory, { recursive: true, force: true }); });
  return { cache, directory, calls, sources, fetchSource,
    setTime(value) { clock = value; }, setCatalogue(value) { catalogue = value; } };
}

test('one coalesced hourly catalogue request mirrors exact configured IDs and visitor reads stay local', async t => {
  const f = await fixture(t);
  const first = f.cache.refresh(['STAR', 'tbm', 'TBM', 'constructor', 'toString']);
  const second = f.cache.refresh(['STAR', 'tbm', 'TBM', 'constructor', 'toString']);
  assert.equal(first, second);
  await Promise.all([first, second]);
  assert.equal(f.calls.filter(call => call.url === CATALOGUE).length, 1);
  assert.equal(f.calls.length, 3);
  const logoPath = f.cache.logoFor('STAR');
  assert.equal(logoPath, `/status/logos/${hash(thumbnail(PNG))}.webp`);
  assert.equal(f.cache.logoFor('tbm'), logoPath);
  for (const id of ['star', 'TBM', 'constructor', 'toString', '__proto__']) assert.equal(f.cache.logoFor(id), null);
  const local = await f.cache.readLogo(logoPath);
  assert.deepEqual(local.bytes, thumbnail(PNG));
  assert.equal(local.contentType, 'image/webp');
  assert.equal(local.etag, `"${hash(thumbnail(PNG))}"`);
  for (let index = 0; index < 5; index++) await f.cache.refresh(['STAR', 'tbm']);
  assert.equal(f.calls.length, 3, 'requests and local reads do not refetch within the hour');
  f.setTime(HOUR);
  await f.cache.refresh(['STAR', 'tbm']);
  assert.equal(f.calls.length, 4, 'unchanged versioned logo URLs reuse local images');
  assert.ok(f.calls.every(call => call.signal instanceof AbortSignal));
});

test('persisted public cache survives restart, contains no upstream URLs, and uses exact prototype-like IDs safely', async t => {
  const f = await fixture(t);
  f.setCatalogue(JSON.parse(`{"logos":{"constructor":"${STAR}","__proto__":"${TBM}","STAR":"${STAR}"}}`));
  await f.cache.refresh(['constructor', 'STAR']);
  const index = await readFile(path.join(f.directory, 'index.json'), 'utf8');
  assert.equal(index.includes('https://'), false);
  const restored = createPublicBranding({ directory: f.directory, now: () => 100,
    fetchSource: () => assert.fail('fresh persisted catalogue must remain local') });
  t.after(() => restored.close());
  const logoPath = restored.logoFor('constructor');
  assert.ok(logoPath);
  assert.deepEqual((await restored.readLogo(logoPath)).bytes, thumbnail(PNG));
  await restored.refresh(['STAR']);
  assert.equal(restored.logoFor('constructor'), null, 'removed configured networks disappear immediately');
});

test('catalogue and image transport failures retain last good logos; recovery and explicit removal work', async t => {
  const f = await fixture(t);
  await f.cache.refresh(['STAR']);
  const oldPath = f.cache.logoFor('STAR');
  f.setCatalogue(() => { throw new Error('network unavailable'); });
  f.setTime(HOUR);
  await f.cache.refresh(['STAR']);
  assert.equal(f.cache.logoFor('STAR'), oldPath);
  const replacement = 'https://logos.example/star.png?v=3';
  f.setCatalogue({ logos: { STAR: replacement } });
  f.sources.set(replacement, () => new Response('', { status: 503 }));
  f.setTime(HOUR * 2);
  await f.cache.refresh(['STAR']);
  assert.equal(f.cache.logoFor('STAR'), oldPath);
  const different = Buffer.concat([PNG, Buffer.from('new-version')]);
  f.sources.set(replacement, () => image(different));
  f.setTime(HOUR * 3);
  await f.cache.refresh(['STAR']);
  assert.notEqual(f.cache.logoFor('STAR'), oldPath);
  assert.deepEqual((await f.cache.readLogo(oldPath)).bytes, thumbnail(PNG), 'old immutable assets remain available for cached pages');
  f.setCatalogue({ logos: { STAR: null } });
  f.setTime(HOUR * 4);
  await f.cache.refresh(['STAR']);
  assert.equal(f.cache.logoFor('STAR'), null);
});

test('an empty successful catalogue can mean a database outage and preserves active last-good logos', async t => {
  const f = await fixture(t);
  await f.cache.refresh(['STAR', 'tbm']);
  const oldPath = f.cache.logoFor('STAR');
  f.setCatalogue({ logos: {} });
  f.setTime(HOUR);
  await f.cache.refresh(['STAR']);
  assert.equal(f.cache.logoFor('STAR'), oldPath);
  assert.equal(f.cache.logoFor('tbm'), null, 'networks removed from the registry are still pruned');
  const stored = JSON.parse(await readFile(path.join(f.directory, 'index.json'), 'utf8'));
  assert.deepEqual(stored.entries.map(entry => entry.networkId), ['STAR']);
});

test('unsafe logo URLs never reach the fetcher and invalid content falls back to initials', async t => {
  const f = await fixture(t);
  const values = ['http://logos.example/star.png', 'https://127.0.0.1/a', 'https://[::1]/a',
    'https://user:password@logos.example/a', 'https://logos.example:444/a', 'https://logos.example/a#hash',
    'https://service.internal/a', 'https://logos.example/a?api_key=private', 'https://logos.example/a?token=private',
    'https://logos.example/a?X-Amz-Signature=private', 42, { url: STAR }];
  for (const [index, value] of values.entries()) {
    f.setCatalogue({ logos: { STAR: value } });
    f.setTime(HOUR * index);
    await f.cache.refresh(['STAR']);
    assert.equal(f.cache.logoFor('STAR'), null);
  }
  assert.ok(f.calls.every(call => call.url === CATALOGUE));
  f.setTime(HOUR * values.length);
  f.setCatalogue({ logos: { STAR } });
  f.sources.set(STAR, () => image(Buffer.from('<html>bad</html>'), 'image/png'));
  await f.cache.refresh(['STAR']);
  assert.equal(f.cache.logoFor('STAR'), null);
});

test('every redirect is validated, at most three hops follow, and redirect bodies are cancelled', async t => {
  const f = await fixture(t);
  let cancelled = 0;
  const redirect = location => new Response(new ReadableStream({ cancel() { cancelled++; } }), {
    status: 302, headers: { location },
  });
  f.sources.set(STAR, () => redirect('/second'));
  f.sources.set('https://logos.example/second', () => redirect('https://127.0.0.1/private'));
  await f.cache.refresh(['STAR']);
  assert.equal(cancelled, 2);
  assert.equal(f.calls.length, 3);
  assert.equal(f.cache.logoFor('STAR'), null);
  f.sources.set(STAR, () => redirect('/second'));
  f.sources.set('https://logos.example/second', () => redirect('/third'));
  f.sources.set('https://logos.example/third', () => redirect('/fourth'));
  f.sources.set('https://logos.example/fourth', () => redirect('/fifth'));
  f.setTime(HOUR);
  await f.cache.refresh(['STAR']);
  assert.equal(f.calls.filter(call => call.url.endsWith('/fifth')).length, 0);
  assert.equal(f.cache.logoFor('STAR'), null);
  f.sources.set('https://logos.example/fourth', () => image());
  f.setTime(HOUR * 2);
  await f.cache.refresh(['STAR']);
  assert.ok(f.cache.logoFor('STAR'), 'three redirects before the successful image are accepted');
});

test('catalogue and image limits apply to advertised length and streamed bodies', async t => {
  const f = await fixture(t);
  const hugeJSON = () => new Response(' ', { headers: { 'content-type': 'application/json', 'content-length': String(128 * 1024 + 1) } });
  f.setCatalogue(hugeJSON);
  await f.cache.refresh(['STAR']);
  assert.equal(f.calls.length, 1);
  assert.equal(f.cache.logoFor('STAR'), null);
  f.setTime(HOUR);
  f.setCatalogue(() => new Response('x'.repeat(128 * 1024 + 1), { headers: { 'content-type': 'application/json' } }));
  await f.cache.refresh(['STAR']);
  assert.equal(f.calls.length, 2);
  f.setCatalogue({ logos: { STAR } });
  f.sources.set(STAR, () => new Response(PNG, { headers: { 'content-type': 'image/png', 'content-length': String(1024 * 1024 + 1) } }));
  f.setTime(HOUR * 2);
  await f.cache.refresh(['STAR']);
  assert.equal(f.cache.logoFor('STAR'), null);
  f.sources.set(STAR, () => image(Buffer.concat([PNG, Buffer.alloc(1024 * 1024)])));
  f.setTime(HOUR * 3);
  await f.cache.refresh(['STAR']);
  assert.equal(f.cache.logoFor('STAR'), null);
});

test('supported formats are identified from both MIME and bytes; SVG entities and HTML are rejected', async t => {
  const f = await fixture(t);
  const images = [
    ['png', 'image/png', PNG],
    ['jpg', 'image/jpeg', Buffer.from([255, 216, 255, 217])],
    ['gif', 'image/gif', Buffer.concat([Buffer.from('GIF89a'), Buffer.alloc(7)])],
    ['webp', 'image/webp', Buffer.from('RIFF0000WEBP')],
    ['svg', 'image/svg+xml', Buffer.from('<?xml version="1.0"?><svg xmlns="http://www.w3.org/2000/svg"><path d="M0 0"/></svg>')],
  ];
  for (const [index, [extension, type, bytes]] of images.entries()) {
    const url = `https://logos.example/logo?v=${index}`;
    f.setCatalogue({ logos: { STAR: url } });
    f.sources.set(url, () => image(bytes, `${type}; charset=utf-8`));
    f.setTime(HOUR * index);
    await f.cache.refresh(['STAR']);
    assert.ok(extension);
    assert.match(f.cache.logoFor('STAR'), /\.webp$/);
    assert.equal((await f.cache.readLogo(f.cache.logoFor('STAR'))).contentType, 'image/webp');
  }
  const invalidSVG = ['<!DOCTYPE svg [<!ENTITY external SYSTEM "file:///etc/passwd">]><svg/>',
    '<html><svg/></html>', '<!ENTITY test "bad"><svg/>'];
  for (const [index, svg] of invalidSVG.entries()) {
    const url = `https://logos.example/invalid?v=${index}`;
    f.setCatalogue({ logos: { STAR: url } });
    f.sources.set(url, () => image(Buffer.from(svg), 'image/svg+xml'));
    f.setTime(HOUR * (index + 10));
    await f.cache.refresh(['STAR']);
    assert.equal(f.cache.logoFor('STAR'), null);
  }
});

test('downloads and conversions run one at a time and close aborts in-flight work', async t => {
  const f = await fixture(t);
  const ids = Array.from({ length: 12 }, (_, index) => `N${index}`);
  const releases = [];
  let running = 0, maximum = 0;
  f.setCatalogue({ logos: Object.fromEntries(ids.map(id => [id, `https://logos.example/${id}.png`])) });
  for (const id of ids) f.sources.set(`https://logos.example/${id}.png`, ({ signal }) => new Promise((resolve, reject) => {
    running++; maximum = Math.max(maximum, running);
    signal.addEventListener('abort', () => { running--; reject(signal.reason); }, { once: true });
    releases.push(() => { running--; resolve(image()); });
  }));
  const refresh = f.cache.refresh(ids);
  while (releases.length < 1) await new Promise(resolve => setImmediate(resolve));
  assert.equal(maximum, 1);
  f.cache.close();
  await refresh;
  assert.equal(running, 0);
  assert.equal(f.calls.length, 2, 'aborted refresh never starts the remaining images');
  f.setTime(HOUR * 2);
  await f.cache.refresh(ids);
  assert.equal(f.calls.length, 2);
});

test('local reads reject traversal, symlinks, oversized files and modified immutable bytes', async t => {
  const f = await fixture(t);
  await f.cache.refresh(['STAR']);
  const logoPath = f.cache.logoFor('STAR');
  for (const invalid of ['../index.json', '/status/logos/../index.json', `${logoPath}?v=1`, '/status/logos/abc.png', null]) {
    assert.equal(await f.cache.readLogo(invalid), null);
  }
  const filename = path.join(f.directory, path.basename(logoPath));
  await writeFile(filename, Buffer.concat([PNG, Buffer.from('tampered')]));
  assert.equal(await f.cache.readLogo(logoPath), null);
  await writeFile(filename, Buffer.alloc(1024 * 1024 + 1));
  assert.equal(await f.cache.readLogo(logoPath), null);
  await rm(filename);
  await symlink(path.join(f.directory, 'index.json'), filename);
  assert.equal(await f.cache.readLogo(logoPath), null);
});

test('orphan retention stays bounded while current logos and newly configured networks are preserved', async t => {
  const f = await fixture(t);
  for (let index = 0; index < 105; index++) {
    const bytes = Buffer.concat([PNG, Buffer.from(`orphan-${index}`)]);
    await writeFile(path.join(f.directory, `${hash(bytes)}.png`), bytes);
  }
  await f.cache.refresh(['STAR']);
  const assets = (await readdir(f.directory)).filter(name => /\.(png|webp)$/.test(name));
  assert.equal(assets.length, 101, 'one current image plus 100 retained orphan assets');
  f.setTime(HOUR);
  await f.cache.refresh(['STAR', 'tbm']);
  assert.ok(f.cache.logoFor('tbm'));
  assert.throws(() => f.cache.refresh(Array.from({ length: 101 }, (_, index) => `N${index}`)), /Invalid branding networks/);
  assert.throws(() => f.cache.refresh(['../STAR']), /Invalid branding networks/);
});

test('unoptimized schema v1 caches are not served or reused even if their hourly TTL is fresh', async t => {
  const f = await fixture(t);
  const oldPath = `/status/logos/${hash(PNG)}.png`;
  await writeFile(path.join(f.directory, path.basename(oldPath)), PNG);
  await writeFile(path.join(f.directory, 'index.json'), JSON.stringify({ schemaVersion: 1, lastAttemptAt: 100,
    entries: [{ networkId: 'STAR', logoPath: oldPath, sourceDigest: hash(STAR) }] }));
  const replacement = createPublicBranding({ directory: f.directory, fetchSource: f.fetchSource, now: () => 200,
    createThumbnail: async bytes => thumbnail(bytes) });
  t.after(() => replacement.close());
  assert.equal(replacement.logoFor('STAR'), null);
  await replacement.refresh(['STAR']);
  assert.match(replacement.logoFor('STAR'), /\.webp$/);
  assert.equal(f.calls.length, 2, 'fresh legacy TTL cannot prevent the first optimized import');
  const stored = JSON.parse(await readFile(path.join(f.directory, 'index.json'), 'utf8'));
  assert.equal(stored.schemaVersion, 2);
  assert.notEqual(stored.entries[0].sourceDigest, hash(STAR), 'source identity includes the thumbnail format version');
});

test('conversion failure retains a previous thumbnail and never publishes the large original image', async t => {
  let rejectConversion = false;
  const f = await fixture(t, { createThumbnail: async bytes => {
    if (rejectConversion) throw new Error('Decoder rejected image');
    return thumbnail(bytes);
  } });
  await f.cache.refresh(['STAR']);
  const previous = f.cache.logoFor('STAR');
  rejectConversion = true;
  f.setTime(HOUR);
  f.setCatalogue({ logos: { STAR: TBM, tbm: TBM } });
  await f.cache.refresh(['STAR', 'tbm']);
  assert.equal(f.cache.logoFor('STAR'), previous);
  assert.equal(f.cache.logoFor('tbm'), null);
  assert.equal((await readdir(f.directory)).filter(name => /\.(png|webp)$/.test(name)).length, 1);
});
