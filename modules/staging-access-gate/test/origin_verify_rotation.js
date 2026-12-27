/**
 * Proves an origin_verify_version bump retires the old value (PLAT-994): a warm
 * authorizer keeps the value it cached, and the fresh execution environment Lambda
 * starts after the configuration change reads the new one from SSM.
 */

const assert = require('node:assert');
const { SSMClient } = require('@aws-sdk/client-ssm');
const { loadAuthorizer } = require('./package.js');

/**
 * Builds a direct caller's authorizer event.
 *
 * @param {string} value The origin verification value presented.
 * @returns {object} The payload 2.0 REQUEST authorizer event.
 */
function directCall(value) {
  return { requestContext: { http: { method: 'GET' } }, headers: { 'x-origin-verify': value } };
}

/**
 * Runs the rotation assertions, then restores the SSM stub and the environment.
 *
 * @returns {Promise<void>}
 */
module.exports = async function run() {
  const originalSend = SSMClient.prototype.send;
  const originalVersion = process.env.ORIGIN_VERIFY_VERSION;
  let stored = 'OLD-VALUE';
  SSMClient.prototype.send = async () => ({ Parameter: { Value: stored } });
  try {
    process.env.ORIGIN_VERIFY_VERSION = '1';
    const warm = loadAuthorizer();
    assert.deepStrictEqual(await warm.handler(directCall('OLD-VALUE')), { isAuthorized: true }, 'the first value is accepted');

    stored = 'NEW-VALUE';
    assert.deepStrictEqual(await warm.handler(directCall('OLD-VALUE')), { isAuthorized: true }, 'a warm environment keeps the old value, which is why the function configuration must change');

    process.env.ORIGIN_VERIFY_VERSION = '2';
    const fresh = loadAuthorizer();
    assert.deepStrictEqual(await fresh.handler(directCall('OLD-VALUE')), { isAuthorized: false }, 'a fresh environment refuses the old value');
    assert.deepStrictEqual(await fresh.handler(directCall('NEW-VALUE')), { isAuthorized: true }, 'a fresh environment accepts the new value');
  } finally {
    SSMClient.prototype.send = originalSend;
    if (originalVersion === undefined) {
      delete process.env.ORIGIN_VERIFY_VERSION;
    } else {
      process.env.ORIGIN_VERIFY_VERSION = originalVersion;
    }
  }
};
