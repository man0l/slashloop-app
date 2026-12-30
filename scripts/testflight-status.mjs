// Waits until Apple has a build ready for testers. Read-only.
import { createPrivateKey, sign } from 'node:crypto';

const wanted = process.env.BUILD;
const b64url = (value) => Buffer.from(value).toString('base64url');

async function get(path) {
  const now = Math.floor(Date.now() / 1000);
  const head = b64url(JSON.stringify({ alg: 'ES256', kid: process.env.APP_STORE_CONNECT_KEY_ID.trim(), typ: 'JWT' }));
  const body = b64url(JSON.stringify({ iss: process.env.APP_STORE_CONNECT_ISSUER_ID.trim(), iat: now, exp: now + 300, aud: 'appstoreconnect-v1' }));
  const signature = sign('sha256', Buffer.from(`${head}.${body}`), { key: createPrivateKey(process.env.APP_STORE_CONNECT_API_KEY), dsaEncoding: 'ieee-p1363' });
  const response = await fetch(`https://api.appstoreconnect.apple.com${path}`, { headers: { Authorization: `Bearer ${head}.${body}.${b64url(signature)}` } });
  if (!response.ok) throw new Error(`${path} -> ${response.status}: ${await response.text()}`);
  return response.json();
}

const app = (await get('/v1/apps?filter[bundleId]=dev.slashloop.app')).data[0];
let last;
for (const end = Date.now() + 50 * 60_000; Date.now() < end; await new Promise((done) => setTimeout(done, 30_000))) {
  const found = await get(`/v1/builds?filter[app]=${app.id}&filter[version]=${wanted}&include=buildBetaDetail`);
  const processing = found.data[0]?.attributes.processingState ?? 'NOT LISTED';
  const testing = found.included?.[0]?.attributes.internalBuildState ?? '-';
  const state = `STATE build ${wanted}: processing=${processing} testing=${testing}`;
  if (state !== last) console.log(new Date().toISOString(), state);
  last = state;
  if (testing === 'IN_BETA_TESTING' || ['FAILED', 'INVALID'].includes(processing)) process.exit(0);
}
console.log('STATE gave up waiting');
