const crypto = require('node:crypto');
const { verifyFirebaseIdToken, verifyHandleOwnership } = require('../auth');

const { privateKey, publicKey } = crypto.generateKeyPairSync('rsa', {
  modulusLength: 2048,
  publicKeyEncoding: { type: 'spki', format: 'pem' },
  privateKeyEncoding: { type: 'pkcs8', format: 'pem' },
});

function b64url(obj) {
  return Buffer.from(JSON.stringify(obj)).toString('base64url');
}

function signTestFirebaseToken(uid, overrides = {}) {
  const now = Math.floor(Date.now() / 1000);
  const header = b64url({
    alg: 'RS256',
    kid: 'test-kid-1',
    typ: 'JWT',
    ...overrides.header,
  });
  const payload = b64url({
    iss: 'https://securetoken.google.com/signtalk-bcdf6',
    aud: 'signtalk-bcdf6',
    auth_time: now - 10,
    sub: uid,
    user_id: uid,
    iat: now - 10,
    exp: now + 3600,
    email: `${uid}@example.com`,
    ...overrides.payload,
  });
  const signer = crypto.createSign('RSA-SHA256');
  signer.update(`${header}.${payload}`);
  signer.end();
  const signature = signer.sign(privateKey).toString('base64url');
  return `${header}.${payload}.${signature}`;
}

function installTestVerifier(server) {
  const prev = server.verifyIdToken;
  server.verifyIdToken = (token) =>
    verifyFirebaseIdToken(token, {
      projectId: 'signtalk-bcdf6',
      getPublicKeys: async () => ({ 'test-kid-1': publicKey }),
    });
  return () => {
    server.verifyIdToken = prev;
  };
}

function installTestHandleVerifier(server, handleToUid = {}) {
  const prev = server.verifyHandleOwner;
  server.verifyHandleOwner = ({ handle, uid, idToken, email }) =>
    verifyHandleOwnership({
      handle,
      uid,
      idToken,
      email,
      projectId: 'signtalk-bcdf6',
      fetchHandleDoc: async ({ handle: requested }) => {
        const owner = handleToUid[requested];
        if (!owner) return { status: 404, body: null };
        if (owner !== uid) return { status: 403, body: null };
        return {
          status: 200,
          body: { fields: { uid: { stringValue: owner } } },
        };
      },
    });
  return () => {
    server.verifyHandleOwner = prev;
  };
}

module.exports = {
  publicKey,
  signTestFirebaseToken,
  installTestVerifier,
  installTestHandleVerifier,
};
