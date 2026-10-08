/**
 * Verifie que le bucket bus-data est accessible (manifest + 1 schedule).
 *
 * Usage: node verify.js
 * Env: SUPABASE_URL (defaut via pilot), NETWORK_ID (defaut STAR)
 */

const fs = require('fs');
const path = require('path');

const PILOT = path.join(__dirname, 'pilot-star.json');
const cfg = fs.existsSync(PILOT) ? JSON.parse(fs.readFileSync(PILOT, 'utf-8')) : {};
const NETWORK_ID = process.env.NETWORK_ID || cfg.networkId || 'STAR';
const SUPABASE_URL = process.env.SUPABASE_URL || 'https://feemilcayxlszizvedii.supabase.co';
const BASE = `${SUPABASE_URL}/storage/v1/object/public/bus-data/${NETWORK_ID}`;

async function check(url, label) {
  const res = await fetch(url);
  console.log(`${label}: HTTP ${res.status} ${res.ok ? 'OK' : 'FAIL'}`);
  if (!res.ok) return null;
  return res.json();
}

async function main() {
  console.log(`🔍 Verification bus-data / ${NETWORK_ID}\n`);
  const manifest = await check(`${BASE}/manifest.json`, 'manifest.json');
  if (!manifest) {
    console.error('\n❌ Bucket absent ou non uploadé. Lance build.js puis upload.js');
    process.exit(1);
  }
  console.log(`   generatedAt: ${manifest.generatedAt}`);
  console.log(`   stops: ${manifest.stopCount}, trips: ${manifest.tripCount ?? '?'}`);

  const localSchedules = path.join(__dirname, 'out', NETWORK_ID, 'schedules');
  if (fs.existsSync(localSchedules)) {
    const sample = fs.readdirSync(localSchedules)[0];
    if (sample) {
      const remote = `${BASE}/schedules/${sample}`;
      await check(remote, `schedules/${sample}`);
    }
  }

  const tripsUrl = `${BASE}/trips`;
  console.log('\n✅ Manifest OK. Dans l\'app (DEBUG) : Profil → Pilote bus STAR');
  console.log(`   URL manifest : ${BASE}/manifest.json`);
}

main().catch(err => {
  console.error(err);
  process.exit(1);
});
