import 'dart:typed_data';

import 'package:yoked_in/studio/media/studio_media_platform_stub.dart'
    if (dart.library.io) 'package:yoked_in/studio/media/studio_media_platform_io.dart'
    if (dart.library.js_interop) 'package:yoked_in/studio/media/studio_media_platform_web.dart'
    as platform;
import 'package:yoked_in/studio/model/studio_asset.dart';

/// One decoded video frame, already the size the renderer asked for.
class StudioFrameData {
  const StudioFrameData({
    required this.rgba,
    required this.width,
    required this.height,
  });

  final Uint8List rgba;
  final int width;
  final int height;
}

/// Media access that is implemented by the device, never by a server.
///
/// Android uses `MediaMetadataRetriever` and `MediaCodec`; iOS uses
/// `AVAssetImageGenerator` and `AVAssetReader`; the web uses a
/// `<video>`/`<canvas>` pair and the Web Audio API. All three read files the
/// user already has.
abstract class StudioMediaPlatform {
  bool get isWeb;

  /// Reads duration, size and whether there is an audio track.
  Future<StudioMediaInfo> probe(String path, StudioAssetKind kind);

  /// Raw bytes of a local file or browser object URL.
  Future<Uint8List?> readBytes(String path);

  /// Decodes one video frame at [timeMs], scaled into [width]×[height] without
  /// distorting the aspect (letterboxed with transparent pixels).
  Future<StudioFrameData?> frame(
    String path,
    int timeMs, {
    required int width,
    required int height,
  });

  /// Extracts the audio track as 16-bit PCM WAV bytes.
  Future<Uint8List?> pcmWav(String path);

  /// Copies picked media into app-owned local storage and returns its path.
  ///
  /// On the web the media cannot be copied to a filesystem, so an object URL is
  /// returned for this session and the project asks for a relink later.
  Future<String> importBytes(Uint8List bytes, String name);

  Future<String> importPath(String sourcePath, String name);

  Future<bool> writeBytes(String path, Uint8List bytes);

  Future<void> deleteFile(String path);

  /// A scratch directory for mixes and renders (empty on the web).
  Future<String> workDirectory();

  Future<int> fileSize(String path);

  Future<bool> exists(String path);
}

StudioMediaPlatform createStudioMediaPlatform() =>
    platform.createPlatformStudioMedia();
