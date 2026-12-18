/**
 * Covers the gate function built with unsigned_document_routes, which serves a
 * spa-frontend default behavior that CloudFront no longer signature-checks: it
 * refuses non-HTML paths, rejects a session from another signing key, and keeps
 * the login return path same-origin.
 */

const assert = require('node:assert');
const gate = require('./gate.unsigned.rendered.js');

/**
 * Runs the unsigned-document gate cases.
 *
 * @param ev - Builds a viewer-request event for a path and options.
 * @param cookies - A live session cookie set signed with key pair id K1.
 * @returns Resolves when every case passes.
 */
async function run(ev, cookies) {
  let r = await gate.handler(ev('/issues/12', { cookies }));
  assert.strictEqual(r.uri, '/issues/12/index.html', 'a live session reaches an extensionless route');

  r = await gate.handler(ev('/pricing.html', { cookies }));
  assert.strictEqual(r.uri, '/pricing.html', 'a live session reaches an HTML page');

  for (const uri of ['/assets/app.js', '/openapi.json', '/favicon.ico', '/index.js.map', '/a/b.css']) {
    r = await gate.handler(ev(uri, { cookies }));
    assert.strictEqual(r.statusCode, 403, uri + ' is refused on the unsigned behavior even with a session');
    assert.strictEqual(r.headers['cache-control'].value, 'no-store');
    r = await gate.handler(ev(uri));
    assert.strictEqual(r.statusCode, 403, uri + ' is refused without a session');
  }

  for (const uri of ['/assets%2Fapp%2Ejs', '/a%2ejs', '/issues%2F12', '/api/x%2Ejs']) {
    r = await gate.handler(ev(uri, { cookies }));
    assert.strictEqual(r.statusCode, 403, uri + ' is refused: percent-encoding could disguise a bundle file');
  }

  r = await gate.handler(ev('/api/openapi.json', { cookies }));
  assert.strictEqual(r.statusCode, 403, 'an API-prefixed file on the unsigned behavior is refused too');

  const stripSlash = (uri) => {
    const e = ev(uri, { cookies });
    e.request.headers.host = { value: 'strip-slash.example.com' };
    return e;
  };
  r = await gate.handler(stripSlash('/x.js/'));
  assert.strictEqual(r.statusCode, 403, 'a handler that rewrites /x.js/ to /x.js is checked again after the rewrite');
  r = await gate.handler(stripSlash('/issues/'));
  assert.strictEqual(r.uri, '/issues', 'a rewrite that still names a route passes');

  r = await gate.handler(ev('/x.js/', { cookies }));
  assert.ok(r.statusCode === 403 || /\.html$/.test(r.uri), '/x.js/ never reaches a non-HTML object');

  r = await gate.handler(ev('/issues/12'));
  assert.strictEqual(r.statusCode, 302);
  assert.strictEqual(r.headers.location.value, '/_auth/login?next=' + encodeURIComponent('/issues/12'));

  const rotated = { ...cookies, 'CloudFront-Key-Pair-Id': { value: 'K0' } };
  r = await gate.handler(ev('/issues/12', { cookies: rotated }));
  assert.strictEqual(r.statusCode, 302, 'a session from a rotated key goes to login');

  for (const uri of ['//evil.example/x', '/a//b', '/\\evil', '/https:x']) {
    r = await gate.handler(ev(uri));
    assert.strictEqual(r.statusCode, 302, uri);
    assert.strictEqual(r.headers.location.value, '/_auth/login?next=' + encodeURIComponent('/'), uri + ' returns to the site root');
  }

  r = await gate.handler(ev('/api/cars'));
  assert.strictEqual(r.statusCode, 401, 'API paths keep the JSON 401');

  r = await gate.handler(ev('/_auth/login'));
  assert.strictEqual(r.uri, '/_auth/login', 'the auth prefix passes through');
  console.log('unsigned document gate tests passed');
}

module.exports = { run };
