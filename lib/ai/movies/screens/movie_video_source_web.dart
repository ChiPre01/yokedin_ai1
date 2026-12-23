import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:flutter/foundation.dart';
import 'package:video_player/video_player.dart';

@JS('Blob')
extension type _Blob._(JSObject _) implements JSObject {
  external _Blob(JSArray<JSAny> parts, JSObject options);
}

@JS('globalThis')
external JSObject get _globalThis;

/// The blob URL created for the current session, so it can be revoked instead
/// of leaking the whole file for the life of the tab.
String? _currentUrl;

Future<VideoPlayerController?> platformCreateMovieVideoController({
  required String path,
  Uint8List? bytes,
}) async {
  if (bytes == null || bytes.isEmpty) return null;

  try {
    final blob = _Blob(
      <JSAny>[bytes.toJS].toJS,
      <String, Object?>{'type': 'video/mp4'}.jsify()! as JSObject,
    );

    final url = (_globalThis.getProperty<JSObject>('URL'.toJS)
            .callMethod<JSString>('createObjectURL'.toJS, blob))
        .toDart;

    _currentUrl = url;
    final controller = VideoPlayerController.networkUrl(Uri.parse(url));
    await controller.initialize();
    return controller;
  } catch (error) {
    debugPrint('Browser could not open the exported movie: $error');
    return null;
  }
}

void platformDisposeMovieVideoController(VideoPlayerController? controller) {
  controller?.dispose();

  final url = _currentUrl;
  if (url == null) return;
  _currentUrl = null;

  try {
    _globalThis
        .getProperty<JSObject>('URL'.toJS)
        .callMethod<JSAny?>('revokeObjectURL'.toJS, url.toJS);
  } catch (_) {
    // Nothing else to do: the tab is going away.
  }
}
