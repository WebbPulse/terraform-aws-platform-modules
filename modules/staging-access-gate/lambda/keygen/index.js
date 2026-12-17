'use strict';

/**
 * Generates the access gate's RSA cookie signing key pair, writes the private half
 * straight to its SSM SecureString parameter and returns only the public half. The
 * private key is never returned, logged or held anywhere but this invocation's
 * memory, so it never reaches the aws_lambda_invocation result in Terraform state.
 */

const crypto = require('node:crypto');

const MODULUS_LENGTH = 2048;

/**
 * Generates one RSA key pair in the PEM encodings CloudFront and the login Lambda use.
 *
 * @returns {{ privateKeyPem: string, publicKeyPem: string }} A PKCS#1 private key and an
 *   SPKI public key.
 */
function generateKeyPair() {
  const { privateKey, publicKey } = crypto.generateKeyPairSync('rsa', {
    modulusLength: MODULUS_LENGTH,
    publicKeyEncoding: { type: 'spki', format: 'pem' },
    privateKeyEncoding: { type: 'pkcs1', format: 'pem' },
  });
  return { privateKeyPem: privateKey, publicKeyPem: publicKey };
}

/**
 * Creates a key pair, stores its private half through the given SSM adapter and
 * returns the public half.
 *
 * @param {{ putSecureString: (name: string, value: string) => Promise<void> }} ssm
 *   Writes one SecureString parameter, overwriting any value already there.
 * @param {{ parameter_name?: unknown }} event The invocation input.
 * @param {() => { privateKeyPem: string, publicKeyPem: string }} [generate] The key pair source.
 * @returns {Promise<{ public_key_pem: string }>} The public key, and nothing else.
 * @throws {Error} When the input does not name an SSM parameter path.
 */
async function keygen(ssm, event, generate = generateKeyPair) {
  const name = event && event.parameter_name;
  if (typeof name !== 'string' || !name.startsWith('/')) {
    throw new Error('input must carry parameter_name, an SSM parameter path');
  }
  const { privateKeyPem, publicKeyPem } = generate();
  await ssm.putSecureString(name, privateKeyPem);
  return { public_key_pem: publicKeyPem };
}

/**
 * Runs `call`, retrying an AccessDeniedException a few times. The role's policy is
 * created in the same apply as the first invocation, and IAM can take seconds to
 * make it effective.
 *
 * @template T
 * @param {() => Promise<T>} call The request to make.
 * @param {{ attempts?: number, delayMs?: number, sleep?: (ms: number) => Promise<void> }} [options]
 *   Retry count, base delay and the wait function.
 * @returns {Promise<T>} The call's result.
 * @throws {Error} The last error, or any error that is not an access denial.
 */
async function withRetry(call, { attempts = 6, delayMs = 1000, sleep = (ms) => new Promise((r) => setTimeout(r, ms)) } = {}) {
  for (let attempt = 1; ; attempt += 1) {
    try {
      return await call();
    } catch (err) {
      if (!err || err.name !== 'AccessDeniedException' || attempt >= attempts) {
        throw err;
      }
      await sleep(delayMs * attempt);
    }
  }
}

/**
 * Builds the SSM adapter on the AWS SDK bundled with the Lambda runtime. It can only
 * write: the role grants ssm:PutParameter on the one parameter and no read.
 *
 * @returns {{ putSecureString: (name: string, value: string) => Promise<void> }} The adapter.
 */
function sdkSsm() {
  const { SSMClient, PutParameterCommand } = require('@aws-sdk/client-ssm');
  const client = new SSMClient({});
  return {
    putSecureString: async (name, value) => {
      await withRetry(() => client.send(new PutParameterCommand({
        Name: name,
        Value: value,
        Type: 'SecureString',
        Tier: 'Standard',
        Overwrite: true,
      })));
    },
  };
}

let ssmAdapter = null;

/**
 * Lambda entry point, invoked by aws_lambda_invocation on create and whenever
 * signing_key_version changes.
 *
 * @param {{ parameter_name?: unknown }} event The invocation input.
 * @returns {Promise<{ public_key_pem: string }>} The public key only.
 */
async function handler(event) {
  ssmAdapter = ssmAdapter || sdkSsm();
  return keygen(ssmAdapter, event);
}

module.exports = { handler, keygen, generateKeyPair, withRetry };
