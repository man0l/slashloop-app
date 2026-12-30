// Checks the App Store Connect key testflight.yml signs and uploads with, and
// hands the workflow the Apple team Slashloop belongs to (TEAM_ID).
import { createPrivateKey, sign } from 'node:crypto';
import { appendFile } from 'node:fs/promises';

const BUNDLE_ID = 'dev.slashloop.app';

const keyId = process.env.APP_STORE_CONNECT_KEY_ID?.trim();
const issuer = process.env.APP_STORE_CONNECT_ISSUER_ID?.trim();
const pem = process.env.APP_STORE_CONNECT_API_KEY ?? '';
if (!pem.includes('BEGIN PRIVATE KEY') || !pem.includes('END PRIVATE KEY')) {
  throw new Error('APP_STORE_CONNECT_API_KEY must be the whole text of the .p8 file, BEGIN and END lines included');
}

const b64url = (value) => Buffer.from(value).toString('base64url');
const now = Math.floor(Date.now() / 1000);
const head = b64url(JSON.stringify({ alg: 'ES256', kid: keyId, typ: 'JWT' }));
const body = b64url(JSON.stringify({ iss: issuer, iat: now, exp: now + 600, aud: 'appstoreconnect-v1' }));
const signature = sign('sha256', Buffer.from(`${head}.${body}`), { key: createPrivateKey(pem), dsaEncoding: 'ieee-p1363' });

const response = await fetch(`https://api.appstoreconnect.apple.com/v1/bundleIds?filter[identifier]=${BUNDLE_ID}&limit=20`, {
  headers: { Authorization: `Bearer ${head}.${body}.${b64url(signature)}` },
});
if (response.status === 401) throw new Error('App Store Connect refused the key: the key ID, issuer ID and .p8 file must belong together');
if (response.status === 403) throw new Error('App Store Connect says this key may not see App IDs: it needs the Admin role');
if (!response.ok) throw new Error(`App Store Connect answered ${response.status}: ${await response.text()}`);

const app = (await response.json()).data.find((item) => item.attributes.identifier === BUNDLE_ID);
if (!app) throw new Error(`${BUNDLE_ID} is not an App ID on this key's Apple team`);

if (process.env.GITHUB_ENV) await appendFile(process.env.GITHUB_ENV, `TEAM_ID=${app.attributes.seedId}\n`);
console.log(`The key works and ${BUNDLE_ID} is on its team`);
