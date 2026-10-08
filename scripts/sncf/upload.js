/**
 * Pipeline SNCF — etape 2 : upload
 *
 * Pousse le contenu de ./out vers un bucket Supabase Storage public (sncf-data) :
 *   sncf_lines.json, sncf_stations.json, lines/<hash>.json
 *
 * Usage: node upload.js
 * Env (obligatoires) :
 *   SUPABASE_URL          ex: https://feemilcayxlszizvedii.supabase.co
 *   SUPABASE_SERVICE_KEY  cle service_role (jamais cote client)
 * Env (optionnels) :
 *   BUCKET    (defaut : sncf-data)
 *   OUT_DIR   (defaut : ./out)
 *   CONCURRENCY (defaut : 16)
 */

const fs = require('fs');
const path = require('path');
const { createClient } = require('@supabase/supabase-js');

const SUPABASE_URL = process.env.SUPABASE_URL;
const SUPABASE_SERVICE_KEY = process.env.SUPABASE_SERVICE_KEY;
const BUCKET = process.env.BUCKET || 'sncf-data';
const OUT_DIR = process.env.OUT_DIR || path.join(__dirname, 'out');
const CONCURRENCY = parseInt(process.env.CONCURRENCY || '16', 10);

if (!SUPABASE_URL || !SUPABASE_SERVICE_KEY) {
  console.error('❌ SUPABASE_URL et SUPABASE_SERVICE_KEY sont requis.');
  process.exit(1);
}

const supabase = createClient(SUPABASE_URL, SUPABASE_SERVICE_KEY, {
  auth: { persistSession: false },
});

async function ensureBucket() {
  const { data: buckets } = await supabase.storage.listBuckets();
  const exists = (buckets || []).some(b => b.name === BUCKET);
  if (!exists) {
    console.log(`📦 Creation du bucket public "${BUCKET}"...`);
    const { error } = await supabase.storage.createBucket(BUCKET, { public: true });
    if (error) throw new Error(`Creation bucket echouee : ${error.message}`);
  }
}

function collectFiles() {
  const files = [];
  for (const name of ['sncf_lines.json', 'sncf_stations.json']) {
    const p = path.join(OUT_DIR, name);
    if (fs.existsSync(p)) files.push({ local: p, remote: name });
  }
  const linesDir = path.join(OUT_DIR, 'lines');
  if (fs.existsSync(linesDir)) {
    for (const f of fs.readdirSync(linesDir)) {
      if (f.endsWith('.json')) files.push({ local: path.join(linesDir, f), remote: `lines/${f}` });
    }
  }
  return files;
}

async function uploadOne({ local, remote }) {
  const body = fs.readFileSync(local);
  const { error } = await supabase.storage.from(BUCKET).upload(remote, body, {
    contentType: 'application/json',
    upsert: true,
    cacheControl: '3600',
  });
  if (error) throw new Error(`${remote}: ${error.message}`);
}

async function runPool(items, worker, concurrency) {
  let index = 0;
  let done = 0;
  const failures = [];
  async function next() {
    while (index < items.length) {
      const i = index++;
      try {
        await worker(items[i]);
      } catch (e) {
        failures.push(e.message);
      }
      done++;
      if (done % 100 === 0 || done === items.length) {
        console.log(`  ${done}/${items.length}`);
      }
    }
  }
  await Promise.all(Array.from({ length: Math.min(concurrency, items.length) }, next));
  return failures;
}

async function main() {
  console.log(`⬆️  Upload vers Supabase Storage (bucket "${BUCKET}")...`);
  await ensureBucket();

  const files = collectFiles();
  if (files.length === 0) {
    console.error('❌ Aucun fichier dans OUT_DIR. Lance d\'abord "node build.js".');
    process.exit(1);
  }
  console.log(`    ${files.length} fichiers a uploader`);

  const failures = await runPool(files, uploadOne, CONCURRENCY);
  if (failures.length > 0) {
    console.error(`❌ ${failures.length} echecs :`);
    failures.slice(0, 10).forEach(f => console.error('   - ' + f));
    process.exit(1);
  }
  console.log(`\n✅ ${files.length} fichiers uploades dans "${BUCKET}".`);
}

main().catch(err => {
  console.error('❌ Echec de l\'upload :', err);
  process.exit(1);
});
