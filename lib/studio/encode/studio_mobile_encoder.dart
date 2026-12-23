import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:yoked_in/studio/encode/studio_encoder.dart';

/// Android/iOS encoder.
///
/// Reuses the device encoder channel that Movie Studio already ships
/// (`yoked_in/movie_encoder`), which takes an arbitrary width, height, frame
/// rate and bitrate. That means Studio's 4K or vertical exports need no new
/// native plugin, and the file is written by MediaCodec/AVAssetWriter exactly
/// as the OS prefers.
class StudioMobileEncoder implements StudioEncoder {
  StudioMobileEncoder({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel('yoked_in/movie_encoder');

  static const String channelName = 'yoked_in/movie_encoder';

  final MethodChannel _channel;

  int _width = 0;
  int _height = 0;
  bool _started = false;
  bool _finished = false;
  String _warning = '';

  @override
  String get name => defaultTargetPlatform == TargetPlatform.iOS
      ? 'Apple VideoToolbox (H.264 + AAC)'
      : 'Android MediaCodec (H.264 + AAC)';

  @override
  bool get supportsAudioTrack => true;

  @override
  String get warning => _warning;

  @override
  Future<void> start(StudioEncodeRequest request) async {
    _width = request.width;
    _height = request.height;
    _warning = '';
    _finished = false;

    try {
      await _channel.invokeMethod<void>('start', {
        'width': request.width,
        'height': request.height,
        'fps': request.fps,
        'bitrateKbps': request.bitrateKbps,
        'durationMs': request.durationMs,
        'audioPath': request.audioWavPath,
        'outputPath': request.outputPath,
        'title': request.title,
      });
    } on MissingPluginException {
      throw const StudioEncodeException(
        'This build does not include the device video encoder.',
      );
    } on PlatformException catch (error) {
      throw StudioEncodeException(
        error.message?.trim().isNotEmpty == true
            ? error.message!.trim()
            : 'The device video encoder could not start.',
      );
    }

    _started = true;
  }

  @override
  Future<void> addFrame({
    required Uint8List rgba,
    required int timestampMs,
    required bool keyFrame,
  }) async {
    if (!_started) {
      throw const StudioEncodeException('The encoder has not been started.');
    }

    final expected = _width * _height * 4;
    if (rgba.length != expected) {
      throw StudioEncodeException(
        'Frame pixel data was ${rgba.length} bytes, expected $expected.',
      );
    }

    try {
      await _channel.invokeMethod<void>('addFrame', {
        'bytes': rgba,
        'timestampMs': timestampMs,
        'keyFrame': keyFrame,
      });
    } on PlatformException catch (error) {
      throw StudioEncodeException(
        error.message?.trim().isNotEmpty == true
            ? error.message!.trim()
            : 'The device video encoder rejected a frame.',
      );
    }
  }

  @override
  Future<StudioEncodeResult> finish() async {
    if (!_started) {
      throw const StudioEncodeException(
        'Nothing was rendered, so there is nothing to encode.',
      );
    }

    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>('finish');
      if (raw == null) {
        throw const StudioEncodeException(
          'The device video encoder returned no file.',
        );
      }

      final path = (raw['path'] ?? '').toString();
      final size = _int(raw['sizeBytes']);
      if (path.isEmpty || size <= 0) {
        throw const StudioEncodeException(
          'The movie file was not created on this device.',
        );
      }

      _finished = true;
      return StudioEncodeResult(
        path: path,
        width: _int(raw['width'], fallback: _width),
        height: _int(raw['height'], fallback: _height),
        durationMs: _int(raw['durationMs']),
        sizeBytes: size,
        hasAudio: raw['hasAudio'] == true,
        container: (raw['container'] ?? 'mp4').toString(),
      );
    } on PlatformException catch (error) {
      throw StudioEncodeException(
        error.message?.trim().isNotEmpty == true
            ? error.message!.trim()
            : 'The device video encoder could not finish the file.',
      );
    } finally {
      _started = false;
    }
  }

  @override
  Future<void> cancel() async {
    if (!_started) return;
    _started = false;
    try {
      await _channel.invokeMethod<void>('cancel');
    } catch (error) {
      debugPrint('Studio encoder cancel failed: $error');
    }
  }

  @override
  void dispose() {
    if (_started && !_finished) {
      // The export service calls cancel(); this is the last-resort path.
      _started = false;
      _channel.invokeMethod<void>('cancel').catchError((Object _) {});
    }
  }

  static int _int(Object? value, {int fallback = 0}) {
    if (value is int) return value;
    if (value is num) return value.round();
    return int.tryParse(value?.toString() ?? '') ?? fallback;
  }
}
