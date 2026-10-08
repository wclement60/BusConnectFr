import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const CHILD = fileURLToPath(new URL('./public-logo-thumbnail-child.mjs', import.meta.url));
const MAX_INPUT = 1024 * 1024;
export const MAX_THUMBNAIL_BYTES = 64 * 1024;
export const THUMBNAIL_VERSION = 'webp160-v2';
const failed = () => new Error('Public logo thumbnail conversion failed');

/** Decode untrusted image pixels away from the API event loop and import worker. */
export async function createLogoThumbnail(bytes, { signal, timeoutMs = 10_000, spawnProcess = spawn } = {}) {
  if (!Buffer.isBuffer(bytes) || bytes.length < 1 || bytes.length > MAX_INPUT
      || !Number.isSafeInteger(timeoutMs) || timeoutMs < 1 || timeoutMs > 10_000) throw new TypeError('Invalid public logo thumbnail input');
  signal?.throwIfAborted();
  const child = spawnProcess(process.execPath, ['--max-old-space-size=128', CHILD], {
    env: { PATH: process.env.PATH ?? '', LANG: 'C.UTF-8', TZ: 'UTC', UV_THREADPOOL_SIZE: '1', VIPS_CONCURRENCY: '1' },
    stdio: ['pipe', 'pipe', 'ignore'],
  });
  return new Promise((resolve, reject) => {
    const chunks = [];
    let size = 0, error, ended = false;
    const stop = reason => {
      if (ended || error) return;
      error = reason;
      child.kill('SIGKILL');
    };
    const abort = () => stop(signal.reason ?? failed());
    const timer = setTimeout(() => stop(new Error('Public logo thumbnail conversion timed out')), timeoutMs);
    timer.unref?.();
    signal?.addEventListener('abort', abort, { once: true });
    child.stdout.on('data', chunk => {
      if (error || ended) return;
      size += chunk.length;
      if (size > MAX_THUMBNAIL_BYTES) return stop(failed());
      chunks.push(chunk);
    });
    child.stdout.once('error', () => stop(failed()));
    child.stdin.once('error', () => stop(failed()));
    child.once('error', () => stop(failed()));
    child.once('close', (code, exitSignal) => {
      ended = true;
      clearTimeout(timer);
      signal?.removeEventListener('abort', abort);
      if (error) return reject(error);
      const output = Buffer.concat(chunks, size);
      if (code !== 0 || exitSignal || output.length < 12 || output.toString('ascii', 0, 4) !== 'RIFF'
          || output.toString('ascii', 8, 12) !== 'WEBP') return reject(failed());
      resolve(output);
    });
    child.stdin.end(bytes);
    if (signal?.aborted) abort();
  });
}
