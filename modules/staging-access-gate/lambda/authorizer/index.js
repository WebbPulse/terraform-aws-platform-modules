'use strict';

const { SSMClient, GetParameterCommand } = require('@aws-sdk/client-ssm');
const { timingSafeEqual, createVerify } = require('node:crypto');
const { readFileSync } = require('node:fs');
const path = require('node:path');

const {
  DEFAULT_JWKS_FETCH_TIMEOUT_MS,
  createIdentityVerifier,
  header,
} = require('./identity.js');

const CONFIG_PATH = path.join(__dirname, 'identity_jwt_config.json');

/**
 * Reads the packaged identity JWT configuration.
 * Returns empty values when the file is unreadable so the gate fails closed.
 */
function loadConfig() {
  try {
    const parsed = JSON.parse(readFileSync(CONFIG_PATH, 'utf8'));
    return {
      routeKeys: Array.isArray(parsed.route_keys) ? parsed.route_keys : [],
      signingPublicKeyPem: typeof parsed.signing_public_key_pem === 'string' ? parsed.signing_public_key_pem : '',
      anonymousPathPrefixes: Array.isArray(parsed.anonymous_path_prefixes) ? parsed.anonymous_path_prefixes : [],
      apiKeyPrefixes: Array.isArray(parsed.api_key_prefixes) ? parsed.api_key_prefixes : [],
      audiences: Array.isArray(parsed.audiences) ? parsed.audiences : [],
      jwksFetchTimeoutMs: Number(parsed.jwks_fetch_timeout_ms) > 0 ? Number(parsed.jwks_fetch_timeout_ms) : DEFAULT_JWKS_FETCH_TIMEOUT_MS,
      publicKeys: Array.isArray(parsed.public_keys) ? parsed.public_keys : [],
    };
  } catch (err) {
    console.error('identity_jwt_config.json could not be read, failing closed:', err.message);
    return {
      routeKeys: [],
      signingPublicKeyPem: '',
      anonymousPathPrefixes: [],
      apiKeyPrefixes: [],
      audiences: [],
      jwksFetchTimeoutMs: DEFAULT_JWKS_FETCH_TIMEOUT_MS,
      publicKeys: [],
    };
  }
}

const CONFIG = loadConfig();

const ssm = new SSMClient({});
const HEADER_NAME = (process.env.HEADER_NAME || 'x-origin-verify').toLowerCase();
const KEY_PAIR_ID = process.env.KEY_PAIR_ID || '';
const PUBLIC_KEY_PEM = CONFIG.signingPublicKeyPem;
const COOKIE_DOMAIN = process.env.COOKIE_DOMAIN || '';
const EXPECTED_RESOURCES = new Set(
  (process.env.COOKIE_RESOURCES || `https://*${COOKIE_DOMAIN}/*`).split(',').map((r) => r.trim()).filter(Boolean),
);

const ISSUER = process.env.IDENTITY_ISSUER || '';
const AUDIENCE = process.env.IDENTITY_AUDIENCE || '';

const ALLOW = { isAuthorized: true };
const DENY = { isAuthorized: false };

let expectedPromise;

/**
 * Resolves the origin verification value from SSM, reading it once per execution
 * environment. Terraform sets ORIGIN_VERIFY_VERSION on the function after it writes
 * a new value, so a rotation replaces every environment that holds the old one.
 *
 * @returns {Promise<string>} The value a direct caller must present.
 */
function expected() {
  if (!expectedPromise) {
    expectedPromise = ssm
      .send(new GetParameterCommand({ Name: process.env.ORIGIN_VERIFY_PARAM, WithDecryption: true }))
      .then((r) => r.Parameter.Value)
      .catch((err) => {
        expectedPromise = undefined;
        throw err;
      });
  }
  return expectedPromise;
}

/**
 * The identity half of this authorizer, shared byte for byte with the http-api
 * module's Lambda authorizer. The JWKS fetch carries the origin verification
 * header, because in the gate topology the issuer is the same API this
 * authorizer guards, so a bare fetch would be refused by the gate itself. The
 * packaged public keys are parsed here, during init, so a token they signed
 * never waits on the issuer's JWKS.
 */
const identity = createIdentityVerifier({
  issuer: ISSUER,
  audience: AUDIENCE,
  audiences: CONFIG.audiences,
  jwksUrl: process.env.IDENTITY_JWKS_URL || undefined,
  jwksTtlSeconds: process.env.IDENTITY_JWKS_TTL_SECONDS,
  jwksFetchTimeoutMs: CONFIG.jwksFetchTimeoutMs,
  jwksRetryBudgetMs: process.env.IDENTITY_JWKS_RETRY_BUDGET_MS,
  clockSkewSeconds: process.env.IDENTITY_CLOCK_SKEW_SECONDS,
  routeKeys: CONFIG.routeKeys,
  apiKeyPrefixes: CONFIG.apiKeyPrefixes,
  anonymousPathPrefixes: CONFIG.anonymousPathPrefixes,
  publicKeys: CONFIG.publicKeys,
  fetchHeaders: async () => {
    try {
      return { [HEADER_NAME]: await expected() };
    } catch (err) {
      console.warn('origin verification value unavailable for the JWKS fetch:', err.message);
      return {};
    }
  },
});

/** Constant-time string comparison. */
function equal(a, b) {
  const ab = Buffer.from(String(a));
  const bb = Buffer.from(String(b));
  return ab.length === bb.length && timingSafeEqual(ab, bb);
}

/** Decodes CloudFront's URL-safe base64 alphabet, where -, _ and ~ stand for +, = and /. */
function fromCloudFrontBase64(value) {
  return Buffer.from(String(value).replace(/-/g, '+').replace(/_/g, '=').replace(/~/g, '/'), 'base64');
}

const MAX_VALUES_PER_COOKIE = 4;

const VERIFY_ALGORITHMS = { SHA1: 'RSA-SHA1', SHA256: 'RSA-SHA256' };

/**
 * Collects every value per cookie name from the payload 2.0 array and from a raw
 * cookie header. Duplicates are kept: a gate on a parent domain, for example
 * production at app.example.com seen from staging.app.example.com, puts a second
 * set of the same names on the request.
 */
function parseCookies(event) {
  const out = {};
  const raw = [];
  if (Array.isArray(event.cookies)) {
    raw.push(...event.cookies);
  }
  const headerValue = header(event, 'cookie');
  if (headerValue) {
    raw.push(...String(headerValue).split(';'));
  }
  for (const pair of raw) {
    const i = pair.indexOf('=');
    if (i > 0) {
      const name = pair.slice(0, i).trim();
      const value = pair.slice(i + 1).trim();
      const list = (out[name] = out[name] || []);
      if (!list.includes(value) && list.length < MAX_VALUES_PER_COOKIE) {
        list.push(value);
      }
    }
  }
  return out;
}

/**
 * Maps the CloudFront-Hash-Algorithm values presented to the verify algorithms to
 * try. No value means SHA1, as it does to CloudFront. Any value other than SHA1 or
 * SHA256 returns an empty list, so the cookies are refused.
 *
 * @param {string[]} values Every CloudFront-Hash-Algorithm value on the request.
 * @returns {string[]} The node:crypto verify algorithms, such as RSA-SHA256.
 */
function verifyAlgorithms(values) {
  if (values.length === 0) {
    return [VERIFY_ALGORITHMS.SHA1];
  }
  if (!values.every((value) => Object.prototype.hasOwnProperty.call(VERIFY_ALGORITHMS, value))) {
    return [];
  }
  return values.map((value) => VERIFY_ALGORITHMS[value]);
}

/**
 * True when this policy and signature pair was signed by this gate's key with
 * `algorithm`, names one of the resources it issues and is unexpired.
 *
 * @param {string} policyCookie The CloudFront-Policy value.
 * @param {string} signatureCookie The CloudFront-Signature value.
 * @param {string} algorithm The node:crypto verify algorithm, RSA-SHA1 or RSA-SHA256.
 * @returns {boolean} Whether the pair admits the request.
 */
function signedPairValid(policyCookie, signatureCookie, algorithm) {
  let statement;
  try {
    const policyJson = fromCloudFrontBase64(policyCookie).toString('utf8');
    const signature = fromCloudFrontBase64(signatureCookie);
    if (!createVerify(algorithm).update(policyJson, 'utf8').verify(PUBLIC_KEY_PEM, signature)) {
      return false;
    }
    statement = (JSON.parse(policyJson).Statement || [])[0];
  } catch (err) {
    console.warn('signed cookie rejected:', err.message);
    return false;
  }

  if (!statement || !EXPECTED_RESOURCES.has(statement.Resource)) {
    return false;
  }
  const expires = ((statement.Condition || {}).DateLessThan || {})['AWS:EpochTime'];
  return typeof expires === 'number' && expires > Math.floor(Date.now() / 1000);
}

/**
 * Verifies the gate's CloudFront signed cookies against this key pair. One of the
 * Key-Pair-Id values must be this gate's, and one policy and signature pair among
 * the values presented must verify with its key under the hash algorithm the
 * CloudFront-Hash-Algorithm cookie names, SHA1 when it is absent. A second set from
 * another gate on a parent domain neither admits nor refuses the request.
 */
function signedCookiesValid(event) {
  if (!KEY_PAIR_ID || !PUBLIC_KEY_PEM || !COOKIE_DOMAIN) {
    return false;
  }

  const cookies = parseCookies(event);
  const keyPairIds = cookies['CloudFront-Key-Pair-Id'] || [];
  const policies = cookies['CloudFront-Policy'] || [];
  const signatures = cookies['CloudFront-Signature'] || [];
  const algorithms = verifyAlgorithms(cookies['CloudFront-Hash-Algorithm'] || []);
  if (!keyPairIds.some((kid) => equal(kid, KEY_PAIR_ID))) {
    return false;
  }
  for (const algorithm of algorithms) {
    for (const policyCookie of policies) {
      for (const signatureCookie of signatures) {
        if (signedPairValid(policyCookie, signatureCookie, algorithm)) {
          return true;
        }
      }
    }
  }
  return false;
}

/**
 * HTTP API REQUEST authorizer (payload 2.0). Admits preflights and anonymous key
 * material paths, then requires the origin verification header or valid gate
 * cookies, and additionally an identity access token on enforced route keys.
 * A bearer matching a configured API key prefix is passed through with no claims
 * context, for the function to verify itself.
 */
exports.handler = async (event) => {
  const method = (((event.requestContext || {}).http || {}).method || '').toUpperCase();

  if (method === 'OPTIONS') {
    return ALLOW;
  }

  if (identity.isAnonymousPath(event)) {
    return ALLOW;
  }

  let gateOk = false;
  const presented = header(event, HEADER_NAME);
  if (presented !== undefined) {
    const want = await expected();
    if (equal(presented, want)) {
      gateOk = true;
    }
  }
  if (!gateOk) {
    gateOk = signedCookiesValid(event);
  }
  if (!gateOk) {
    return DENY;
  }

  if (!identity.requiresIdentityJwt(event)) {
    return ALLOW;
  }

  const token = identity.bearerToken(event);
  if (!token) {
    console.warn('denied: route requires an identity access token and no bearer token was presented');
    return DENY;
  }

  if (identity.isApiKeyBearer(token)) {
    return identity.apiKeyAllow();
  }

  const claims = await identity.verifyAccessToken(token);
  if (!claims) {
    return DENY;
  }

  return { isAuthorized: true, context: identity.claimsContext(claims) };
};

exports.resetJwksCache = identity.resetJwksCache;

/** Returns the anonymous path prefixes loaded from the package. For the tests. */
exports.anonymousPathPrefixes = identity.anonymousPathPrefixes;

/** Returns the sorted route keys the handler is enforcing. For the tests. */
exports.enforcedRouteKeys = identity.enforcedRouteKeys;

/** Returns the bearer token prefixes passed through on JWT routes. For the tests. */
exports.apiKeyPrefixes = identity.apiKeyPrefixes;

/** Returns the sorted kids of the packaged public keys. For the tests. */
exports.seededKids = identity.seededKids;
