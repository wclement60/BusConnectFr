import { readFile, mkdir, mkdtemp, rm } from 'node:fs/promises';
import path from 'node:path';
import { parseArgs } from 'node:util';
import { setTimeout as delay } from 'node:timers/promises';
import { importGtfs } from './importer.mjs';
import { downloadGtfs } from './download.mjs';
import { createApiServer } from './api.mjs';

const { values, positionals } = parseArgs({ allowPositionals: true, options: {
  config: { type: 'string' }, zip: { type: 'string' }, data: { type: 'string', default: 'data/STAR' },
  network: { type: 'string', default: 'STAR' }, host: { type: 'string', default: '127.0.0.1' },
  port: { type: 'string', default: '8787' }, help: { type: 'boolean', short: 'h' },
  'interval-minutes': { type: 'string', default: '360' },
} });

async function main() {
  const command = positionals[0];
  if (values.help || !command) {
    console.log('Local GTFS prototype (Node 24)\n' +
      '  node src/cli.mjs import --config configurations/star.json [--zip /path/feed.zip] [--data data/STAR]\n' +
      '  node src/cli.mjs watch --config configurations/star.json [--interval-minutes 360]\n' +
      '  node src/cli.mjs serve [--network STAR] [--data data/STAR] [--port 8787]\n' +
      'Only local read-only HTTP serving; imports never connect to Supabase.');
    return;
  }
  const dataDir = path.resolve(values.data);
  if (command === 'import' || command === 'watch') {
    const config = values.config ? JSON.parse(await readFile(values.config, 'utf8')) : { networkId: values.network };
    if (typeof config.networkId !== 'string' || !/^[A-Za-z0-9_.-]{1,64}$/.test(config.networkId)) throw new Error('Invalid networkId');
    if (!values.zip && !config.sourceUrl) throw new Error('--zip or a sourceUrl in --config is required');
    const run = async () => {
      await mkdir(dataDir, { recursive: true });
      const temp = await mkdtemp(path.join(dataDir, '.download-'));
      try {
      const zipPath = values.zip ? path.resolve(values.zip) : path.join(temp, 'feed.zip');
      const startedAt = performance.now();
      if (!values.zip) {
        console.log(JSON.stringify({ phase: 'download', networkId: config.networkId }));
        const result = await downloadGtfs(config.sourceUrl, zipPath, {});
        console.log(JSON.stringify({ phase: 'download_complete', bytes: result.bytes }));
      }
      console.log(JSON.stringify({ phase: 'import', networkId: config.networkId }));
      const manifest = await importGtfs({ zipPath, dataDir, networkId: config.networkId, sourceUrl: config.sourceUrl ?? null });
      console.log(JSON.stringify({ phase: 'complete', elapsedSeconds: Math.round((performance.now() - startedAt) / 100) / 10,
        ...manifest }, null, 2));
      } finally { await rm(temp, { recursive: true, force: true }); }
    };
    if (command === 'import') await run();
    else {
      const interval = Number(values['interval-minutes']);
      if (!Number.isFinite(interval) || interval < 5 || interval > 10080) throw new Error('interval-minutes must be between 5 and 10080');
      const stop = new AbortController();
      // Finish an active import before stopping, so its lock is released cleanly.
      const onSignal = () => stop.abort();
      process.on('SIGINT', onSignal);
      process.on('SIGTERM', onSignal);
      try {
        while (!stop.signal.aborted) {
          try { await run(); }
          catch (err) { console.error(JSON.stringify({ phase: 'failed', message: err.message })); }
          if (!stop.signal.aborted) await delay(interval * 60000, undefined, { signal: stop.signal }).catch(err => {
            if (err.name !== 'AbortError') throw err;
          });
        }
      } finally {
        process.off('SIGINT', onSignal);
        process.off('SIGTERM', onSignal);
      }
    }
  } else if (command === 'serve') {
    const port = Number(values.port);
    if (!Number.isInteger(port) || port < 1 || port > 65535) throw new Error('Invalid port');
    // This first prototype has no public hosting/auth configuration.
    if (!['127.0.0.1', '::1', 'localhost'].includes(values.host)) throw new Error('Local prototype: use a loopback host');
    const server = createApiServer({ dataDir, networkId: values.network });
    server.on('error', (err) => { console.error(err.message); process.exitCode = 1; });
    server.listen(port, values.host, () => {
      const hostname = values.host === '::1' ? '[::1]' : values.host;
      console.log(`Test des horaires : http://${hostname}:${port}/test`);
      console.log(`Local GTFS API: http://${hostname}:${port}/v1/networks/${values.network}/manifest`);
    });
    for (const signal of ['SIGINT', 'SIGTERM']) process.once(signal, () => server.close());
  } else throw new Error(`Unknown command: ${command}`);
}
await main().catch((err) => { console.error(`GTFS prototype: ${err.message}`); process.exitCode = 1; });
