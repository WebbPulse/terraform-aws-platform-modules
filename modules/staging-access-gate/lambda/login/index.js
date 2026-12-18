'use strict';

const crypto = require('node:crypto');
const { SSMClient, GetParameterCommand } = require('@aws-sdk/client-ssm');

const env = process.env;
const AUTH_PREFIX = env.AUTH_PREFIX || '/_auth/';
const SESSION_SECONDS = parseInt(env.SESSION_SECONDS || '43200', 10);
const ALLOWED_HOSTS = new Set((env.ALLOWED_HOSTS || env.SITE_HOST).split(',').map((h) => h.trim().toLowerCase()).filter(Boolean));
const ALLOWED_EMAILS = new Set((env.ALLOWED_EMAILS || '').split(',').map((e) => e.trim().toLowerCase()).filter(Boolean));
const STATE_COOKIE = '__gate_state';
const SESSION_COOKIES = ['CloudFront-Policy', 'CloudFront-Signature', 'CloudFront-Key-Pair-Id', 'CloudFront-Hash-Algorithm'];
const BOUNCE_KEY = '__gate_bounce';
const BOUNCE_MS = 15000;

const ssm = new SSMClient({});
let secretsPromise;

/**
 * Reads the cookie signing key from SSM once per execution environment.
 *
 * @returns {Promise<{ signingKey: string }>} The PEM private key the keygen Lambda wrote.
 * @throws {Error} When the parameter is missing or empty.
 */
function secrets() {
  if (!secretsPromise) {
    secretsPromise = ssm
      .send(new GetParameterCommand({ Name: env.SIGNING_KEY_PARAM, WithDecryption: true }))
      .then((r) => {
        const signingKey = r.Parameter && r.Parameter.Value;
        if (!signingKey) {
          throw new Error(`missing SSM parameter: ${env.SIGNING_KEY_PARAM}`);
        }
        return { signingKey };
      })
      .catch((err) => {
        secretsPromise = undefined;
        throw err;
      });
  }
  return secretsPromise;
}

/**
 * Creates a PKCE verifier and its S256 challenge.
 *
 * @returns {{ verifier: string, challenge: string }} A 43 character base64url verifier and the
 *   base64url SHA-256 of it.
 */
function pkcePair() {
  const verifier = crypto.randomBytes(32).toString('base64url');
  const challenge = crypto.createHash('sha256').update(verifier, 'ascii').digest('base64url');
  return { verifier, challenge };
}

/**
 * Splits the state cookie into its state, next target and PKCE verifier.
 *
 * @param {string} stored The raw __gate_state cookie value, `<state>.<b64url next>.<verifier>`.
 * @returns {{ state: string, next: string, verifier: string }} Empty strings for anything absent;
 *   next falls back to the site root.
 */
function parseStateCookie(stored) {
  const parts = String(stored || '').split('.');
  if (parts.length !== 3 || !parts[0] || !parts[2]) {
    return { state: '', next: '/', verifier: '' };
  }
  return { state: parts[0], next: safeNext(fromB64url(parts[1])), verifier: parts[2] };
}

/** Encodes to CloudFront's URL-safe base64 alphabet. */
function cloudFrontSafeBase64(buf) {
  return buf.toString('base64').replace(/\+/g, '-').replace(/=/g, '_').replace(/\//g, '~');
}

/** Encodes a UTF-8 string as base64url. */
function b64url(str) {
  return Buffer.from(str, 'utf8').toString('base64url');
}

/** Decodes a base64url string to UTF-8. */
function fromB64url(str) {
  return Buffer.from(str, 'base64url').toString('utf8');
}

/** Parses the payload 2.0 cookie array into a name to value map. */
function parseCookies(event) {
  const out = {};
  for (const raw of event.cookies || []) {
    const i = raw.indexOf('=');
    if (i > 0) {
      out[raw.slice(0, i).trim()] = raw.slice(i + 1).trim();
    }
  }
  return out;
}

/** Case-insensitive header lookup against an already lowercased name. */
function header(event, name) {
  const headers = event.headers || {};
  for (const key of Object.keys(headers)) {
    if (key.toLowerCase() === name) {
      return headers[key];
    }
  }
  return undefined;
}

/**
 * The viewer's address from CloudFront-Viewer-Address, which CloudFront writes and a
 * viewer cannot set, without its port. 'unknown' when the behavior does not forward it.
 */
function viewerIp(event) {
  const raw = String(header(event, 'cloudfront-viewer-address') || '').trim();
  if (!raw) {
    return 'unknown';
  }
  const colon = raw.lastIndexOf(':');
  return colon > 0 ? raw.slice(0, colon) : raw;
}

/** Returns the lowercased host x-forwarded-host names, without a port, or an empty string. */
function forwardedHost(event) {
  return (header(event, 'x-forwarded-host') || '').toLowerCase().split(':')[0];
}

/**
 * Resolves the host the viewer used from x-forwarded-host, falling back to
 * SITE_HOST so a spoofed header cannot steer a redirect.
 */
function viewerHost(event) {
  const forwarded = forwardedHost(event);
  return ALLOWED_HOSTS.has(forwarded) ? forwarded : env.SITE_HOST;
}

/** True when `host` is COOKIE_DOMAIN or one of its subdomains, so the domain-scoped cookies reach it. */
function underCookieDomain(host) {
  const domain = String(env.COOKIE_DOMAIN || '').toLowerCase();
  return domain !== '' && (host === domain || host.endsWith(`.${domain}`));
}

/**
 * True when a login request arrived on a host that shares the session cookies
 * but cannot be a Cognito callback: a host under COOKIE_DOMAIN that is not one of
 * ALLOWED_HOSTS, such as a wildcard status page served by a second gated
 * distribution. Never true when host scoped, since such a host would not receive
 * the cookies.
 */
function needsSiteHostLogin(event) {
  const forwarded = forwardedHost(event);
  return !hostScoped() && forwarded !== '' && !ALLOWED_HOSTS.has(forwarded) && underCookieDomain(forwarded);
}

/**
 * Accepts an absolute-path target on the signing host, or, unless host scoped, an
 * https URL on a host under COOKIE_DOMAIN with no credentials or port. Anything
 * else, anything under the auth prefix, and anything holding a control character
 * (which a browser strips, so /<tab>/evil.com would become //evil.com) collapses
 * to the site root.
 *
 * @param {unknown} value The requested next target.
 * @returns {string} A path starting with a single slash, or an https URL.
 */
function safeNext(value) {
  if (typeof value !== 'string' || value === '' || /[\u0000-\u001f\u007f]/.test(value)) {
    return '/';
  }
  if (value.startsWith('https://') && !hostScoped()) {
    return safeCrossHostNext(value);
  }
  if (!value.startsWith('/') || value.startsWith('//') || value.startsWith('/\\') || value.includes('\\')) {
    return '/';
  }
  if (value.startsWith(AUTH_PREFIX)) {
    return '/';
  }
  return value;
}

/** Validates an https next target on another host under COOKIE_DOMAIN, returning '/' for anything else. */
function safeCrossHostNext(value) {
  let url;
  try {
    url = new URL(value);
  } catch {
    return '/';
  }
  if (url.protocol !== 'https:' || url.username || url.password || url.port || value.includes('\\')) {
    return '/';
  }
  if (!underCookieDomain(url.hostname) || url.pathname.startsWith(AUTH_PREFIX)) {
    return '/';
  }
  return `${url.origin}${url.pathname}${url.search}`;
}

/** Builds a Secure, HttpOnly, SameSite=Lax Set-Cookie value. */
function cookie(name, value, attrs) {
  const parts = [`${name}=${value}`, 'Path=' + (attrs.path || '/'), 'Secure', 'HttpOnly', 'SameSite=Lax'];
  if (attrs.domain) {
    parts.push(`Domain=${attrs.domain}`);
  }
  if (attrs.maxAge !== undefined) {
    parts.push(`Max-Age=${attrs.maxAge}`);
  }
  return parts.join('; ');
}

/** True when COOKIE_SCOPE asks for host-only cookies signed for the one host that issued them. */
function hostScoped() {
  return env.COOKIE_SCOPE === 'host';
}

/** Returns the Domain attribute for session cookies: none when host scoped, COOKIE_DOMAIN otherwise. */
function sessionCookieDomain() {
  return hostScoped() ? undefined : env.COOKIE_DOMAIN;
}

/** Returns Set-Cookie values that expire every signed session cookie. */
function clearedSessionCookies() {
  return SESSION_COOKIES.map((name) => cookie(name, '', { domain: sessionCookieDomain(), maxAge: 0 }));
}

/**
 * Lists every domain whose session cookies this gate never issues but the browser
 * still sends here, nearest first. That is every strict parent of COOKIE_DOMAIN
 * with at least two labels: staging.app.example.com gives app.example.com and
 * example.com, where a gate on a parent environment would issue them. When host
 * scoped it is COOKIE_DOMAIN itself as well, so a domain cookie left from before
 * the switch to host-only cookies is expired rather than doubling the set.
 */
function parentCookieDomains() {
  const labels = String(env.COOKIE_DOMAIN || '').toLowerCase().split('.').filter(Boolean);
  const out = [];
  for (let i = hostScoped() ? 0 : 1; i <= labels.length - 2; i += 1) {
    out.push(labels.slice(i).join('.'));
  }
  return out;
}

/** Collects every value the request carries for each cookie name, duplicates included. */
function cookieValues(event) {
  const out = {};
  for (const raw of event.cookies || []) {
    const i = raw.indexOf('=');
    if (i > 0) {
      const name = raw.slice(0, i).trim();
      (out[name] = out[name] || []).push(raw.slice(i + 1).trim());
    }
  }
  return out;
}

/**
 * True when the request carries CloudFront session cookies this gate did not
 * issue: a Key-Pair-Id other than its own, or a second value for any of the session
 * cookie names. That is a gate on a parent domain, for example production at
 * app.example.com seen from staging.app.example.com. CloudFront refuses every
 * request that carries two sets, so this gate's own cookies cannot work beside them.
 */
function foreignSessionPresent(event) {
  const values = cookieValues(event);
  if (SESSION_COOKIES.some((name) => (values[name] || []).length > 1)) {
    return true;
  }
  return (values['CloudFront-Key-Pair-Id'] || []).some((kid) => kid !== env.KEY_PAIR_ID);
}

/**
 * Returns Set-Cookie values that expire the session cookies on every parent
 * domain when a foreign set is present, and nothing otherwise. This signs the
 * browser out of the parent environment's gate, which is the only way this one can
 * be used: the browser keeps sending a parent domain cookie to every subdomain.
 */
function evictedParentCookies(event) {
  if (!foreignSessionPresent(event)) {
    return [];
  }
  const out = [];
  for (const domain of parentCookieDomains()) {
    for (const name of SESSION_COOKIES) {
      out.push(cookie(name, '', { domain, maxAge: 0 }));
    }
  }
  return out;
}

const PAGE_STYLE = 'body{font:16px/1.5 system-ui,sans-serif;max-width:32rem;margin:6rem auto;padding:0 1rem;color:#222}h1{font-size:1.4rem}a{color:#0a58ca}';
const PERMISSIONS_POLICY = 'accelerometer=(), autoplay=(), camera=(), display-capture=(), encrypted-media=(), fullscreen=(), geolocation=(), gyroscope=(), magnetometer=(), microphone=(), midi=(), payment=(), picture-in-picture=(), publickey-credentials-get=(), screen-wake-lock=(), sync-xhr=(), usb=(), xr-spatial-tracking=()';

/** Returns the CSP source expression for the SHA-256 hash of an inline element's text. */
function sha256Source(text) {
  return `'sha256-${crypto.createHash('sha256').update(text, 'utf8').digest('base64')}'`;
}

/**
 * Builds the Content-Security-Policy for a gate response: nothing loads but a page's
 * own inline style and, when given, its one inline script, each pinned by hash. An
 * empty body, such as a redirect, allows neither. The pages carry no form, so
 * form-action is 'none'.
 */
function contentSecurityPolicy(body, script) {
  const directives = ["default-src 'none'"];
  if (body) {
    directives.push(`style-src ${sha256Source(PAGE_STYLE)}`);
  }
  if (script) {
    directives.push(`script-src ${sha256Source(script)}`);
  }
  directives.push("form-action 'none'", "frame-ancestors 'none'", "base-uri 'none'");
  return directives.join('; ');
}

/** Builds a payload 2.0 HTML response with no-store and the gate's security headers; `extra.script` names the page's inline script for the CSP. */
function respond(statusCode, body, extra = {}) {
  return {
    statusCode,
    headers: {
      'content-type': 'text/html; charset=utf-8',
      'cache-control': 'no-store',
      'strict-transport-security': 'max-age=31536000; includeSubDomains',
      'content-security-policy': contentSecurityPolicy(body, extra.script),
      'permissions-policy': PERMISSIONS_POLICY,
      'cross-origin-opener-policy': 'same-origin',
      'cross-origin-embedder-policy': 'require-corp',
      'x-content-type-options': 'nosniff',
      'referrer-policy': 'no-referrer',
      ...(extra.headers || {}),
    },
    cookies: extra.cookies || [],
    body: body || '',
  };
}

/** Builds a 302 to `location` carrying the given cookies. */
function redirect(location, cookies) {
  return respond(302, '', { headers: { location }, cookies });
}

/** Renders the minimal HTML page used for every non-redirect response. */
function page(title, message) {
  return `<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>${title}</title><style>${PAGE_STYLE}</style></head><body><h1>${title}</h1><p>${message}</p></body></html>`;
}

/**
 * Signs a CloudFront custom policy with RSA-SHA256 and returns the session
 * cookies, including CloudFront-Hash-Algorithm=SHA256 so CloudFront and the API
 * authorizer verify with the same algorithm. The policy covers every host under
 * COOKIE_DOMAIN and the cookies carry that Domain, unless COOKIE_SCOPE is host:
 * then the policy covers `host` alone and the cookies are host-only, so no other
 * host ever receives them.
 *
 * @param {crypto.KeyObject | string} signingKey The gate's RSA private key.
 * @param {string} host The viewer host completing sign-in, already checked against ALLOWED_HOSTS.
 * @returns {string[]} Set-Cookie values for the policy, signature, key pair id and hash algorithm.
 */
function signedCookies(signingKey, host) {
  const expires = Math.floor(Date.now() / 1000) + SESSION_SECONDS;
  const policy = JSON.stringify({
    Statement: [
      {
        Resource: hostScoped() ? `https://${host}/*` : `https://*${env.COOKIE_DOMAIN}/*`,
        Condition: { DateLessThan: { 'AWS:EpochTime': expires } },
      },
    ],
  });
  const signature = crypto.createSign('RSA-SHA256').update(policy, 'utf8').sign(signingKey);
  const attrs = { domain: sessionCookieDomain(), maxAge: SESSION_SECONDS };
  return [
    cookie('CloudFront-Policy', cloudFrontSafeBase64(Buffer.from(policy, 'utf8')), attrs),
    cookie('CloudFront-Signature', cloudFrontSafeBase64(signature), attrs),
    cookie('CloudFront-Key-Pair-Id', env.KEY_PAIR_ID, attrs),
    cookie('CloudFront-Hash-Algorithm', 'SHA256', attrs),
  ];
}

/**
 * Starts sign-in: stores the state, next target and PKCE verifier in a short-lived
 * HttpOnly cookie and redirects to Cognito with the S256 challenge. A request on a
 * host that cannot be a callback but shares the cookies is first sent to SITE_HOST's
 * login with its full URL as next, so the state cookie and the callback share a host.
 *
 * @param {object} event The payload 2.0 Lambda function URL event.
 * @returns {object} A 302 to the Cognito authorize endpoint, or to SITE_HOST's login.
 */
function login(event) {
  const next = safeNext((event.queryStringParameters || {}).next);
  if (needsSiteHostLogin(event)) {
    const target = next.startsWith('https://') ? next : `https://${forwardedHost(event)}${next}`;
    return redirect(`https://${env.SITE_HOST}${AUTH_PREFIX}login?next=${encodeURIComponent(target)}`, []);
  }
  const host = viewerHost(event);
  const state = crypto.randomBytes(24).toString('base64url');
  const { verifier, challenge } = pkcePair();
  const redirectUri = `https://${host}${AUTH_PREFIX}callback`;

  const authorize = new URL(`${env.COGNITO_DOMAIN}/oauth2/authorize`);
  authorize.searchParams.set('client_id', env.CLIENT_ID);
  authorize.searchParams.set('response_type', 'code');
  authorize.searchParams.set('scope', 'openid email');
  authorize.searchParams.set('redirect_uri', redirectUri);
  authorize.searchParams.set('state', state);
  authorize.searchParams.set('code_challenge', challenge);
  authorize.searchParams.set('code_challenge_method', 'S256');

  const stateCookie = cookie(STATE_COOKIE, `${state}.${b64url(next)}.${verifier}`, { path: AUTH_PREFIX, maxAge: 600 });
  return redirect(authorize.toString(), [stateCookie, ...evictedParentCookies(event)]);
}

/** Decodes a JWT payload without verifying it. */
function decodeJwtPayload(token) {
  const parts = String(token).split('.');
  if (parts.length !== 3) {
    throw new Error('id_token is not a JWT');
  }
  return JSON.parse(fromB64url(parts[1]));
}

/**
 * Completes sign-in: checks state, exchanges the code and PKCE verifier for tokens
 * as a public client, validates the id token claims and the email allow list, then
 * issues the signed cookies.
 *
 * @param {object} event The payload 2.0 Lambda function URL event.
 * @returns {Promise<object>} A redirect carrying the session cookies, or an error page.
 */
async function callback(event) {
  const host = viewerHost(event);
  const query = event.queryStringParameters || {};
  const cookies = parseCookies(event);
  const clearState = cookie(STATE_COOKIE, '', { path: AUTH_PREFIX, maxAge: 0 });

  if (query.error) {
    return respond(400, page('Sign-in failed', `Cognito reported: ${escapeHtml(query.error_description || query.error)}. <a href="${AUTH_PREFIX}login">Try again</a>.`), { cookies: [clearState] });
  }

  const { state: expectedState, next, verifier } = parseStateCookie(cookies[STATE_COOKIE]);

  if (!query.code || !query.state || !expectedState || !verifier || !timingSafeEqualStrings(query.state, expectedState)) {
    return respond(400, page('Sign-in expired', `The sign-in attempt did not match this browser session. <a href="${AUTH_PREFIX}login">Start again</a>.`), { cookies: [clearState] });
  }

  const { signingKey } = await secrets();
  const form = new URLSearchParams({
    grant_type: 'authorization_code',
    client_id: env.CLIENT_ID,
    code: query.code,
    code_verifier: verifier,
    redirect_uri: `https://${host}${AUTH_PREFIX}callback`,
  });

  const tokenResponse = await fetch(`${env.COGNITO_DOMAIN}/oauth2/token`, {
    method: 'POST',
    headers: { 'content-type': 'application/x-www-form-urlencoded' },
    body: form.toString(),
  });

  if (!tokenResponse.ok) {
    const text = await tokenResponse.text();
    console.error('token exchange failed', tokenResponse.status, text.slice(0, 500));
    return respond(400, page('Sign-in failed', `The authorization code could not be exchanged. <a href="${AUTH_PREFIX}login">Try again</a>.`), { cookies: [clearState] });
  }

  const tokens = await tokenResponse.json();
  const claims = decodeJwtPayload(tokens.id_token);
  const now = Math.floor(Date.now() / 1000);

  if (claims.iss !== env.COGNITO_ISSUER || claims.aud !== env.CLIENT_ID || claims.token_use !== 'id' || !(claims.exp > now)) {
    console.error('rejected id token claims', { iss: claims.iss, aud: claims.aud, token_use: claims.token_use });
    return respond(401, page('Sign-in refused', 'The identity token did not belong to this site.'), { cookies: [clearState] });
  }

  const email = String(claims.email || '').toLowerCase();
  if (ALLOWED_EMAILS.size > 0 && !ALLOWED_EMAILS.has(email)) {
    console.warn('email not on the allow list', email);
    return respond(401, page('Not allowed', `${escapeHtml(email)} is not on the access list for this environment.`), { cookies: [clearState] });
  }

  console.log(JSON.stringify({
    message: 'session issued',
    event: 'gate_sign_in',
    email,
    host,
    next,
    ip: viewerIp(event),
    user_agent: String(header(event, 'user-agent') || '').slice(0, 256),
  }));
  const location = next.startsWith('https://') ? next : `https://${host}${next}`;
  return redirect(location, [clearState, ...evictedParentCookies(event), ...signedCookies(signingKey, host)]);
}

/** Clears the session cookies and redirects to the Cognito logout endpoint. */
function logout(event) {
  const host = viewerHost(event);
  const url = new URL(`${env.COGNITO_DOMAIN}/logout`);
  url.searchParams.set('client_id', env.CLIENT_ID);
  url.searchParams.set('logout_uri', `https://${host}${AUTH_PREFIX}logged-out`);
  return redirect(url.toString(), clearedSessionCookies());
}

/** Renders the signed-out page and clears the session cookies again. */
function loggedOut() {
  return respond(200, page('Signed out', `Your staging session has ended. <a href="/">Sign in again</a>.`), { cookies: clearedSessionCookies() });
}

/**
 * Renders the page CloudFront serves, through a 403 custom error response, when a
 * signed behavior refuses a request for want of a session. CloudFront checks the
 * signed cookies before the viewer-request function runs, so the function cannot
 * redirect there; the browser still shows the refused URL, so the page sends it to
 * login with that URL as next. It stays put under the auth prefix, and a second
 * bounce within BOUNCE_MS stops on the page with a link rather than looping when
 * fresh cookies are still refused. The distribution maps every 403 here, so the
 * sign-in refusals below answer 401 to keep their own message.
 */
function sessionRequired() {
  const login = JSON.stringify(`${AUTH_PREFIX}login`).replace(/</g, '\\u003c');
  const prefix = JSON.stringify(AUTH_PREFIX).replace(/</g, '\\u003c');
  const script = `(function(){var l=${login},n=Date.now(),a=document.getElementById('l'),p=location.pathname,h=l+'?next='+encodeURIComponent(p+location.search);a.href=h;if(p.indexOf(${prefix})===0){return;}try{var t=Number(sessionStorage.getItem('${BOUNCE_KEY}'));if(t&&n-t<${BOUNCE_MS}){sessionStorage.removeItem('${BOUNCE_KEY}');return;}sessionStorage.setItem('${BOUNCE_KEY}',String(n));}catch(e){}location.replace(h);})();`;
  const body = page('Sign-in required', `This staging site needs a session. <a id="l" href="${AUTH_PREFIX}login">Sign in</a>.`)
    .replace('</body>', `<script>${script}</script></body>`);
  return respond(200, body, { script });
}

/** Escapes HTML special characters for interpolation into a page. */
function escapeHtml(s) {
  return String(s).replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c]);
}

/** Constant-time string comparison. */
function timingSafeEqualStrings(a, b) {
  const ab = Buffer.from(String(a));
  const bb = Buffer.from(String(b));
  return ab.length === bb.length && crypto.timingSafeEqual(ab, bb);
}

/** Access gate login handler, routing the login, callback, logout, logged-out and session-required paths. */
exports.handler = async (event) => {
  const method = ((event.requestContext || {}).http || {}).method || 'GET';
  const path = event.rawPath || '/';

  if (method !== 'GET' && method !== 'HEAD') {
    return respond(405, page('Method not allowed', ''), { headers: { allow: 'GET, HEAD' } });
  }

  try {
    switch (path) {
      case `${AUTH_PREFIX}login`:
        return login(event);
      case `${AUTH_PREFIX}callback`:
        return await callback(event);
      case `${AUTH_PREFIX}logout`:
        return logout(event);
      case `${AUTH_PREFIX}logged-out`:
        return loggedOut();
      case `${AUTH_PREFIX}session-required`:
        return sessionRequired();
      default:
        return respond(404, page('Not found', ''));
    }
  } catch (err) {
    console.error('access gate error', err);
    return respond(500, page('Something went wrong', `The sign-in service hit an error. <a href="${AUTH_PREFIX}login">Try again</a>.`));
  }
};
