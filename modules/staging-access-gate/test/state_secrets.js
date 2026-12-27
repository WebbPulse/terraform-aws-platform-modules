/**
 * Pins the shape that keeps every gate secret out of Terraform state and plan
 * (PLAT-618, SEC-56): no generated secret is a managed resource, SSM values are
 * write-only, the login client is public, and the keygen Lambda can write its one
 * parameter but read nothing back.
 */

const assert = require('node:assert');
const fs = require('node:fs');
const path = require('node:path');

/**
 * Returns the body of the first `<kind> "<type>" "<name>"` block in `text`.
 *
 * @param {string} text Concatenated Terraform source.
 * @param {string} kind Block keyword, such as resource or ephemeral.
 * @param {string} type Resource type.
 * @param {string} name Resource name.
 * @returns {string} The block, braces included.
 * @throws {Error} When the block is missing or unterminated.
 */
function block(text, kind, type, name) {
  const start = text.indexOf(`${kind} "${type}" "${name}" {`);
  assert(start >= 0, `${kind} ${type}.${name} is declared`);
  let depth = 0;
  for (let i = text.indexOf('{', start); i < text.length; i += 1) {
    if (text[i] === '{') depth += 1;
    if (text[i] === '}') { depth -= 1; if (depth === 0) return text.slice(start, i + 1); }
  }
  throw new Error(`unterminated ${type}.${name}`);
}

module.exports = async () => {
  const dir = path.join(__dirname, '..');
  const tf = fs.readdirSync(dir).filter((f) => f.endsWith('.tf')).map((f) => fs.readFileSync(path.join(dir, f), 'utf8')).join('\n');

  assert(!/resource\s+"random_password"/.test(tf), 'no random_password resource: its result is stored in state');
  assert(!/resource\s+"tls_private_key"/.test(tf), 'no tls_private_key resource: its private key is stored in state');
  assert(!/required_providers[\s\S]*\btls\s*=/.test(fs.readFileSync(path.join(dir, 'versions.tf'), 'utf8')), 'the tls provider is no longer required');
  block(tf, 'ephemeral', 'random_password', 'origin_verify');

  const ssmParams = [...tf.matchAll(/resource\s+"aws_ssm_parameter"\s+"([^"]+)"/g)].map((m) => m[1]);
  assert.deepStrictEqual([...ssmParams].sort(), ['origin_verify', 'signing_key_pair_id'], 'Terraform manages only the write-only origin_verify and the public signing_key_pair_id; the keygen Lambda owns the signing key and the client secret is gone');
  const kpid = block(tf, 'resource', 'aws_ssm_parameter', 'signing_key_pair_id');
  assert(/type\s*=\s*"String"/.test(kpid), 'signing_key_pair_id is a plain String: a key pair id is public');
  assert(/value\s*=\s*aws_cloudfront_public_key\.signing\.id\b/.test(kpid), 'signing_key_pair_id holds only the public key id');
  const ov = block(tf, 'resource', 'aws_ssm_parameter', 'origin_verify');
  assert(/value_wo\s*=\s*ephemeral\.random_password\.origin_verify\.result/.test(ov), 'origin_verify is written from the ephemeral value');
  assert(/value_wo_version\s*=\s*var\.origin_verify_version/.test(ov), 'origin_verify rotates on origin_verify_version');
  assert(!/^\s*(value|insecure_value)\s*=/m.test(ov), 'origin_verify sets no stored value');

  const authorizer = block(tf, 'resource', 'aws_lambda_function', 'authorizer');
  assert(/depends_on\s*=\s*\[[^\]]*\baws_ssm_parameter\.origin_verify\b/.test(authorizer), 'the authorizer is updated only after the new origin verify value is written');
  assert(/ORIGIN_VERIFY_VERSION\s*=\s*tostring\(var\.origin_verify_version\)/.test(tf), 'the authorizer environment carries the version number, not the value');
  assert.strictEqual([...tf.matchAll(/random_password\.origin_verify\.result/g)].length, 1, 'the origin verify value goes to the SSM parameter and nowhere else');

  assert(/removed\s*{\s*from\s*=\s*aws_ssm_parameter\.signing_key[\s\S]*?destroy\s*=\s*false/.test(tf), 'the signing key parameter leaves state without being deleted, so the gate keeps working until keygen overwrites it');

  const client = block(tf, 'resource', 'aws_cognito_user_pool_client', 'login');
  assert(/generate_secret\s*=\s*false/.test(client), 'the login client is public and has no secret to store');

  const policy = block(tf, 'resource', 'aws_iam_role_policy', 'keygen');
  const ssmActions = [...policy.matchAll(/"(ssm:[A-Za-z]+)"/g)].map((m) => m[1]);
  assert.deepStrictEqual(ssmActions, ['ssm:PutParameter'], 'the keygen role may only write SSM, never read the key back');
  assert(/ssm:PutParameter"\]\s*\n\s*Resource\s*=\s*local\.signing_key_parameter_arn/.test(policy), 'the write is scoped to the one signing key parameter');
  assert(!/kms:Decrypt/.test(policy), 'the keygen role cannot decrypt');
  assert(!/"\*"/.test(policy), 'no wildcard resource on the keygen role');

  const fn = block(tf, 'resource', 'aws_lambda_function', 'keygen');
  assert(!/environment\s*{/.test(fn), 'the keygen Lambda takes no environment');
  const invocation = block(tf, 'resource', 'aws_lambda_invocation', 'keygen');
  assert(/signing_key_version\s*=\s*tostring\(var\.signing_key_version\)/.test(invocation), 'a signing_key_version bump re-runs keygen');
  assert(/jsondecode\(aws_lambda_invocation\.keygen\.result\)\.public_key_pem/.test(tf), 'only the public key is read from the invocation result');

  const login = block(tf, 'resource', 'aws_iam_role_policy', 'login');
  assert(!/client_secret/.test(login), 'the login role has no client secret grant');
  assert(!/CLIENT_SECRET/.test(block(tf, 'resource', 'aws_lambda_function', 'login')), 'the login Lambda is not configured with a client secret');

  console.log('state secrets tests passed');
};
