/**
 * Covers query strings that CloudFront hands to a viewer-request function still
 * percent-encoded: the gate's login return path and spa-frontend's canonical-host
 * redirect must both carry them byte for byte, never encoding them a second time,
 * and the unsigned gate's same-origin check must still hold for a verbatim query.
 */

const assert = require('node:assert');
const fs = require('node:fs');
const path = require('node:path');
const unsignedGate = require('./gate.unsigned.rendered.js');

const RAW_QUERY = 'redirect_uri=chrome-extension%3A%2F%2Fdbglgmnnfandmnacdpibkfggkadjikkg%2Fauth-callback.html&q=a+b%20c%26d&r=1&r=2';
const RAW_QUERYSTRING = {
  redirect_uri: { value: 'chrome-extension%3A%2F%2Fdbglgmnnfandmnacdpibkfggkadjikkg%2Fauth-callback.html' },
  q: { value: 'a+b%20c%26d' },
  r: { value: '1', multiValue: [{ value: '1' }, { value: '2' }] },
};

/**
 * Renders spa-frontend's app_handler.js.tftpl the way Terraform would for a www
 * canonical host with no prerendered paths, and loads its appHandler.
 *
 * @param marker - The redirect_marker to render with, or null for the default redirect.
 * @returns The rendered appHandler function.
 */
function loadAppHandler(marker = null) {
  const file = path.join(__dirname, '..', '..', 'spa-frontend', 'viewer_request', 'app_handler.js.tftpl');
  const source = fs
    .readFileSync(file, 'utf8')
    .replace(/%\{ if prerendered_paths == null ~\}\n([\s\S]*?)%\{ else ~\}\n[\s\S]*?%\{ endif ~\}\n/, '$1')
    .replace(/%\{ if redirect_marker != null ~\}\n([^%]*)(?:%\{ else ~\}\n([^%]*))?%\{ endif ~\}\n/g, (block, marked, unmarked = '') => (marker === null ? unmarked : marked))
    .replace(/\$\{redirect_marker\}/g, marker)
    .replace(/\$\{redirect_description\}/g, 'Apex to www 301 redirect.')
    .replace(/\$\{redirect_from_host\}/g, 'example.com')
    .replace(/\$\{canonical_host_name\}/g, 'www.example.com');
  assert.ok(!/[$%]\{/.test(source), 'every template directive is resolved');
  return new Function(source + '\nreturn appHandler;')();
}

/**
 * Builds the login location the gate answers for a return path.
 *
 * @param next - The return path the gate should carry.
 * @returns The expected Location header value.
 */
function loginFor(next) {
  return '/_auth/login?next=' + encodeURIComponent(next);
}

/**
 * Runs the query encoding cases against the signed gate, the unsigned gate and
 * spa-frontend's canonical-host redirect.
 *
 * @param gate - The rendered signed gate module.
 * @param ev - Builds a viewer-request event for a path and options.
 * @returns Resolves when every case passes.
 */
async function run(gate, ev) {
  let r = await gate.handler(ev('/extension/auth', { qs: RAW_QUERYSTRING }));
  assert.strictEqual(r.statusCode, 302);
  assert.strictEqual(r.headers.location.value, loginFor('/extension/auth?' + RAW_QUERY), 'the gate keeps an encoded query byte for byte');
  const carried = new URL(r.headers.location.value, 'https://www.staging.example.com').searchParams.get('next');
  assert.strictEqual(carried, '/extension/auth?' + RAW_QUERY, 'login decodes next back to the query the viewer sent');
  assert.ok(!carried.includes('%25'), 'no value is encoded twice');

  r = await unsignedGate.handler(ev('/extension/auth', { qs: RAW_QUERYSTRING }));
  assert.strictEqual(r.headers.location.value, loginFor('/extension/auth?' + RAW_QUERY), 'an encoded // in the query keeps the deep link on the unsigned gate');

  for (const qs of [
    { u: { value: 'https://evil.example/x' } },
    { u: { value: '//evil.example' } },
    { u: { value: 'a\\b' } },
    { next: { value: '//evil.example' } },
  ]) {
    r = await unsignedGate.handler(ev('/issues/12', { qs }));
    assert.strictEqual(r.statusCode, 302);
    assert.strictEqual(r.headers.location.value, loginFor('/'), JSON.stringify(qs) + ' sent verbatim returns to the site root');
  }

  const appHandler = loadAppHandler();
  const apex = (uri, querystring) => ({
    request: { uri, method: 'GET', querystring, headers: { host: { value: 'example.com' } }, cookies: {} },
  });
  r = appHandler(apex('/extension/auth', RAW_QUERYSTRING));
  assert.strictEqual(r.statusCode, 301);
  assert.strictEqual(r.headers.location.value, 'https://www.example.com/extension/auth?' + RAW_QUERY, 'the canonical redirect keeps an encoded query byte for byte');
  assert.strictEqual(r.headers['cache-control'].value, 'max-age=300', 'a browser forgets the canonical redirect within minutes');

  r = appHandler(apex('/x', { u: { value: 'a%3Ab' } }));
  assert.strictEqual(r.headers.location.value, 'https://www.example.com/x?u=a%3Ab', 'an encoded colon is not encoded again');

  r = appHandler(apex('/x', { redirect: { value: 'https%3A%2F%2Fx' } }));
  assert.strictEqual(r.headers.location.value, 'https://www.example.com/x?redirect=https%3A%2F%2Fx', 'an encoded URL value comes out exactly as it went in');

  r = await gate.handler(ev('/x', { qs: { redirect: { value: 'https%3A%2F%2Fx' } } }));
  assert.strictEqual(r.headers.location.value, loginFor('/x?redirect=https%3A%2F%2Fx'), 'the gate carries an encoded URL value exactly as it went in');

  r = appHandler(apex('/x', { u: { value: '%2F%2Fevil.example' } }));
  assert.strictEqual(r.headers.location.value, 'https://www.example.com/x?u=%2F%2Fevil.example', 'an encoded // stays encoded inside the query');

  r = appHandler(apex('/about', {}));
  assert.strictEqual(r.headers.location.value, 'https://www.example.com/about', 'no query adds no question mark');

  const www = apex('/about', {});
  www.request.headers.host.value = 'www.example.com';
  r = appHandler(www);
  assert.strictEqual(r.uri, '/about/index.html', 'the canonical host is served, not redirected');

  const markedHandler = loadAppHandler('from_apex');
  for (const [querystring, query] of [
    [{}, '?from_apex=1'],
    [{ u: { value: 'x' } }, '?u=x&from_apex=1'],
    [RAW_QUERYSTRING, '?' + RAW_QUERY + '&from_apex=1'],
  ]) {
    r = markedHandler(apex('/about', querystring));
    assert.strictEqual(r.statusCode, 302, 'a marked redirect is temporary');
    assert.strictEqual(r.headers['cache-control'].value, 'no-store', 'a marked redirect is never cached');
    assert.strictEqual(r.headers.location.value, 'https://www.example.com/about' + query, 'the marker follows the untouched query');
  }
  const landed = apex('/about', { from_apex: { value: '1' } });
  landed.request.headers.host.value = 'www.example.com';
  r = markedHandler(landed);
  assert.strictEqual(r.uri, '/about/index.html', 'the canonical host serves a marked URL without redirecting again');
  console.log('query encoding tests passed');
}

module.exports = { run };
