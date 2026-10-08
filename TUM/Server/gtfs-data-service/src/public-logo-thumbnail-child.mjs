import sharp from 'sharp';

// One short-lived process owns decoder memory. No parent credentials, file
// paths, GTFS stores or database handles are passed into it.
sharp.cache(false);
sharp.concurrency(1);

try {
  const chunks = [];
  let size = 0;
  for await (const chunk of process.stdin) {
    size += chunk.length;
    if (size > 1024 * 1024) throw new Error('Image exceeds limit');
    chunks.push(chunk);
  }
  if (!size) throw new Error('Empty image');
  const output = await sharp(Buffer.concat(chunks, size), {
    limitInputPixels: 16_000_000, failOn: 'warning', sequentialRead: true, animated: false,
  }).rotate().resize({ width: 160, height: 160, fit: 'inside', withoutEnlargement: true })
    .webp({ quality: 85 }).toBuffer();
  if (output.length > 64 * 1024) throw new Error('Thumbnail exceeds limit');
  process.stdout.write(output);
} catch {
  // Errors stay generic: never write source bytes or decoder details to logs.
  process.exitCode = 1;
}
