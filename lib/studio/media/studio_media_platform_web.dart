import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:yoked_in/studio/media/studio_media_source.dart';
import 'package:yoked_in/studio/model/studio_asset.dart';

/// Browser media access.
///
/// The small amounts of DOM plumbing that need element events live in
/// `web/studio_media_bridge.js`; this file is the typed bridge to it. Media is
/// read from browser object URLs that the page created from the user's own
/// files. Nothing is uploaded.
@JS('studioMediaBridge')
external JSObject? get _bridge;

class _StudioMediaWeb implements StudioMediaPlatform {
  @override
  bool get isWeb => true;

  @override
  Future<StudioMediaInfo> probe(String path, StudioAssetKind kind) async {
    final bridge = _bridge;
    if (bridge == null || path.isEmpty) return const StudioMediaInfo();
    try {
      final result = await _awaitValue(
        bridge.callMethod<JSPromise<JSAny?>>(
          'probe'.toJS,
          path.toJS,
          kind.id.toJS,
        ),
      );
      final map = result.dartify();
      if (map is! Map) return const StudioMediaInfo();
      return StudioMediaInfo(
        durationMs: _int(map['durationMs']),
        width: _int(map['width']),
        height: _int(map['height']),
        hasAudio: map['hasAudio'] == true,
      );
    } catch (error) {
      debugPrint('Browser media probe failed: $error');
      return const StudioMediaInfo();
    }
  }

  @override
  Future<Uint8List?> readBytes(String path) async {
    final bridge = _bridge;
    if (bridge == null || path.isEmpty) return null;
    try {
      final result = await _awaitValue(
        bridge.callMethod<JSPromise<JSAny?>>('readBytes'.toJS, path.toJS),
      );
      return _bufferBytes(result);
    } catch (error) {
      debugPrint('Browser media read failed: $error');
      return null;
    }
  }

  @override
  Future<StudioFrameData?> frame(
    String path,
    int timeMs, {
    required int width,
    required int height,
  }) async {
    final bridge = _bridge;
    if (bridge == null || path.isEmpty) return null;
    try {
      final result = await _awaitValue(
        bridge.callMethod<JSPromise<JSAny?>>(
          'frame'.toJS,
          path.toJS,
          timeMs.toJS,
          width.toJS,
          height.toJS,
        ),
      );
      final object = result as JSObject;
      final bytes = _bufferBytes(
        object.getProperty<JSAny?>('data'.toJS),
      );
      final frameWidth = object.getProperty<JSNumber>('width'.toJS).toDartInt;
      final frameHeight = object.getProperty<JSNumber>('height'.toJS).toDartInt;
      if (bytes == null || frameWidth <= 0 || frameHeight <= 0) return null;
      if (bytes.length != frameWidth * frameHeight * 4) return null;
      return StudioFrameData(
        rgba: bytes,
        width: frameWidth,
        height: frameHeight,
      );
    } catch (error) {
      debugPrint('Browser frame decode failed: $error');
      return null;
    }
  }

  @override
  Future<Uint8List?> pcmWav(String path) async {
    final bridge = _bridge;
    if (bridge == null || path.isEmpty) return null;
    try {
      final result = await _awaitValue(
        bridge.callMethod<JSPromise<JSAny?>>('pcm'.toJS, path.toJS),
      );
      return _bufferBytes(result);
    } catch (error) {
      debugPrint('Browser audio decode failed: $error');
      return null;
    }
  }

  /// Stores the picked file in this browser's IndexedDB and returns a path that
  /// still works after a reload. The bytes never leave the device.
  @override
  Future<String> importBytes(Uint8List bytes, String name) async {
    final bridge = _bridge;
    if (bridge == null) return '';
    try {
      final mime = _mimeFor(name);
      final result = await _awaitValue(
        bridge.callMethod<JSPromise<JSAny?>>(
          'persist'.toJS,
          bytes.toJS,
          mime.toJS,
        ),
      );
      return (result.dartify() ?? '').toString();
    } catch (error) {
      debugPrint('Browser media could not be stored: $error');
      return '';
    }
  }

  @override
  Future<String> importPath(String sourcePath, String name) async {
    final bytes = await readBytes(sourcePath);
    if (bytes == null) return sourcePath;
    final url = await importBytes(bytes, name);
    return url.isEmpty ? sourcePath : url;
  }

  @override
  Future<bool> writeBytes(String path, Uint8List bytes) async => false;

  @override
  Future<void> deleteFile(String path) async {
    final bridge = _bridge;
    if (bridge == null || path.isEmpty) return;
    try {
      await _awaitValue(
        bridge.callMethod<JSPromise<JSAny?>>('mediaDelete'.toJS, path.toJS),
      );
    } catch (error) {
      debugPrint('Browser media could not be removed: $error');
    }
  }

  @override
  Future<String> workDirectory() async => '';

  @override
  Future<int> fileSize(String path) async {
    final bytes = await readBytes(path);
    return bytes?.length ?? 0;
  }

  @override
  Future<bool> exists(String path) async {
    if (path.isEmpty) return false;
    final bridge = _bridge;
    if (bridge == null) return false;
    try {
      final result = await _awaitValue(
        bridge.callMethod<JSPromise<JSAny?>>('mediaExists'.toJS, path.toJS),
      );
      return result?.dartify() == true;
    } catch (error) {
      debugPrint('Browser media check failed: $error');
      return false;
    }
  }

  static Future<JSAny?> _awaitValue(JSPromise<JSAny?> promise) =>
      promise.toDart;

  /// Reads a typed array or ArrayBuffer returned by the bridge.
  static Uint8List? _bufferBytes(JSAny? value) {
    if (value == null) return null;
    try {
      final object = value as JSObject;

      // A typed array: use its underlying buffer and byte length.
      final byteLength = object.getProperty<JSNumber?>('byteLength'.toJS);
      final buffer = object.getProperty<JSArrayBuffer?>('buffer'.toJS);
      if (byteLength != null && buffer != null) {
        final length = byteLength.toDartInt;
        final data = buffer.toDart;
        if (length <= 0 || data.lengthInBytes < length) return null;
        return data.asUint8List(0, length);
      }

      // A bare ArrayBuffer.
      final direct = object as JSArrayBuffer;
      final data = direct.toDart;
      return data.asUint8List();
    } catch (error) {
      debugPrint('Browser byte conversion failed: $error');
      return null;
    }
  }

  static int _int(Object? value) {
    if (value is int) return value;
    if (value is num) return value.round();
    return int.tryParse(value?.toString() ?? '') ?? 0;
  }

  static String _mimeFor(String name) {
    final extension = name.contains('.')
        ? name.split('.').last.toLowerCase()
        : '';
    switch (extension) {
      case 'mp4':
      case 'm4v':
        return 'video/mp4';
      case 'mov':
        return 'video/quicktime';
      case 'webm':
        return 'video/webm';
      case 'mkv':
        return 'video/x-matroska';
      case 'wav':
        return 'audio/wav';
      case 'mp3':
        return 'audio/mpeg';
      case 'm4a':
        return 'audio/mp4';
      case 'aac':
        return 'audio/aac';
      case 'ogg':
      case 'opus':
        return 'audio/ogg';
      case 'flac':
        return 'audio/flac';
      case 'png':
        return 'image/png';
      case 'webp':
        return 'image/webp';
      case 'gif':
        return 'image/gif';
      default:
        return 'image/jpeg';
    }
  }
}

StudioMediaPlatform createPlatformStudioMedia() => _StudioMediaWeb();
