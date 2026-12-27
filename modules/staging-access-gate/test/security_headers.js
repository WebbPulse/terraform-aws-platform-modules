/**
 * Covers the security headers on every response the gate answers itself: the
 * viewer function's redirects and 401s, which never reach the origin and so never
 * get the distribution's response headers policy, and the login Lambda's pages.
 */

const assert = require('node:assert');
const crypto = require('node:crypto');

const EXPECTED = {
  'strict-transport-security': 'max-age=31536000; includeSubDomains',
  'cross-origin-opener-policy': 'same-origin',
  'cross-origin-embedder-policy': 'require-corp',
  'x-content-type-options': 'nosniff',
  'referrer-policy': 'no-referrer',
};

/** Returns the CSP source expression for the SHA-256 hash of `text`. */
function sha256Source(text) {
  return `'sha256-${crypto.createHash('sha256').update(text, 'utf8').digest('base64')}'`;
}

/** Parses a CSP header value into a map of directive name to its source list. */
function directives(csp) {
  const out = {};
  for (const part of csp.split(';').map((p) => p.trim()).filter(Boolean)) {
    const [name, ...sources] = part.split(/\s+/);
    out[name] = sources;
  }
  return out;
}

/** Asserts that a Permissions-Policy value names features and allows each of them nowhere. */
function assertDeniesEverything(value, label) {
  const features = value.split(',').map((f) => f.trim());
  assert(features.length >= 10, `${label}: permissions-policy names the powerful features`);
  for (const f of ['camera', 'microphone', 'geolocation', 'payment', 'usb']) {
    assert(features.includes(`${f}=()`), `${label}: permissions-policy denies ${f}`);
  }
  for (const f of features) {
    assert.match(f, /^[a-z-]+=\(\)$/, `${label}: ${f} is denied`);
  }
}

/** Asserts the fixed header set on a header map, given a reader for one header's value. */
function assertHeaderSet(read, label) {
  for (const [name, value] of Object.entries(EXPECTED)) {
    assert.strictEqual(read(name), value, `${label}: ${name}`);
  }
  assertDeniesEverything(read('permissions-policy'), label);
  const csp = read('content-security-policy');
  assert.strictEqual(typeof csp, 'string', `${label}: content-security-policy is set`);
  const d = directives(csp);
  for (const name of ['default-src', 'frame-ancestors', 'base-uri', 'form-action']) {
    assert.deepStrictEqual(d[name], ["'none'"], `${label}: ${name} 'none'`);
  }
  return d;
}

/** Viewer function: every response it answers itself carries the header set. */
async function gateTests(gate, ev) {
  const responses = {
    'page redirect to login': await gate.handler(ev('/cars/12')),
    'api 401': await gate.handler(ev('/api/cars')),
    'app handler redirect': await gate.handler(ev('/x', { host: 'staging.example.com' })),
  };
  assert.strictEqual(responses['page redirect to login'].statusCode, 302);
  assert.strictEqual(responses['api 401'].statusCode, 401);
  assert.strictEqual(responses['app handler redirect'].statusCode, 301);
  assert.strictEqual(responses['app handler redirect'].headers['cache-control'].value, 'max-age=300', 'the gate keeps the handler redirect cache lifetime');
  for (const [label, r] of Object.entries(responses)) {
    const d = assertHeaderSet((name) => r.headers[name] && r.headers[name].value, `gate ${label}`);
    assert.deepStrictEqual(Object.keys(d).sort(), ['base-uri', 'default-src', 'form-action', 'frame-ancestors'], `gate ${label}: nothing is allowed to load`);
  }
  assert.strictEqual(responses['page redirect to login'].headers.location.value, '/_auth/login?next=%2Fcars%2F12', 'the headers do not disturb the redirect');
  assert.strictEqual(responses['api 401'].headers['content-type'].value, 'application/json');

  const passed = await gate.handler(ev('/_auth/login'));
  assert.strictEqual(passed.headers['strict-transport-security'], undefined, 'a request passed to the origin is not given response headers');
  console.log('gate security header tests passed');
}

/** Asserts that every inline style and script in `body` is allowed by hash and nothing else is. */
function assertCspMatchesMarkup(r, label) {
  const d = assertHeaderSet((name) => r.headers[name], `login ${label}`);
  const styles = [...r.body.matchAll(/<style\b[^>]*>([\s\S]*?)<\/style\b[^>]*>/gi)].map((m) => m[1]);
  const scripts = [...r.body.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script\b[^>]*>/gi)].map((m) => m[1]);
  assert.deepStrictEqual(d['style-src'] || [], styles.map(sha256Source), `login ${label}: style-src pins the page's inline style`);
  assert.deepStrictEqual(d['script-src'] || [], scripts.map(sha256Source), `login ${label}: script-src pins the page's inline script, and only a page with one gets it`);
  assert(!/\sstyle=|\son[a-z]+=|<form|<img|<link|<iframe/i.test(r.body), `login ${label}: no markup the CSP would block`);
}

/** Login Lambda: every route and every error page carries the header set, with a CSP derived from its markup. */
async function loginTests(login, mk) {
  const responses = {};
  responses.login = await login.handler(mk('/_auth/login', { next: '/cars' }));
  const state = new URL(responses.login.headers.location).searchParams.get('state');
  const stateCookie = responses.login.cookies[0].split(';')[0];
  responses['callback error'] = await login.handler(mk('/_auth/callback', { error: 'access_denied' }));
  responses['callback state mismatch'] = await login.handler(mk('/_auth/callback', { code: 'c', state: 'wrong' }, [stateCookie]));
  const realFetch = global.fetch;
  const realError = console.error;
  console.error = () => {};
  try {
    global.fetch = async () => ({ ok: false, status: 400, text: async () => 'invalid_grant' });
    responses['callback exchange failed'] = await login.handler(mk('/_auth/callback', { code: 'c', state }, [stateCookie]));
    global.fetch = async () => { throw new Error('network down'); };
    responses['server error'] = await login.handler(mk('/_auth/callback', { code: 'c', state }, [stateCookie]));
  } finally {
    global.fetch = realFetch;
    console.error = realError;
  }
  responses.logout = await login.handler(mk('/_auth/logout'));
  responses['logged out'] = await login.handler(mk('/_auth/logged-out'));
  responses['session required'] = await login.handler(mk('/_auth/session-required'));
  responses['not found'] = await login.handler(mk('/_auth/nope'));
  responses['method not allowed'] = await login.handler({ ...mk('/_auth/login'), requestContext: { http: { method: 'POST' } } });

  const statuses = Object.fromEntries(Object.entries(responses).map(([k, r]) => [k, r.statusCode]));
  assert.deepStrictEqual(statuses, {
    login: 302,
    'callback error': 400,
    'callback state mismatch': 400,
    'callback exchange failed': 400,
    'server error': 500,
    logout: 302,
    'logged out': 200,
    'session required': 200,
    'not found': 404,
    'method not allowed': 405,
  });
  for (const [label, r] of Object.entries(responses)) {
    assertCspMatchesMarkup(r, label);
  }
  assert(directives(responses['session required'].headers['content-security-policy'])['script-src'], 'the sign-in-required page keeps its redirect script');
  assert(!directives(responses['logged out'].headers['content-security-policy'])['script-src'], 'a page with no script allows none');
  assert.strictEqual(responses['method not allowed'].headers.allow, 'GET, HEAD', 'extra headers still merge in');
  console.log('login security header tests passed');
}

module.exports = { gateTests, loginTests };
