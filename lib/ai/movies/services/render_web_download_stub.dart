/// Non-web platforms never call this; the browser download flow is web-only.
Future<bool> openSignedDownloadInBrowser(String url, String filename) async =>
    false;
