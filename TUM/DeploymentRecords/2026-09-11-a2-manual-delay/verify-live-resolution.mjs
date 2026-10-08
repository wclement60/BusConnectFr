// Read-only verification of the actual resolver against public schedule data.
// Uses the app's public anon key in memory. Never creates inbox rows or sends push.
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { stripTypeScriptTypes } from 'node:module';

const config = await readFile(new URL('../../Core/Config.swift', import.meta.url), 'utf8');
const base = config.match(/supabaseURL\s*=\s*"([^"]+)"/)[1];
const anonKey = config.match(/supabaseAnonKey\s*=\s*"([^"]+)"/)[1];
const allowedTables = new Set(['trips', 'cityway_vj_trip_map', 'agency', 'routes']);
const database = {
  from(table) {
    assert.ok(allowedTables.has(table), `Unexpected table: ${table}`);
    const query = new URLSearchParams();
    return {
      select(value) { query.set('select', value); return this; },
      eq(key, value) { query.set(key, `eq.${value}`); return this; },
      limit(value) { query.set('limit', value); return this; },
      async then(resolve, reject) {
        try {
          const response = await fetch(`${base}/rest/v1/${table}?${query}`, {
            headers: { apikey: anonKey, Authorization: `Bearer ${anonKey}` },
            signal: AbortSignal.timeout(15000),
          });
          const body = await response.json();
          return resolve(response.ok ? { data: body, error: null } : { data: null, error: body });
        } catch (error) { return reject(error); }
      },
    };
  },
};

const source = await readFile(process.argv[2], 'utf8');
const js = stripTypeScriptTypes(source.replace(/^import[^\n]+\n/gm, ''));
const { resolveTripDelayContext } = await import(`data:text/javascript;base64,${Buffer.from(js).toString('base64')}`);
for (const [tripId, expected] of [
  ['125793054', { routeId: 'A2', departureTime: '16:17', fromStop: 'Collège Aubrac', toStop: 'Gare' }],
  ['125793055', { routeId: 'A2', departureTime: '16:48', fromStop: 'Gare', toStop: 'Collège Aubrac' }],
]) {
  const started = Date.now();
  const context = await resolveTripDelayContext(database, tripId, 'TOHM', '2026-09-11');
  assert.deepEqual(context, expected);
  console.log(JSON.stringify({ tripId, ...context, elapsedMs: Date.now() - started, readOnly: true }));
}
