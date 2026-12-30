// Prints how far Apple is with the latest TestFlight builds. Read-only.
import { createPrivateKey, sign } from 'node:crypto';

const keyId = process.env.APP_STORE_CONNECT_KEY_ID.trim();
const issuer = process.env.APP_STORE_CONNECT_ISSUER_ID.trim();
const b64url = (value) => Buffer.from(value).toString('base64url');
const now = Math.floor(Date.now() / 1000);
const head = b64url(JSON.stringify({ alg: 'ES256', kid: keyId, typ: 'JWT' }));
const body = b64url(JSON.stringify({ iss: issuer, iat: now, exp: now + 600, aud: 'appstoreconnect-v1' }));
const signature = sign('sha256', Buffer.from(`${head}.${body}`), { key: createPrivateKey(process.env.APP_STORE_CONNECT_API_KEY), dsaEncoding: 'ieee-p1363' });

async function get(path) {
  const response = await fetch(`https://api.appstoreconnect.apple.com${path}`, { headers: { Authorization: `Bearer ${head}.${body}.${b64url(signature)}` } });
  if (!response.ok) throw new Error(`${path} -> ${response.status}: ${await response.text()}`);
  return response.json();
}

const app = (await get('/v1/apps?filter[bundleId]=dev.slashloop.app')).data[0];
const builds = await get(`/v1/builds?filter[app]=${app.id}&sort=-uploadedDate&limit=5&include=preReleaseVersion,buildBetaDetail`);
const included = new Map(builds.included.map((item) => [`${item.type}/${item.id}`, item.attributes]));
const related = (build, name) => {
  const link = build.relationships[name]?.data;
  return (link && included.get(`${link.type}/${link.id}`)) ?? {};
};
for (const build of builds.data) {
  const { version, processingState, uploadedDate, expired } = build.attributes;
  console.log(`${related(build, 'preReleaseVersion').version} (${version}) uploaded=${uploadedDate} processing=${processingState} internal=${related(build, 'buildBetaDetail').internalBuildState} external=${related(build, 'buildBetaDetail').externalBuildState} expired=${expired}`);
}
const groups = await get(`/v1/betaGroups?filter[app]=${app.id}&limit=50`);
for (const [index, group] of groups.data.entries()) {
  const inGroup = (await get(`/v1/betaGroups/${group.id}/builds?limit=20&fields[builds]=version`)).data.map((item) => item.attributes.version);
  const testers = (await get(`/v1/betaGroups/${group.id}/relationships/betaTesters?limit=200`)).data.length;
  console.log(`group ${index + 1}: internal=${group.attributes.isInternalGroup} allBuilds=${group.attributes.hasAccessToAllBuilds} testers=${testers} builds=${inGroup.join(',')}`);
}
