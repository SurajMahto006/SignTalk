const crypto = require('node:crypto');
const https = require('node:https');

const CERTS_URL =
  'https://www.googleapis.com/robot/v1/metadata/x509/securetoken@system.gserviceaccount.com';
const DEFAULT_PROJECT_ID = process.env.FIREBASE_PROJECT_ID || 'signtalk-bcdf6';

let cachedCerts = null;
let cachedUntilMs = 0;
let inFlightCerts = null;

function decodeBase64UrlJson(segment) {
  try {
    const padded = segment.replace(/-/g, '+').replace(/_/g, '/');
    const json = Buffer.from(padded, 'base64').toString('utf8');
    return JSON.parse(json);
  } catch {
    return null;
  }
}

function parseMaxAgeMs(cacheControl) {
  const match = /max-age=(\d+)/i.exec(String(cacheControl || ''));
  const seconds = match ? Number(match[1]) : 3600;
  return Math.max(60, seconds) * 1000;
}

function fetchGoogleCerts() {
  const now = Date.now();
  if (cachedCerts && now < cachedUntilMs) {
    return Promise.resolve(cachedCerts);
  }
  if (inFlightCerts) return inFlightCerts;

  inFlightCerts = new Promise((resolve, reject) => {
    const req = https.get(CERTS_URL, { timeout: 10000 }, (res) => {
      if (res.statusCode !== 200) {
        res.resume();
        return reject(new Error(`Google certs HTTP ${res.statusCode}`));
      }
      const chunks = [];
      res.on('data', (chunk) => chunks.push(chunk));
      res.on('end', () => {
        try {
          const certs = JSON.parse(Buffer.concat(chunks).toString('utf8'));
          cachedCerts = certs;
          cachedUntilMs = Date.now() + parseMaxAgeMs(res.headers['cache-control']);
          resolve(certs);
        } catch (err) {
          reject(err);
        }
      });
    });
    req.on('timeout', () => {
      req.destroy(new Error('Google certs request timed out'));
    });
    req.on('error', reject);
  }).finally(() => {
    inFlightCerts = null;
  });

  return inFlightCerts;
}

async function verifyFirebaseIdToken(
  token,
  {
    projectId = DEFAULT_PROJECT_ID,
    getPublicKeys = fetchGoogleCerts,
    nowSec = () => Math.floor(Date.now() / 1000),
  } = {},
) {
  if (typeof token !== 'string') {
    return { ok: false, error: 'Missing token' };
  }
  const trimmed = token.trim();
  const parts = trimmed.split('.');
  if (parts.length !== 3 || parts.some((p) => !p)) {
    return { ok: false, error: 'Malformed JWT' };
  }

  const [headerSeg, payloadSeg, sigSeg] = parts;
  const header = decodeBase64UrlJson(headerSeg);
  const payload = decodeBase64UrlJson(payloadSeg);
  if (!header || !payload) {
    return { ok: false, error: 'Invalid JWT encoding' };
  }
  if (header.alg !== 'RS256' || typeof header.kid !== 'string' || !header.kid) {
    return { ok: false, error: 'Unsupported token header' };
  }

  let keys;
  try {
    keys = await getPublicKeys();
  } catch {
    return { ok: false, error: 'Unable to load Firebase signing keys' };
  }
  const cert = keys && typeof keys === 'object' ? keys[header.kid] : null;
  if (typeof cert !== 'string' || !cert) {
    return { ok: false, error: 'Unknown signing key' };
  }

  try {
    const verifier = crypto.createVerify('RSA-SHA256');
    verifier.update(`${headerSeg}.${payloadSeg}`);
    verifier.end();
    const sigBytes = Buffer.from(
      sigSeg.replace(/-/g, '+').replace(/_/g, '/'),
      'base64',
    );
    if (!verifier.verify(cert, sigBytes)) {
      return { ok: false, error: 'Invalid token signature' };
    }
  } catch {
    return { ok: false, error: 'Signature verification failed' };
  }

  const now = nowSec();
  if (payload.aud !== projectId) {
    return { ok: false, error: 'Invalid token audience' };
  }
  if (payload.iss !== `https://securetoken.google.com/${projectId}`) {
    return { ok: false, error: 'Invalid token issuer' };
  }
  if (typeof payload.sub !== 'string' || !payload.sub || payload.sub.length > 128) {
    return { ok: false, error: 'Invalid token subject' };
  }
  if (typeof payload.exp !== 'number' || payload.exp <= now) {
    return { ok: false, error: 'Token expired' };
  }
  if (typeof payload.iat !== 'number' || payload.iat > now + 300) {
    return { ok: false, error: 'Token issued in the future' };
  }
  if (typeof payload.auth_time === 'number' && payload.auth_time > now + 300) {
    return { ok: false, error: 'Invalid token auth_time' };
  }

  return {
    ok: true,
    uid: payload.sub,
    email: typeof payload.email === 'string' ? payload.email : null,
    phone: typeof payload.phone_number === 'string' ? payload.phone_number : null,
    claims: payload,
  };
}

function fetchFirestoreHandle({ handle, idToken, projectId = DEFAULT_PROJECT_ID }) {
  const url =
    `https://firestore.googleapis.com/v1/projects/${encodeURIComponent(projectId)}` +
    `/databases/(default)/documents/handles/${encodeURIComponent(handle)}`;
  return new Promise((resolve, reject) => {
    const req = https.get(
      url,
      {
        timeout: 8000,
        headers: {
          Authorization: `Bearer ${idToken}`,
        },
      },
      (res) => {
        const chunks = [];
        res.on('data', (chunk) => chunks.push(chunk));
        res.on('end', () => {
          let body = null;
          try {
            body = JSON.parse(Buffer.concat(chunks).toString('utf8'));
          } catch {
            body = null;
          }
          resolve({ status: res.statusCode, body });
        });
      },
    );
    req.on('timeout', () => {
      req.destroy(new Error('Firestore handle lookup timed out'));
    });
    req.on('error', reject);
  });
}

async function verifyHandleOwnership({
  handle,
  uid,
  idToken,
  email = null,
  projectId = DEFAULT_PROJECT_ID,
  fetchHandleDoc = fetchFirestoreHandle,
}) {
  if (typeof handle !== 'string' || !/^[a-z0-9_.]{3,32}$/.test(handle)) {
    return { ok: false, error: 'Handle must be 3-32 valid characters' };
  }
  if (typeof uid !== 'string' || !uid || typeof idToken !== 'string' || !idToken) {
    return { ok: false, error: 'Missing verified Firebase identity' };
  }

  let res;
  try {
    res = await fetchHandleDoc({ handle, idToken, projectId });
  } catch {
    return { ok: false, error: 'Could not verify persistent handle ownership' };
  }

  if (res && res.status === 200) {
    const ownerUid = res.body?.fields?.uid?.stringValue;
    if (typeof ownerUid === 'string' && ownerUid === uid) {
      return { ok: true, ownerUid };
    }
    return { ok: false, error: 'Handle belongs to another account' };
  }

  if (res && res.status === 403) {
    return { ok: false, error: 'Handle belongs to another account' };
  }

  if (res && res.status === 404) {
    if (
      typeof email === 'string' &&
      email.toLowerCase() === `${handle}@signtalk.app`
    ) {
      return { ok: true, ownerUid: uid };
    }
    return { ok: false, error: 'Handle is not registered to your account' };
  }

  return { ok: false, error: 'Could not verify persistent handle ownership' };
}

function hasQueryToken(req) {
  try {
    const url = new URL(req?.url || '/', 'http://localhost');
    return url.searchParams.has('token');
  } catch {
    return false;
  }
}

function extractRequestToken(req) {
  const auth = req?.headers?.authorization;
  if (typeof auth === 'string' && auth.toLowerCase().startsWith('bearer ')) {
    const bearer = auth.slice(7).trim();
    if (bearer) return bearer;
  }
  return null;
}

module.exports = {
  verifyFirebaseIdToken,
  verifyHandleOwnership,
  hasQueryToken,
  extractRequestToken,
};
