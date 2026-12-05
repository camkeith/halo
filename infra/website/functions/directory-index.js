// Viewer request (cloudfront-js-2.0): serves directory URLs from their index.html
// (add-website D37). "/" and "/privacy/" gain "index.html"; "/privacy" gains
// "/index.html"; a last segment with a dot (a file) passes unchanged. No logging
// call: the site keeps no request logs.
function handler(event) {
    var request = event.request;
    var uri = request.uri;
    if (uri.endsWith('/')) {
        request.uri = uri + 'index.html';
    } else if (uri.slice(uri.lastIndexOf('/') + 1).indexOf('.') === -1) {
        request.uri = uri + '/index.html';
    }
    return request;
}
