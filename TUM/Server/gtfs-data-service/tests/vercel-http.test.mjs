import test from 'node:test';
import assert from 'node:assert/strict';
import { Readable } from 'node:stream';
import { cloudRequestURL, webRequest } from '../src/vercel-http.mjs';

test('Vercel rewrite preserves public trip identifiers and version parameters', () => {
  const original = '/v1/networks/STAR/trip?tripId=A%2FB%2BC&version=abc';
  assert.equal(cloudRequestURL(original, 'query'), original);
  assert.equal(cloudRequestURL('/api/query?__gtfs_path=networks%2FSTAR%2Ftrip&tripId=A%2FB%2BC&version=abc', 'query'), original);
  assert.equal(cloudRequestURL('/api/query?__gtfs_path=health', 'query'), '/health');
  assert.equal(cloudRequestURL('/api/admin?action=import', 'admin'), '/admin/import');
  assert.equal(cloudRequestURL('/admin/schedule', 'admin'), '/admin/schedule');
  assert.equal(cloudRequestURL('/admin/status?action=status', 'admin'), '/admin/status');
  assert.equal(cloudRequestURL('/health?__gtfs_path=health', 'query'), '/health');
  assert.equal(cloudRequestURL(original + '&__gtfs_path=networks%2FSTAR%2Ftrip', 'query'), original);
  assert.throws(() => cloudRequestURL('/api/admin?action=import&action=cron', 'admin'));
  assert.equal(cloudRequestURL('/api/query?__gtfs_path=networks/OTHER/routes', 'query'), '/v1/networks/OTHER/routes');
  assert.equal(cloudRequestURL('/api/query?__gtfs_path=networks', 'query'), '/v1/networks');
  assert.equal(cloudRequestURL('/v1/networks?__gtfs_path=networks&path=networks', 'query'), '/v1/networks');
  assert.equal(cloudRequestURL('/api/query?__gtfs_path=networks&path=networks', 'query'), '/v1/networks');
  assert.equal(cloudRequestURL('/api/query?__gtfs_path=networks/STAR/manifest&path=networks&path=STAR&path=manifest', 'query'), '/v1/networks/STAR/manifest');
  assert.throws(() => cloudRequestURL('/v1/networks?path=another', 'query'));
  assert.equal(cloudRequestURL('/api/admin?action=network&network_id=SECOND', 'admin'), '/admin/network?network_id=SECOND');
  assert.throws(() => cloudRequestURL('/api/query?__gtfs_path=networks/../routes', 'query'));
});

test('Node request bridge supports parsed JSON and bounded raw request bodies', async () => {
  const parsed = await webRequest({ method: 'PUT', headers: { 'content-type': 'application/json' }, body: { enabled: true, intervalMinutes: 360 } }, '/admin/schedule');
  assert.deepEqual(await parsed.json(), { enabled: true, intervalMinutes: 360 });
  const raw = Object.assign(Readable.from([Buffer.from('{}')]), { method: 'POST', headers: { 'content-type': 'application/json' } });
  assert.deepEqual(await (await webRequest(raw, '/admin/import')).json(), {});
  await assert.rejects(webRequest({ method: 'POST', headers: {}, body: 'x'.repeat(4097) }, '/admin/import'), /Body too large/);
  const excessive = Object.assign(Readable.from([Buffer.alloc(4097)]), { method: 'POST', headers: {} });
  await assert.rejects(webRequest(excessive, '/admin/import'), /Body too large/);
});
