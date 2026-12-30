// Makes the App Store profile that testflight.yml signs Slashloop with, and
// installs it where Xcode looks. `--check` stops before making anything: it
// only confirms the key works and the App ID and a certificate are there.
import { createPrivateKey, sign } from 'node:crypto';
import { mkdir, writeFile } from 'node:fs/promises';
import { homedir } from 'node:os';
import { join } from 'node:path';

const BUNDLE_ID = 'dev.slashloop.app';
// Its own name, so a profile made by hand is never replaced.
const PROFILE_NAME = 'Slashloop CI App Store';
const API = 'https://api.appstoreconnect.apple.com';

const keyId = process.env.APP_STORE_CONNECT_KEY_ID;
const issuer = process.env.APP_STORE_CONNECT_ISSUER_ID;
const key = Buffer.from(process.env.APP_STORE_CONNECT_API_KEY_BASE64 ?? '', 'base64').toString('utf8');
if (!keyId || !issuer || !key) throw new Error('App Store Connect API credentials are missing');
if (!key.includes('BEGIN PRIVATE KEY')) throw new Error('APP_STORE_CONNECT_API_KEY_BASE64 is not a base64-encoded .p8 file');

const b64url = (value) => Buffer.from(value).toString('base64url');

function token() {
  const now = Math.floor(Date.now() / 1000);
  const head = b64url(JSON.stringify({ alg: 'ES256', kid: keyId, typ: 'JWT' }));
  const body = b64url(JSON.stringify({ iss: issuer, iat: now, exp: now + 600, aud: 'appstoreconnect-v1' }));
  const signature = sign('sha256', Buffer.from(`${head}.${body}`), { key: createPrivateKey(key), dsaEncoding: 'ieee-p1363' });
  return `${head}.${body}.${b64url(signature)}`;
}

async function asc(method, path, body) {
  const response = await fetch(API + path, {
    method,
    headers: { Authorization: `Bearer ${token()}`, 'Content-Type': 'application/json' },
    body: body && JSON.stringify(body),
  });
  const text = await response.text();
  if (response.status === 401) throw new Error('App Store Connect refused the key: the key ID, issuer ID and .p8 file must belong together');
  if (!response.ok) throw new Error(`${method} ${path} -> ${response.status}: ${text}`);
  return text ? JSON.parse(text) : {};
}

const bundles = await asc('GET', `/v1/bundleIds?filter[identifier]=${BUNDLE_ID}&limit=20`);
const bundle = bundles.data.find((item) => item.attributes.identifier === BUNDLE_ID);
if (!bundle) throw new Error(`${BUNDLE_ID} is not an App ID on this key's Apple team`);

const certificates = await asc('GET', '/v1/certificates?filter[certificateType]=DISTRIBUTION,IOS_DISTRIBUTION&limit=50');
const valid = certificates.data.filter((item) => Date.parse(item.attributes.expirationDate) > Date.now());
if (!valid.length) throw new Error('No valid Apple Distribution certificate on the team');
console.log(`${BUNDLE_ID} found, ${valid.length} valid distribution certificate(s)`);

if (!process.argv.includes('--check')) {
  const existing = await asc('GET', `/v1/profiles?filter[name]=${encodeURIComponent(PROFILE_NAME)}&limit=20`);
  for (const profile of existing.data.filter((item) => item.attributes.name === PROFILE_NAME)) {
    await asc('DELETE', `/v1/profiles/${profile.id}`);
  }
  const created = await asc('POST', '/v1/profiles', {
    data: {
      type: 'profiles',
      attributes: { name: PROFILE_NAME, profileType: 'IOS_APP_STORE' },
      relationships: {
        bundleId: { data: { type: 'bundleIds', id: bundle.id } },
        certificates: { data: valid.map((item) => ({ type: 'certificates', id: item.id })) },
      },
    },
  });
  const { uuid, profileContent } = created.data.attributes;
  const directory = join(homedir(), 'Library/MobileDevice/Provisioning Profiles');
  await mkdir(directory, { recursive: true });
  const file = join(directory, `${uuid}.mobileprovision`);
  await writeFile(file, Buffer.from(profileContent, 'base64'));
  if (process.env.GITHUB_ENV) {
    await writeFile(process.env.GITHUB_ENV, `PROFILE_NAME=${PROFILE_NAME}\nPROFILE_FILE=${file}\n`, { flag: 'a' });
  }
  console.log(`Installed "${PROFILE_NAME}" (${uuid})`);
}
