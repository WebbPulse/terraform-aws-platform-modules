#!/usr/bin/env python3
"""Render gate.js.tftpl the way Terraform would, with a sample appHandler, for the local tests."""
import pathlib
import re
root = pathlib.Path(__file__).resolve().parent.parent
t = (root / 'cloudfront_functions' / 'gate.js.tftpl').read_text()
app = '''function appHandler(event) {
  var request = event.request;
  var host = request.headers.host && request.headers.host.value;
  if (host === 'staging.example.com') {
    return { statusCode: 301, statusDescription: 'Moved Permanently', headers: { location: { value: 'https://www.staging.example.com' + request.uri }, 'cache-control': { value: 'max-age=300' } } };
  }
  if (host === 'strip-slash.example.com' && request.uri.length > 1 && request.uri.endsWith('/')) {
    request.uri = request.uri.slice(0, -1);
    return request;
  }
  if (request.uri !== '/' && request.uri.lastIndexOf('.') < request.uri.lastIndexOf('/')) { request.uri = request.uri + '/index.html'; }
  return request;
}'''
t = t.replace('${app_handler}', app).replace('${auth_prefix}', '/_auth/').replace('${api_prefix}', '/api/')
BLOCK = re.compile(r'%\{ if unsigned_document_routes ~\}\n(.*?)%\{ endif ~\}\n', re.S)


def render(unsigned: bool) -> str:
    """Resolves the unsigned_document_routes directives the way templatefile does.

    Args:
        unsigned: The value of unsigned_document_routes.

    Returns:
        The rendered function source.
    """
    body = BLOCK.sub(lambda m: m.group(1) if unsigned else '', t)
    return body.replace('${signing_key_pair_id}', 'K1' if unsigned else '')


EXPORTS = '\nmodule.exports = { handler: handler, decodePolicy: decodePolicy };\n'
for name, unsigned in (('gate.rendered.js', False), ('gate.unsigned.rendered.js', True)):
    out = render(unsigned)
    (root / 'test' / name).write_text(out + EXPORTS)
    print('rendered', name, len(out), 'bytes')
