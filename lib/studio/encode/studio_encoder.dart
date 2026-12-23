import 'dart:typed_data';

import 'package:yoked_in/studio/encode/studio_encoder_factory_stub.dart'
    if (dart.library.io) 'package:yoked_in/studio/encode/studio_encoder_factory_io.dart'
    if (dart.library.js_interop) 'package:yoked_in/studio/encode/studio_encoder_factory_web.dart'
    as platform;

/// Everything an encoder needs for one export.
class StudioEncodeRequest {
  const StudioEncodeRequest({
    required this.width,
    required this.height,
    required this.fps,
    required this.durationMs,
    required this.bitrateKbps,
    this.audioKbps = 160,
    this.audioWavPath = '',
    this.audioWavBytes,
    this.outputPath = '',
    this.title = '',
  });

  final int width;
  final int height;
  final int fps;
  final int durationMs;
  final int bitrateKbps;
  final int audioKbps;

  /// Mixed audio on Android and iOS: a real file the native encoder reads.
  final String audioWavPath;

  /// Mixed audio on the web, where nothing is written to disk.
  final Uint8List? audioWavBytes;

  final String outputPath;
  final String title;

  bool get hasAudioInput =>
      audioWavPath.trim().isNotEmpty ||
      (audioWavBytes != null && audioWavBytes!.isNotEmpty);
}

class StudioEncodeResult {
  const StudioEncodeResult({
    this.path = '',
    this.bytes,
    required this.width,
    required this.height,
    required this.durationMs,
    required this.sizeBytes,
    required this.hasAudio,
    this.container = 'mp4',
  });

  final String path;
  final Uint8List? bytes;
  final int width;
  final int height;
  final int durationMs;
  final int sizeBytes;
  final bool hasAudio;
  final String container;

  bool get isUsable => sizeBytes > 0 && (path.isNotEmpty || bytes != null);
}

abstract class StudioEncoder {
  String get name;

  bool get supportsAudioTrack;

  /// A non-fatal note for the export screen (for example, a browser that could
  /// not encode the audio track). Empty when everything worked.
  String get warning => '';

  Future<void> start(StudioEncodeRequest request);

  Future<void> addFrame({
    required Uint8List rgba,
    required int timestampMs,
    required bool keyFrame,
  });

  Future<StudioEncodeResult> finish();

  Future<void> cancel();

  void dispose();
}

/// The encoder for this platform, or null when there is none.
StudioEncoder? createStudioEncoder() => platform.createPlatformStudioEncoder();

class StudioEncodeException implements Exception {
  const StudioEncodeException(this.message);

  final String message;

  @override
  String toString() => message;
}
