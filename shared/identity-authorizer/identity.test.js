'use strict';

/**
 * Pins the authorizer context shape the shared identity verifier hands to API
 * Gateway: an API key bearer carries only its auth source, and a verified access
 * token carries the claims in the native JWT authorizer's shape.
 */

const assert = require('node:assert');
const crypto = require('node:crypto');
const { describe, it } = require('node:test');

const identity = require('./identity.js');

const ISSUER = 'https://api.example.com/api/auth';
const AUDIENCE = 'example-production-api';
const ROUTE_KEY = 'GET /api/v1/issues';
const API_KEY = 'wpk_live_abc123def456';

const signer = crypto.generateKeyPairSync('rsa', { modulusLength: 2048 });
const KID = identity.kidForPublicKey(signer.publicKey);

/**
 * Builds a verifier that trusts the test signer through a packaged public key,
 * so no JWKS fetch is ever attempted.
 *
 * Returns:
 *   The object createIdentityVerifier returns, configured with a `wpk_` prefix.
 */
function verifier() {
  return identity.createIdentityVerifier({
    issuer: ISSUER,
    audience: AUDIENCE,
    jwksUrl: 'https://127.0.0.1:9/unreachable',
    routeKeys: [ROUTE_KEY],
    apiKeyPrefixes: ['wpk_'],
    publicKeys: [signer.publicKey.export({ type: 'spki', format: 'pem' })],
  });
}

/**
 * Signs an RS256 access token with the test signer.
 *
 * Args:
 *   claims: Claims merged over a valid iss, aud, sub, sid and exp.
 *
 * Returns:
 *   The compact serialised JWT.
 */
function sign(claims = {}) {
  const now = Math.floor(Date.now() / 1000);
  const head = { alg: 'RS256', typ: 'JWT', kid: KID };
  const body = {
    iss: ISSUER,
    aud: AUDIENCE,
    sub: 'user-123',
    sid: 'session-456',
    iat: now,
    exp: now + 600,
    ...claims,
  };
  const encode = (value) => Buffer.from(JSON.stringify(value)).toString('base64url');
  const input = `${encode(head)}.${encode(body)}`;
  const signature = crypto.sign('RSA-SHA256', Buffer.from(input), signer.privateKey);
  return `${input}.${signature.toString('base64url')}`;
}

/**
 * Builds a payload 2.0 REQUEST authorizer event presenting a bearer token.
 *
 * Args:
 *   token: The bearer token for the Authorization header.
 *
 * Returns:
 *   The event object.
 */
function event(token) {
  return {
    routeKey: ROUTE_KEY,
    rawPath: '/api/v1/issues',
    headers: { authorization: `Bearer ${token}` },
    requestContext: { routeKey: ROUTE_KEY, http: { method: 'GET', path: '/api/v1/issues' } },
  };
}

/**
 * Runs the same decision the http-api identity Lambda authorizer makes on a
 * bearer: pass an API key through, otherwise verify it as an access token.
 *
 * Args:
 *   auth: A verifier from createIdentityVerifier.
 *   request: The authorizer event.
 *
 * Returns:
 *   The authorizer response.
 */
async function authorize(auth, request) {
  const token = auth.bearerToken(request);
  if (auth.isApiKeyBearer(token)) {
    return auth.apiKeyAllow();
  }
  const claims = await auth.verifyAccessToken(token);
  if (!claims) {
    return { isAuthorized: false };
  }
  return { isAuthorized: true, context: auth.claimsContext(claims) };
}

describe('API key bearer passthrough', () => {
  it('returns a context of exactly auth_source api_key', async () => {
    const result = await authorize(verifier(), event(API_KEY));
    assert.deepStrictEqual(result, { isAuthorized: true, context: { auth_source: 'api_key' } });
  });

  it('carries no jwt.claims keys, no sub or sid, and never the key', async () => {
    const { context } = await authorize(verifier(), event(API_KEY));
    const keys = Object.keys(context);
    assert.deepStrictEqual(keys, ['auth_source']);
    assert.ok(!keys.some((key) => key.startsWith('jwt.claims')));
    assert.ok(!('sub' in context));
    assert.ok(!('sid' in context));
    assert.ok(!JSON.stringify(context).includes(API_KEY));
    assert.ok(!JSON.stringify(context).includes('wpk_'));
  });

  it('is shaped as an API key without being verified as a JWT', async () => {
    const auth = verifier();
    assert.strictEqual(auth.isApiKeyBearer(API_KEY), true);
    assert.strictEqual(auth.isApiKeyBearer(sign()), false);
  });

  it('builds a fresh context on every call', () => {
    const first = identity.apiKeyAllow();
    first.context.sub = 'tampered';
    assert.deepStrictEqual(identity.apiKeyAllow().context, { auth_source: 'api_key' });
  });
});

describe('verified JWT context', () => {
  it('carries jwt.claims, jwt.claims.exp and auth_source bearer', async () => {
    const exp = Math.floor(Date.now() / 1000) + 600;
    const result = await authorize(verifier(), event(sign({ exp })));
    assert.strictEqual(result.isAuthorized, true);
    const { context } = result;
    assert.strictEqual(context.auth_source, 'bearer');
    assert.strictEqual(context['jwt.claims.exp'], String(exp));
    assert.strictEqual(context['jwt.claims.sub'], 'user-123');
    assert.strictEqual(context['jwt.claims.iss'], ISSUER);
    assert.strictEqual(context.sub, 'user-123');
    assert.strictEqual(context.sid, 'session-456');
    const claims = JSON.parse(context['jwt.claims']);
    assert.strictEqual(claims.sub, 'user-123');
    assert.strictEqual(claims.exp, String(exp));
  });

  it('holds only string values', async () => {
    const { context } = await authorize(verifier(), event(sign()));
    for (const [key, value] of Object.entries(context)) {
      assert.strictEqual(typeof value, 'string', key);
    }
  });

  it('denies a token signed by another key', async () => {
    const other = crypto.generateKeyPairSync('rsa', { modulusLength: 2048 });
    const token = sign();
    const [head, body] = token.split('.');
    const forged = crypto.sign('RSA-SHA256', Buffer.from(`${head}.${body}`), other.privateKey);
    const result = await authorize(verifier(), event(`${head}.${body}.${forged.toString('base64url')}`));
    assert.deepStrictEqual(result, { isAuthorized: false });
  });
});
