// CloudFront Function (viewer request, cloudfront-js-2.0) for the React app's bucket.
//
// The app has client-side routes (/files/<id>, /trash, /s/<token>) that don't exist as
// objects in S3. Serve index.html for them and let React Router pick the page. Real files
// (/assets/index-abc123.js, /favicon.svg) have a dot in their last segment and pass
// through unchanged.
//
// Why not CloudFront "custom error responses" (403/404 → index.html)? They apply to the
// WHOLE distribution, so an API 404 under /api/* would turn into an HTML page.
// /api/* never reaches this function: it's attached to the S3 behaviours only.
//
// Tested by infra/live/functions/spa-routing.test.mjs (npm run test:infra).
function handler(event) {
  var request = event.request;
  var lastSegment = request.uri.substring(request.uri.lastIndexOf('/') + 1);

  if (lastSegment.indexOf('.') === -1) {
    request.uri = '/index.html';
  }
  return request;
}
