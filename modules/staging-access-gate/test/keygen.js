/**
 * Covers the keygen Lambda that writes the cookie signing key to SSM and hands
 * Terraform only the public half, so no private key reaches state (PLAT-618).
 */

const assert = require('node:assert');
const crypto = require('node:crypto');
const { keygen, generateKeyPair, handler } = require('../lambda/keygen/index.js');

/**
 * Builds a fake SSM adapter that records every write.
 *
 * @returns {{ writes: Array<{ name: string, value: string }>, putSecureString: Function }} The adapter.
 */
function fakeSsm() {
  const writes = [];
  return {
    writes,
    putSecureString: async (name, value) => { writes.push({ name, value }); },
  };
}

module.exports = async () => {
  const ssm = fakeSsm();
  const out = await keygen(ssm, { parameter_name: '/example-staging/access-gate/signing-private-key' });

  assert.deepStrictEqual(Object.keys(out), ['public_key_pem'], 'the result carries the public key and nothing else');
  assert.match(out.public_key_pem, /^-----BEGIN PUBLIC KEY-----\n/, 'the public key is an SPKI PEM, the encoding CloudFront takes');
  assert(!/PRIVATE KEY/.test(JSON.stringify(out)), 'no private key material is in the result Terraform stores');

  assert.strictEqual(ssm.writes.length, 1, 'exactly one SSM write');
  assert.strictEqual(ssm.writes[0].name, '/example-staging/access-gate/signing-private-key');
  assert.match(ssm.writes[0].value, /^-----BEGIN RSA PRIVATE KEY-----\n/, 'the private key goes to SSM as PKCS#1 PEM, the format the login Lambda signs with');
  assert(!JSON.stringify(out).includes(ssm.writes[0].value), 'the stored private key never appears in the result');

  const derived = crypto.createPublicKey(crypto.createPrivateKey(ssm.writes[0].value)).export({ type: 'spki', format: 'pem' });
  assert.strictEqual(derived, out.public_key_pem, 'the returned public key is the half of the stored private key');
  assert.strictEqual(crypto.createPublicKey(out.public_key_pem).asymmetricKeyDetails.modulusLength, 2048, 'RSA 2048, as CloudFront key groups require');

  const policy = '{"Statement":[]}';
  const sig = crypto.createSign('RSA-SHA1').update(policy).sign(ssm.writes[0].value);
  assert(crypto.createVerify('RSA-SHA1').update(policy).verify(out.public_key_pem, sig), 'cookies signed with the stored key verify with the returned key');

  const second = fakeSsm();
  const again = await keygen(second, { parameter_name: '/example-staging/access-gate/signing-private-key' });
  assert.notStrictEqual(again.public_key_pem, out.public_key_pem, 'every invocation is a fresh key pair, which is what a signing_key_version bump relies on');

  for (const bad of [undefined, {}, { parameter_name: '' }, { parameter_name: 'relative/name' }, { parameter_name: 42 }]) {
    const none = fakeSsm();
    await assert.rejects(keygen(none, bad), /parameter_name/, `rejects ${JSON.stringify(bad)}`);
    assert.strictEqual(none.writes.length, 0, 'nothing is written for a bad input');
  }

  const failing = { putSecureString: async () => { throw new Error('write failed'); } };
  await assert.rejects(keygen(failing, { parameter_name: '/p' }), /write failed/, 'a failed write fails the invocation instead of returning a key nobody can sign with');

  const logged = [];
  const saved = { log: console.log, info: console.info, warn: console.warn, error: console.error };
  for (const k of Object.keys(saved)) console[k] = (...args) => { logged.push(args.map(String).join(' ')); };
  try {
    await keygen(fakeSsm(), { parameter_name: '/p' });
  } finally {
    Object.assign(console, saved);
  }
  assert(!logged.some((line) => /PRIVATE KEY/.test(line)), 'the keygen Lambda never logs the private key');

  const pair = generateKeyPair();
  assert.deepStrictEqual(Object.keys(pair).sort(), ['privateKeyPem', 'publicKeyPem']);
  assert.strictEqual(typeof handler, 'function');

  console.log('keygen lambda tests passed');
};
