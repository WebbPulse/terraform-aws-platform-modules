import cf from 'cloudfront';

async function appHandler(event) {
  var request = event.request;
  var host = request.headers.host ? request.headers.host.value : '';
  var slug;
  try {
    slug = await cf.kvs().get(host);
  } catch (e) {
    return { statusCode: 404, statusDescription: 'Not Found' };
  }
  request.uri = '/' + slug + request.uri;
  return request;
}
