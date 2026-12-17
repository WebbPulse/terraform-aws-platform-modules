/**
 * Covers the confirm Lambda that moves a new gate user to CONFIRMED with a password
 * nobody sees, and pins that no user password ever reaches Terraform state.
 */

const assert = require('node:assert');
const fs = require('node:fs');
const path = require('node:path');
const { confirm, generatePassword, withRetry } = require('../lambda/confirm/index.js');

/** Builds a fake Cognito adapter that reports `status` and records every password set. */
function fakeCognito(status) {
  const sets = [];
  return {
    sets,
    getStatus: async () => status,
    setPermanentPassword: async (poolId, username, password) => { sets.push({ poolId, username, password }); },
  };
}

/** Returns the body of the first `resource "<type>" "<name>"` block in `text`. */
function resourceBlock(text, type, name) {
  const start = text.indexOf(`resource "${type}" "${name}" {`);
  assert(start >= 0, `${type}.${name} is declared`);
  let depth = 0;
  for (let i = text.indexOf('{', start); i < text.length; i += 1) {
    if (text[i] === '{') depth += 1;
    if (text[i] === '}') { depth -= 1; if (depth === 0) return text.slice(start, i + 1); }
  }
  throw new Error(`unterminated ${type}.${name}`);
}

module.exports = async () => {
  const pending = fakeCognito('FORCE_CHANGE_PASSWORD');
  const out = await confirm(pending, { user_pool_id: 'us-west-2_abc', username: 'owner@example.com' });
  assert.deepStrictEqual(out, { username: 'owner@example.com', previous_status: 'FORCE_CHANGE_PASSWORD', action: 'confirmed' });
  assert.strictEqual(pending.sets.length, 1, 'a FORCE_CHANGE_PASSWORD user gets exactly one permanent password');
  const pw = pending.sets[0].password;
  assert.strictEqual(pending.sets[0].poolId, 'us-west-2_abc');
  assert.strictEqual(pending.sets[0].username, 'owner@example.com');
  assert(!JSON.stringify(out).includes(pw), 'the invocation result, which Terraform stores, must not carry the password');

  for (let i = 0; i < 200; i += 1) {
    const p = generatePassword();
    assert.strictEqual(p.length, 64);
    assert(/[A-Z]/.test(p) && /[a-z]/.test(p) && /[0-9]/.test(p), 'the password meets the pool policy');
    assert(/^[A-Za-z0-9]+$/.test(p));
  }
  assert.notStrictEqual(generatePassword(), generatePassword(), 'every password is fresh');

  for (const status of ['CONFIRMED', 'RESET_REQUIRED', 'UNCONFIRMED']) {
    const settled = fakeCognito(status);
    const res = await confirm(settled, { user_pool_id: 'p', username: 'u@example.com' });
    assert.strictEqual(res.action, 'unchanged', `${status} users keep the password they chose`);
    assert.strictEqual(settled.sets.length, 0);
  }

  for (const bad of [{}, { user_pool_id: 'p' }, { username: 'u' }, { user_pool_id: '', username: 'u' }, null]) {
    await assert.rejects(confirm(fakeCognito('FORCE_CHANGE_PASSWORD'), bad), /user_pool_id and username/);
  }

  const denied = Object.assign(new Error('denied'), { name: 'AccessDeniedException' });
  let calls = 0;
  const waits = [];
  const sleep = async (ms) => { waits.push(ms); };
  assert.strictEqual(await withRetry(async () => { calls += 1; if (calls < 3) throw denied; return 'ok'; }, { sleep }), 'ok');
  assert.deepStrictEqual(waits, [1000, 2000], 'an IAM propagation denial is retried with growing waits');
  calls = 0;
  await assert.rejects(withRetry(async () => { calls += 1; throw denied; }, { attempts: 3, sleep }), /denied/);
  assert.strictEqual(calls, 3, 'retries stop after the attempt limit');
  calls = 0;
  await assert.rejects(withRetry(async () => { calls += 1; throw new Error('boom'); }, { sleep }), /boom/);
  assert.strictEqual(calls, 1, 'other errors are not retried');

  const dir = path.join(__dirname, '..');
  const tf = fs.readdirSync(dir).filter((f) => f.endsWith('.tf')).map((f) => fs.readFileSync(path.join(dir, f), 'utf8')).join('\n');
  const randomPasswords = [...tf.matchAll(/resource\s+"random_password"\s+"([^"]+)"/g)].map((m) => m[1]);
  assert.deepStrictEqual(randomPasswords, ['origin_verify'], 'no random_password may exist for gate users: its result would sit in state (PLAT-597, SEC-56)');
  const user = resourceBlock(tf, 'aws_cognito_user', 'allowed');
  assert(!/^\s*(password|temporary_password)\s*=/m.test(user), 'aws_cognito_user must not set password or temporary_password, both of which are stored in state');
  assert(/message_action\s*=\s*"SUPPRESS"/.test(user), 'gate users are created without a Cognito invitation');
  const fn = resourceBlock(tf, 'aws_lambda_function', 'confirm');
  assert(!/environment\s*{/.test(fn), 'the confirm Lambda takes no environment, so no secret can be configured into it');
  const invocation = resourceBlock(tf, 'aws_lambda_invocation', 'confirm');
  assert(!/password/i.test(invocation), 'the invocation input names the pool and user only');

  console.log('confirm user tests passed');
};
