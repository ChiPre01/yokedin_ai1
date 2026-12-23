import 'dart:js_interop';

/// Calls the small JS helper in web/render_download_bridge.js. It clicks a
/// hidden anchor pointing at the short-lived signed download URL so the browser
/// streams the MP4 directly to the user's download folder instead of holding
/// the whole file in Flutter memory.
@JS('yokedInRenderDownload.start')
external JSBoolean? _startSignedDownload(JSString url, JSString filename);

Future<bool> openSignedDownloadInBrowser(String url, String filename) async {
  try {
    return _startSignedDownload(url.toJS, filename.toJS)?.toDart ?? false;
  } catch (_) {
    return false;
  }
}
