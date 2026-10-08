/**
 * Pipeline bus — upload
 *
 * Pousse ./out/{NETWORK_ID}/ vers le bucket Supabase Storage public bus-data.
 * Cree le bucket automatiquement s'il n'existe pas.
 *
 * Usage: node upload.js
 * Env (obligatoires) :
 *   SUPABASE_URL, SUPABASE_SERVICE_KEY
 * Env (optionnels) :
 *   NETWORK_ID, BUCKET (defaut bus-data), OUT_DIR, CONCURRENCY (defaut 24)
 *   SKIP_IF_UNCHANGED=1  → skip upload si gtfsHash identique (CI quotidien)
 *   FORCE_UPLOAD=1       → upload meme si hash identique
 */

const fs = require('fs');
const path = require('path');
const { createClient } = require('@supabase/supabase-js');

const SUPABASE_URL = process.env.SUPABASE_URL;
const SUPABASE_SERVICE_KEY = process.env.SUPABASE_SERVICE_KEY;
const BUCKET = process.env.BUCKET || 'bus-data';
const OUT_DIR = process.env.OUT_DIR || path.join(__dirname, 'out');
const CONCURRENCY = parseInt(process.env.CONCURRENCY || '24', 10);
const SKIP_IF_UNCHANGED = process.env.SKIP_IF_UNCHANGED === '1' || process.env.SKIP_IF_UNCHANGED === 'true';
const FORCE_UPLOAD = process.env.FORCE_UPLOAD === '1' || process.env.FORCE_UPLOAD === 'true';

const PILOT_CONFIG = process.env.PILOT_CONFIG || path.join(__dirname, 'pilot-star.json');
function networkId() {
  if (process.env.NETWORK_ID) return process.env.NETWORK_ID;
  if (fs.existsSync(PILOT_CONFIG)) {
    return JSON.parse(fs.readFileSync(PILOT_CONFIG, 'utf-8')).networkId;
  }
  return 'STAR';
}

const NETWORK_ID = networkId();

if (!SUPABASE_URL || !SUPABASE_SERVICE_KEY) {
  console.error('❌ SUPABASE_URL et SUPABASE_SERVICE_KEY sont requis.');
  process.exit(1);
}

const supabase = createClient(SUPABASE_URL, SUPABASE_SERVICE_KEY, {
  auth: { persistSession: false },
});

async function ensureBucket() {
  const { data: buckets, error: listErr } = await supabase.storage.listBuckets();
  if (listErr) throw new Error(`List buckets echoue : ${listErr.message}`);

  const existing = (buckets || []).find(b => b.name === BUCKET);
  if (!existing) {
    console.log(`📦 Creation du bucket public "${BUCKET}"...`);
    const { error } = await supabase.storage.createBucket(BUCKET, { public: true });
    if (error) throw new Error(`Creation bucket echouee : ${error.message}`);
    return;
  }

  if (!existing.public) {
    console.log(`📦 Bucket "${BUCKET}" existe — passage en public...`);
    const { error } = await supabase.storage.updateBucket(BUCKET, { public: true });
    if (error) throw new Error(`Mise a jour bucket echouee : ${error.message}`);
  }
}

async function fetchRemoteGtfsHash() {
  const url = `${SUPABASE_URL}/storage/v1/object/public/${BUCKET}/${NETWORK_ID}/manifest.json`;
  try {
    const res = await fetch(url, { cache: 'no-store' });
    if (!res.ok) return null;
    const json = await res.json();
    return json.gtfsHash || null;
  } catch {
    return null;
  }
}

function readLocalManifest(sourceDir) {
  const p = path.join(sourceDir, 'manifest.json');
  if (!fs.existsSync(p)) return null;
  return JSON.parse(fs.readFileSync(p, 'utf-8'));
}

function collectFiles(dir, prefix = '') {
  const files = [];
  for (const name of fs.readdirSync(dir)) {
    const local = path.join(dir, name);
    const remote = prefix ? `${prefix}/${name}` : name;
    if (fs.statSync(local).isDirectory()) {
      files.push(...collectFiles(local, remote));
    } else if (name.endsWith('.json')) {
      files.push({ local, remote });
    }
  }
  return files;
}

/** manifest.json en dernier → l'app ne voit jamais une version partielle. */
function sortUploadOrder(files, networkId) {
  const manifestRemote = `${networkId}/manifest.json`;
  return files.sort((a, b) => {
    if (a.remote === manifestRemote) return 1;
    if (b.remote === manifestRemote) return -1;
    return a.remote.localeCompare(b.remote);
  });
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
      if (done % 500 === 0 || done === items.length) {
        console.log(`  ${done}/${items.length}`);
      }
    }
  }
  await Promise.all(Array.from({ length: Math.min(concurrency, items.length) }, next));
  return failures;
}

async function main() {
  const sourceDir = path.join(OUT_DIR, NETWORK_ID);
  if (!fs.existsSync(sourceDir)) {
    console.error(`❌ Dossier introuvable : ${sourceDir}. Lance d'abord "node build.js".`);
    process.exit(1);
  }

  const localManifest = readLocalManifest(sourceDir);
  if (!localManifest?.gtfsHash) {
    console.error('❌ manifest.json local invalide (gtfsHash manquant).');
    process.exit(1);
  }

  await ensureBucket();

  if (SKIP_IF_UNCHANGED && !FORCE_UPLOAD) {
    const remoteHash = await fetchRemoteGtfsHash();
    if (remoteHash && remoteHash === localManifest.gtfsHash) {
      console.log(`⏭️  GTFS inchange (hash ${remoteHash}) — upload ignore.`);
      console.log(`   ${SUPABASE_URL}/storage/v1/object/public/${BUCKET}/${NETWORK_ID}/manifest.json`);
      return;
    }
    if (remoteHash) {
      console.log(`   GTFS change : ${remoteHash} → ${localManifest.gtfsHash}`);
    } else {
      console.log('   Premier deploy ou manifest absent — upload complet.');
    }
  }

  let files = collectFiles(sourceDir, NETWORK_ID);
  files = sortUploadOrder(files, NETWORK_ID);

  console.log(`⬆️  Upload ${NETWORK_ID} → bucket "${BUCKET}" (${files.length} fichiers)...`);

  const failures = await runPool(files, uploadOne, CONCURRENCY);
  if (failures.length > 0) {
    console.error(`❌ ${failures.length} echecs :`);
    failures.slice(0, 10).forEach(f => console.error('   - ' + f));
    process.exit(1);
  }
  console.log(`\n✅ ${files.length} fichiers uploades.`);
  console.log(`   ${SUPABASE_URL}/storage/v1/object/public/${BUCKET}/${NETWORK_ID}/manifest.json`);
}

main().catch(err => {
  console.error('❌ Echec upload :', err);
  process.exit(1);
});
