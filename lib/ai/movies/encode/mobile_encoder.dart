import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:yoked_in/ai/movies/encode/movie_encoder.dart';

/// Encodes an MP4 through the platform's own hardware encoder.
///
/// Android uses `MediaCodec` (H.264) with AAC audio and `MediaMuxer`; iOS uses
/// `AVAssetWriter` and then muxes the mixed WAV into the file. The channel is
/// one method call per frame with the raw pixels, which is a straight byte copy
/// on both sides and avoids writing thousands of PNGs to disk.
///
/// Chosen over bundling a large FFmpeg build: no extra binary, no bundled
/// codecs and no GPL component, and the encoder that ships with the OS is the
/// one that is best accelerated on the device.
class MobileMovieEncoder implements MovieEncoder {
  MobileMovieEncoder({
    MethodChannel? channel,
    TargetPlatform? platform,
  })  : _channel = channel ?? const MethodChannel('yoked_in/movie_encoder'),
        _platform = platform ?? defaultTargetPlatform;

  static const String channelName = 'yoked_in/movie_encoder';

  final MethodChannel _channel;
  final TargetPlatform _platform;

  bool _started = false;
  bool _cancelled = false;
  int _expectedWidth = 0;
  int _expectedHeight = 0;

  bool get isAvailable =>
      _platform == TargetPlatform.android || _platform == TargetPlatform.iOS;

  @override
  String get name => _platform == TargetPlatform.iOS
      ? 'Apple VideoToolbox (H.264)'
      : 'Android MediaCodec (H.264)';

  @override
  bool get supportsAudioTrack => true;

  @override
  Future<void> start(MovieEncodeRequest request) async {
    if (!isAvailable) {
      throw const MovieEncodeException(
        'Video export is only available on Android, iOS and the web.',
      );
    }

    _expectedWidth = request.profile.width;
    _expectedHeight = request.profile.height;

    try {
      await _channel.invokeMethod<void>('start', {
        'width': request.profile.width,
        'height': request.profile.height,
        'fps': request.fps,
        'bitrateKbps': request.bitrateKbps > 0
            ? request.bitrateKbps
            : request.profile.videoKbps,
        'durationMs': request.durationMs,
        'audioPath': request.audioWavPath,
        'outputPath': request.outputPath,
        'title': request.message,
      });
    } on PlatformException catch (error) {
      throw MovieEncodeException(
        error.message?.trim().isNotEmpty == true
            ? error.message!.trim()
            : 'The device video encoder could not start.',
      );
    } on MissingPluginException {
      throw const MovieEncodeException(
        'This build does not include the device video encoder.',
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
      throw const MovieEncodeException('The encoder has not been started.');
    }
    if (_cancelled) return;

    final expected = _expectedWidth * _expectedHeight * 4;
    if (rgba.length != expected) {
      throw MovieEncodeException(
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
      throw MovieEncodeException(
        error.message?.trim().isNotEmpty == true
            ? error.message!.trim()
            : 'The device video encoder rejected a frame.',
      );
    }
  }

  @override
  Future<MovieEncodeResult> finish() async {
    if (!_started) {
      throw const MovieEncodeException('Nothing was rendered, so there is '
          'nothing to encode.');
    }

    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>('finish');
      if (raw == null) {
        throw const MovieEncodeException(
          'The device video encoder returned no file.',
        );
      }

      final path = (raw['path'] ?? '').toString();
      final sizeBytes = _int(raw['sizeBytes']);
      final hasAudio = raw['hasAudio'] == true;

      if (path.isEmpty || sizeBytes <= 0) {
        throw const MovieEncodeException(
          'The movie file was not created on this device.',
        );
      }

      return MovieEncodeResult(
        path: path,
        width: _int(raw['width'], fallback: _expectedWidth),
        height: _int(raw['height'], fallback: _expectedHeight),
        durationMs: _int(raw['durationMs']),
        sizeBytes: sizeBytes,
        hasAudio: hasAudio,
        container: (raw['container'] ?? 'mp4').toString(),
      );
    } on PlatformException catch (error) {
      throw MovieEncodeException(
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
    _cancelled = true;
    if (!_started) return;
    _started = false;
    try {
      await _channel.invokeMethod<void>('cancel');
    } catch (error) {
      debugPrint('Movie encoder cancel failed: $error');
    }
  }

  @override
  void dispose() {
    // Native state is released by cancel()/finish(); nothing is held here.
  }

  static int _int(Object? value, {int fallback = 0}) {
    if (value is int) return value;
    if (value is num) return value.round();
    return int.tryParse(value?.toString() ?? '') ?? fallback;
  }
}
