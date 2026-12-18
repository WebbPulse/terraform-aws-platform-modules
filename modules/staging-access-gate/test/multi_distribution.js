/**
 * Covers one gate serving several distributions: a viewer-request function whose
 * application handler routes hosts through a CloudFront KeyValueStore, and the
 * login Lambda sending a host that cannot be a Cognito callback to site_host and
 * back again after sign-in.
 */

const assert = require('node:assert');
const fs = require('node:fs');
const path = require('node:path');

const KVS_HANDLER = `async function appHandler(event) {
  var request = event.request;
  var host = request.headers.host ? request.headers.host.value : '';
  var slug;
  try {
    slug = await cf.kvs().get(host);
  } catch (e) {
    return { statusCode: 404, statusDescription: 'Not Found' };
  }
  request.uri = '/' + slug + request.uri;
  return request;
}`;

/**
 * Renders gate.js.tftpl with the KeyValueStore handler the way Terraform would and
 * loads it, with `cf` stubbed globally in place of `import cf from 'cloudfront'`.
 *
 * @param {Object<string, string>} store The KeyValueStore contents the stub serves.
 * @returns {object} The rendered function module exporting `handler`.
 */
function loadKvsGate(store) {
  const root = path.resolve(__dirname, '..');
  const template = fs.readFileSync(path.join(root, 'cloudfront_functions', 'gate.js.tftpl'), 'utf8');
  const rendered = template
    .replace('${app_handler}', KVS_HANDLER)
    .replace('${auth_prefix}', '/_auth/')
    .replace('${api_prefix}', '/api/')
    .replace(/%\{ if unsigned_document_routes ~\}\n[\s\S]*?%\{ endif ~\}\n/g, '');
  const dir = path.join(__dirname, '.build');
  fs.mkdirSync(dir, { recursive: true });
  const file = path.join(dir, 'gate_kvs.rendered.js');
  fs.writeFileSync(file, `${rendered}\nmodule.exports = { handler: handler };\n`);
  global.cf = {
    kvs: () => ({
      get: async (key) => {
        if (!Object.prototype.hasOwnProperty.call(store, key)) {
          throw new Error(`key not found: ${key}`);
        }
        return store[key];
      },
    }),
  };
  delete require.cache[file];
  return require(file);
}

/**
 * Viewer function with a KeyValueStore handler: routing runs first, the gate still
 * refuses a viewer without a session, and a live session reaches the routed path.
 *
 * @param {Function} ev Builds a viewer-request event.
 * @param {Object<string, object>} cookies A live set of session cookies.
 */
async function gateTests(ev, cookies) {
  const gate = loadKvsGate({ 'acme.status.staging.example.com': 'acme' });
  const host = 'acme.status.staging.example.com';

  let r = await gate.handler(ev('/incidents', { host }));
  assert.strictEqual(r.statusCode, 302, 'a routed host without a session is sent to sign in');
  assert.strictEqual(r.headers.location.value, '/_auth/login?next=' + encodeURIComponent('/incidents'));

  r = await gate.handler(ev('/incidents', { host, cookies }));
  assert.strictEqual(r.uri, '/acme/incidents', 'a live session reaches the path the store routed to');

  r = await gate.handler(ev('/incidents', { host: 'nobody.status.staging.example.com', cookies }));
  assert.strictEqual(r.statusCode, 404, 'a handler response ends the request');
  assert(r.headers['strict-transport-security'], 'and still carries the gate security headers');

  r = await gate.handler(ev('/_auth/login', { host }));
  assert.strictEqual(r.uri, '/_auth/login', 'the auth prefix bypasses the store handler');
  assert.strictEqual(r.headers['x-forwarded-host'].value, host);
  delete global.cf;
}

/**
 * Login Lambda: a host under the cookie domain that is not an allowed host goes to
 * site_host with its full URL as next, and the callback returns there; any other
 * cross-host target is refused.
 *
 * @param {object} login The loaded login Lambda module.
 * @param {Function} mk Builds a payload 2.0 event for the login Lambda.
 */
async function loginTests(login, mk) {
  const statusHost = { 'x-forwarded-host': 'acme.status.staging.example.com' };
  let r = await login.handler(mk('/_auth/login', { next: '/incidents?x=1' }, [], statusHost));
  assert.strictEqual(r.statusCode, 302);
  const bounce = new URL(r.headers.location);
  assert.strictEqual(bounce.origin + bounce.pathname, 'https://www.staging.example.com/_auth/login', 'login moves to site_host');
  assert.strictEqual(bounce.searchParams.get('next'), 'https://acme.status.staging.example.com/incidents?x=1');
  assert.strictEqual(r.cookies.length, 0, 'no state cookie is left on a host the callback never reaches');

  r = await login.handler(mk('/_auth/login', { next: bounce.searchParams.get('next') }));
  const state = new URL(r.headers.location).searchParams.get('state');
  assert.strictEqual(new URL(r.headers.location).searchParams.get('redirect_uri'), 'https://www.staging.example.com/_auth/callback');
  const stateCookie = r.cookies[0].split(';')[0];
  assert.strictEqual(Buffer.from(stateCookie.split('=')[1].split('.')[1], 'base64url').toString(), 'https://acme.status.staging.example.com/incidents?x=1');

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
    r = await login.handler(mk('/_auth/callback', { code: 'c', state }, [stateCookie]));
  } finally {
    global.fetch = savedFetch;
    console.log = savedLog;
  }
  assert.strictEqual(r.statusCode, 302, JSON.stringify(r));
  assert.strictEqual(r.headers.location, 'https://acme.status.staging.example.com/incidents?x=1', 'sign-in returns to the host that asked');
  assert(r.cookies.filter((c) => c.startsWith('CloudFront-')).every((c) => c.includes('Domain=staging.example.com')), 'the session is shared across the cookie domain');

  for (const bad of [
    'https://evil.com/',
    'https://staging.example.com.evil.com/',
    'https://user@acme.staging.example.com/',
    'https://acme.staging.example.com:8443/',
    'http://acme.staging.example.com/',
    'https://acme.staging.example.com/_auth/login',
    'https://acme.staging.example.com\\@evil.com/',
  ]) {
    r = await login.handler(mk('/_auth/login', { next: bad }));
    const sc = r.cookies[0].split(';')[0].split('=')[1];
    assert.strictEqual(Buffer.from(sc.split('.')[1], 'base64url').toString(), '/', `bad cross-host next ${bad}`);
  }

  r = await login.handler(mk('/_auth/login', { next: '/' }, [], { 'x-forwarded-host': 'evil.com' }));
  assert.strictEqual(new URL(r.headers.location).searchParams.get('redirect_uri'), 'https://www.staging.example.com/_auth/callback', 'a host outside the cookie domain is not bounced');

  const saved = process.env.COOKIE_SCOPE;
  process.env.COOKIE_SCOPE = 'host';
  try {
    r = await login.handler(mk('/_auth/login', { next: '/' }, [], statusHost));
    assert.strictEqual(new URL(r.headers.location).origin, 'https://x-gate.auth.us-west-2.amazoncognito.com', 'host scope never bounces, since the other host gets no cookies');
    r = await login.handler(mk('/_auth/login', { next: 'https://acme.status.staging.example.com/' }));
    const sc = r.cookies[0].split(';')[0].split('=')[1];
    assert.strictEqual(Buffer.from(sc.split('.')[1], 'base64url').toString(), '/', 'host scope refuses a cross-host next');
  } finally {
    if (saved === undefined) {
      delete process.env.COOKIE_SCOPE;
    } else {
      process.env.COOKIE_SCOPE = saved;
    }
  }
}

module.exports = { gateTests, loginTests };
