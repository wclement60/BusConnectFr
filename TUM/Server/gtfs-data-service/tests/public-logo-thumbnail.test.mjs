import test from 'node:test';
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import sharp from 'sharp';
import { createLogoThumbnail, MAX_THUMBNAIL_BYTES } from '../src/public-logo-thumbnail.mjs';

const svg = (width, height) => Buffer.from(`<svg xmlns="http://www.w3.org/2000/svg" width="${width}" height="${height}"><rect x="0" y="0" width="50%" height="100%" fill="#1288b5"/></svg>`);

test('large public logos become small transparent WebP thumbnails inside 160 pixels', async () => {
  const source = await sharp(svg(3840, 3781)).png().toBuffer();
  const result = await createLogoThumbnail(source);
  const metadata = await sharp(result).metadata();
  assert.equal(metadata.format, 'webp');
  assert.equal(metadata.width, 160);
  assert.ok(metadata.height <= 160 && metadata.height >= 157);
  assert.equal(metadata.hasAlpha, true);
  assert.ok(result.length < 12_500);
});

test('small logos are not enlarged and source metadata is removed', async () => {
  const source = await sharp(svg(17, 9)).png().withMetadata({ density: 144 }).toBuffer();
  const result = await createLogoThumbnail(source);
  const metadata = await sharp(result).metadata();
  assert.equal(metadata.width, 17);
  assert.equal(metadata.height, 9);
  assert.equal(metadata.exif, undefined);
  assert.equal(metadata.icc, undefined);
});

test('PNG, JPEG, WebP, GIF and SVG sources all produce static WebP', async () => {
  const sources = [svg(480, 240)];
  for (const format of ['png', 'jpeg', 'webp', 'gif']) sources.push(await sharp(svg(480, 240)).toFormat(format).toBuffer());
  for (const source of sources) {
    const result = await createLogoThumbnail(source);
    const metadata = await sharp(result).metadata();
    assert.equal(metadata.format, 'webp');
    assert.equal(metadata.width, 160);
    assert.equal(metadata.height, 80);
    assert.equal(metadata.pages, undefined);
  }
});

test('oversized dimensions, corrupt images and excessive input bytes never produce a thumbnail', async () => {
  await assert.rejects(createLogoThumbnail(svg(4001, 4000)), /conversion failed/);
  await assert.rejects(createLogoThumbnail(Buffer.from('not an image')), /conversion failed/);
  const source = await sharp(svg(640, 480)).png().toBuffer();
  await assert.rejects(createLogoThumbnail(source.subarray(0, 40)), /conversion failed/);
  await assert.rejects(createLogoThumbnail(Buffer.alloc(1024 * 1024 + 1)), /Invalid public logo thumbnail input/);
});

test('timeout and shutdown kill the decoder process and do not inherit service credentials', async () => {
  const children = [];
  const spawnSlow = (_execPath, args, options) => {
    assert.deepEqual(args.slice(0, 1), ['--max-old-space-size=128']);
    assert.deepEqual(Object.keys(options.env).sort(), ['LANG', 'PATH', 'TZ', 'UV_THREADPOOL_SIZE', 'VIPS_CONCURRENCY']);
    const child = spawn(process.execPath, ['-e', 'process.stdin.resume(); setInterval(() => {}, 1000);'], options);
    children.push(child);
    return child;
  };
  await assert.rejects(createLogoThumbnail(svg(20, 20), { timeoutMs: 30, spawnProcess: spawnSlow }), /timed out/);
  assert.equal(children[0].signalCode, 'SIGKILL');
  const controller = new AbortController();
  const work = createLogoThumbnail(svg(20, 20), { signal: controller.signal, spawnProcess: spawnSlow });
  controller.abort(new Error('Service closed'));
  await assert.rejects(work, /Service closed/);
  assert.equal(children[1].signalCode, 'SIGKILL');
});

test('decoder output is bounded and malformed output is never accepted', async () => {
  const outputWorker = script => (_execPath, _args, options) => spawn(process.execPath, ['-e', script], options);
  await assert.rejects(createLogoThumbnail(svg(20, 20), {
    spawnProcess: outputWorker(`process.stdin.resume(); process.stdout.write(Buffer.alloc(${MAX_THUMBNAIL_BYTES + 1}));`),
  }), /conversion failed/);
  await assert.rejects(createLogoThumbnail(svg(20, 20), {
    spawnProcess: outputWorker('process.stdin.resume(); process.stdout.write("bad output");'),
  }), /conversion failed/);
});
