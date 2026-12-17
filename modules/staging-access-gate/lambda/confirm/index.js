'use strict';

/**
 * Moves a newly created access gate user from FORCE_CHANGE_PASSWORD to CONFIRMED by
 * setting a random permanent password that is generated here, used once and never
 * returned, logged or stored. A CONFIRMED user with a verified email can then set a
 * real password through the hosted UI forgot-password code. Users in any other
 * status are left alone, so a re-run never overwrites a password someone chose.
 */

const crypto = require('node:crypto');

const PASSWORD_LENGTH = 64;
const UPPER = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ';
const LOWER = 'abcdefghijklmnopqrstuvwxyz';
const DIGITS = '0123456789';
const ALPHABET = UPPER + LOWER + DIGITS;

/**
 * Generates a password that meets the pool's policy: upper and lower case letters,
 * a digit, and well over the twelve character minimum.
 *
 * @returns {string} A fresh random password.
 */
function generatePassword() {
  for (;;) {
    let out = '';
    for (let i = 0; i < PASSWORD_LENGTH; i += 1) {
      out += ALPHABET[crypto.randomInt(ALPHABET.length)];
    }
    if ([UPPER, LOWER, DIGITS].every((set) => [...out].some((c) => set.includes(c)))) {
      return out;
    }
  }
}

/**
 * Confirms one user through the given Cognito adapter.
 *
 * @param {{ getStatus: (poolId: string, username: string) => Promise<string>, setPermanentPassword: (poolId: string, username: string, password: string) => Promise<void> }} cognito
 *   Reads a user's status and sets a permanent password.
 * @param {{ user_pool_id?: unknown, username?: unknown }} event The invocation input.
 * @returns {Promise<{ username: string, previous_status: string, action: 'confirmed' | 'unchanged' }>}
 *   What was done, with no password in it.
 * @throws {Error} When the input does not name a pool and a user.
 */
async function confirm(cognito, event) {
  const poolId = event && event.user_pool_id;
  const username = event && event.username;
  if (typeof poolId !== 'string' || poolId === '' || typeof username !== 'string' || username === '') {
    throw new Error('input must carry user_pool_id and username');
  }
  const status = await cognito.getStatus(poolId, username);
  if (status !== 'FORCE_CHANGE_PASSWORD') {
    return { username, previous_status: status, action: 'unchanged' };
  }
  await cognito.setPermanentPassword(poolId, username, generatePassword());
  return { username, previous_status: status, action: 'confirmed' };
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
 * Builds the Cognito adapter on the AWS SDK bundled with the Lambda runtime.
 *
 * @returns {{ getStatus: Function, setPermanentPassword: Function }} The adapter.
 */
function sdkCognito() {
  const {
    CognitoIdentityProviderClient,
    AdminGetUserCommand,
    AdminSetUserPasswordCommand,
  } = require('@aws-sdk/client-cognito-identity-provider');
  const client = new CognitoIdentityProviderClient({});
  return {
    getStatus: async (poolId, username) => {
      const user = await withRetry(() => client.send(new AdminGetUserCommand({ UserPoolId: poolId, Username: username })));
      return user.UserStatus;
    },
    setPermanentPassword: async (poolId, username, password) => {
      await withRetry(() => client.send(new AdminSetUserPasswordCommand({
        UserPoolId: poolId, Username: username, Password: password, Permanent: true,
      })));
    },
  };
}

let cognitoAdapter = null;

/**
 * Lambda entry point, invoked once per user by aws_lambda_invocation.
 *
 * @param {{ user_pool_id?: unknown, username?: unknown }} event The invocation input.
 * @returns {Promise<{ username: string, previous_status: string, action: string }>} The non-secret outcome.
 */
async function handler(event) {
  cognitoAdapter = cognitoAdapter || sdkCognito();
  return confirm(cognitoAdapter, event);
}

module.exports = { handler, confirm, generatePassword, withRetry };
