/**
 * Covers cookie_scope = "host": the login Lambda issues host-only cookies whose
 * signed policy names the one host that completed sign-in, and the authorizer
 * accepts exactly the per-host resources COOKIE_RESOURCES lists.
 */

const assert = require('node:assert');
const crypto = require('node:crypto');

/** Decodes CloudFront's URL-safe base64 alphabet into a buffer. */
function unsafe(value) {
  return Buffer.from(value.replace(/-/g, '+').replace(/_/g, '=').replace(/~/g, '/'), 'base64');
}

/** Runs `fn` with COOKIE_SCOPE set to host, restoring the previous value afterwards. */
async function withHostScope(fn) {
  const saved = process.env.COOKIE_SCOPE;
  process.env.COOKIE_SCOPE = 'host';
  try {
    return await fn();
  } finally {
    if (saved === undefined) {
      delete process.env.COOKIE_SCOPE;
    } else {
      process.env.COOKIE_SCOPE = saved;
    }
  }
}

/** Signs in through the login Lambda as `host` and returns the callback response. */
async function signIn(login, mk, host) {
  const headers = { 'x-forwarded-host': host };
  let r = await login.handler(mk('/_auth/login', { next: '/cars' }, [], headers));
  const state = new URL(r.headers.location).searchParams.get('state');
  const stateCookie = r.cookies[0].split(';')[0];
  r = await login.handler(mk('/_auth/callback', { code: 'c', state }, [stateCookie], headers));
  assert.strictEqual(r.statusCode, 302, JSON.stringify(r));
  return r;
}

/**
 * Login Lambda in host scope: no Domain attribute, a policy for the viewer host
 * only, a stale domain-scoped set is expired, and logout clears host-only cookies.
 *
 * @param {object} login The loaded login Lambda module.
 * @param {Function} mk Builds a payload 2.0 event for the login Lambda.
 * @param {crypto.KeyObject} pub The public half of the signing key the SSM stub returns.
 */
async function loginTests(login, mk, pub) {
  const idPayload = Buffer.from(JSON.stringify({
    iss: process.env.COGNITO_ISSUER,
    aud: 'cid',
    token_use: 'id',
    exp: Math.floor(Date.now() / 1000) + 600,
    email: 'me@example.com',
  })).toString('base64url');
  const savedFetch = global.fetch;
  const savedLog = console.log;
  global.fetch = async () => ({ ok: true, status: 200, json: async () => ({ id_token: `h.${idPayload}.s` }) });
  console.log = () => {};
  try {
    await withHostScope(async () => {
      for (const host of ['www.staging.example.com', 'staging.example.com']) {
        const r = await signIn(login, mk, host);
        assert.strictEqual(r.headers.location, `https://${host}/cars`);
        const session = r.cookies.filter((c) => c.startsWith('CloudFront-'));
        assert.strictEqual(session.length, 4);
        for (const c of session) {
          assert(!c.includes('Domain='), `host scope sets no Domain attribute: ${c}`);
          assert(c.includes('HttpOnly') && c.includes('Secure') && c.includes('Max-Age=3600'), c);
        }
        const set = Object.fromEntries(session.map((c) => [c.split('=')[0], c.split(';')[0].split('=').slice(1).join('=')]));
        const policy = unsafe(set['CloudFront-Policy']).toString('utf8');
        assert.strictEqual(JSON.parse(policy).Statement[0].Resource, `https://${host}/*`, 'the policy names only the signing host');
        assert.strictEqual(set['CloudFront-Hash-Algorithm'], 'SHA256', 'the host-only set names SHA256');
        assert(crypto.createVerify('RSA-SHA256').update(policy).verify(pub, unsafe(set['CloudFront-Signature'])), 'signature verifies with SHA256');
      }

      const stale = ['CloudFront-Policy=a', 'CloudFront-Policy=b', 'CloudFront-Signature=s', 'CloudFront-Key-Pair-Id=KPUB1'];
      let r = await login.handler(mk('/_auth/login', { next: '/' }, stale));
      for (const name of ['CloudFront-Policy', 'CloudFront-Signature', 'CloudFront-Key-Pair-Id', 'CloudFront-Hash-Algorithm']) {
        assert(r.cookies.some((c) => c.startsWith(`${name}=;`) && c.includes('Domain=staging.example.com;') && c.includes('Max-Age=0')),
          `a ${name} left on the cookie domain from before the switch is expired`);
      }

      r = await login.handler(mk('/_auth/logout'));
      assert.strictEqual(r.cookies.length, 4);
      assert(r.cookies.every((c) => !c.includes('Domain=') && c.includes('Max-Age=0')), 'logout expires the host-only cookies');
    });
  } finally {
    global.fetch = savedFetch;
    console.log = savedLog;
  }

  const r = await login.handler(mk('/_auth/logout'));
  assert(r.cookies.every((c) => c.includes('Domain=staging.example.com')), 'without COOKIE_SCOPE the cookies stay on the cookie domain');
}

/**
 * Authorizer with COOKIE_RESOURCES: a policy for a listed host is accepted and the
 * domain-wide policy and any other host are refused.
 *
 * @param {Function} loadAuthorizer Loads a fresh authorizer package with the given config.
 * @param {Function} signPolicy Signs a policy expiring at the given epoch for a resource.
 * @param {Function} gateCookies Builds the session cookie strings from a signed pair.
 * @param {Function} areq Builds an authorizer event.
 * @param {string} publicKeyPem The PEM public key matching signPolicy's private key.
 */
async function authorizerTests(loadAuthorizer, signPolicy, gateCookies, areq, publicKeyPem) {
  const saved = process.env.COOKIE_RESOURCES;
  process.env.COOKIE_RESOURCES = 'https://www.staging.example.com/*,https://staging.example.com/*';
  let auth;
  try {
    auth = loadAuthorizer({ signingPublicKeyPem: publicKeyPem });
  } finally {
    if (saved === undefined) {
      delete process.env.COOKIE_RESOURCES;
    } else {
      process.env.COOKIE_RESOURCES = saved;
    }
  }
  const live = Math.floor(Date.now() / 1000) + 3600;
  for (const host of ['www.staging.example.com', 'staging.example.com']) {
    assert.deepStrictEqual(await auth.handler(areq({ cookies: gateCookies(signPolicy(live, `https://${host}/*`)) })), { isAuthorized: true }, `a ${host} policy is accepted`);
  }
  assert.deepStrictEqual(await auth.handler(areq({ cookies: gateCookies(signPolicy(live)) })), { isAuthorized: false }, 'the domain-wide policy is refused in host scope');
  assert.deepStrictEqual(await auth.handler(areq({ cookies: gateCookies(signPolicy(live, 'https://api.staging.example.com/*')) })), { isAuthorized: false }, 'a host not listed is refused');
}

module.exports = { loginTests, authorizerTests };
