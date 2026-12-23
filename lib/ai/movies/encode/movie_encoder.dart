import 'dart:typed_data';

import 'package:yoked_in/ai/movies/encode/movie_encoder_factory_stub.dart'
    if (dart.library.io) 'package:yoked_in/ai/movies/encode/movie_encoder_factory_io.dart'
    if (dart.library.js_interop) 'package:yoked_in/ai/movies/encode/movie_encoder_factory_web.dart';
import 'package:yoked_in/ai/movies/models/movie_model.dart';

/// Everything an encoder needs before it can accept frames.
class MovieEncodeRequest {
  const MovieEncodeRequest({
    required this.profile,
    required this.durationMs,
    required this.outputPath,
    this.audioWavPath = '',
    this.fps = MovieRenderProfile.fps,
    this.bitrateKbps = 0,
    this.message = '',
  });

  final MovieRenderProfile profile;
  final int durationMs;

  /// Where the encoder should write the MP4. Empty means the platform picks a
  /// temporary location.
  final String outputPath;

  /// A mixed 16-bit PCM WAV holding every spoken line, or empty for a silent
  /// export.
  ///
  /// Mixing happens in Dart ([MovieVoiceBuilder]) so both native encoders get
  /// one already-mixed track: that is what keeps speech and subtitles on the
  /// same clock, and it is why neither encoder has to understand several audio
  /// files or their start times.
  final String audioWavPath;

  final int fps;

  /// 0 means "use the profile's own bitrate".
  final int bitrateKbps;

  final String message;
}

/// What an encoder produced.
class MovieEncodeResult {
  const MovieEncodeResult({
    this.path = '',
    this.bytes,
    required this.width,
    required this.height,
    required this.durationMs,
    required this.sizeBytes,
    required this.hasAudio,
    this.container = 'mp4',
  });

  /// Local file path. Empty on web, where [bytes] is used instead.
  final String path;

  /// The finished file, on platforms that build it in memory (web).
  final Uint8List? bytes;

  final int width;
  final int height;
  final int durationMs;
  final int sizeBytes;

  /// True only when the file really contains an audio track.
  final bool hasAudio;

  final String container;

  bool get isUsable => sizeBytes > 0 && (path.isNotEmpty || bytes != null);
}

/// A renderer-independent video encoder.
///
/// The timeline, frame renderer and movement maths are the same on every
/// platform; only the last step differs, so only the last step is replaced.
abstract class MovieEncoder {
  /// Whether this platform can encode at all.
  static bool get isSupported => createMovieEncoder() != null;

  /// Name shown to the user on the export screen.
  String get name;

  /// Whether an audio track can be written. False means the export is silent
  /// and the UI must say so.
  bool get supportsAudioTrack;

  Future<void> start(MovieEncodeRequest request);

  /// Hands one rendered frame to the encoder.
  ///
  /// [rgba] is 8-bit RGBA, row-major, exactly `width × height × 4` bytes; each
  /// platform converts it in its own native code, which is why the pipeline
  /// never builds PNGs during export.
  Future<void> addFrame({
    required Uint8List rgba,
    required int timestampMs,
    required bool keyFrame,
  });

  /// Finishes the file and reports what it actually contains.
  Future<MovieEncodeResult> finish();

  /// Stops early and releases native resources. Safe to call twice.
  Future<void> cancel();

  void dispose();
}

/// The encoder for this platform, or null when the platform cannot encode.
MovieEncoder? encoderForCurrentPlatform() => createMovieEncoder();

/// Creates an encoder on this platform.
///
/// Implemented per platform:
///  * web  — WebCodecs H.264 plus the Dart MP4 muxer;
///  * Android — MediaCodec H.264 + AAC, muxed with MediaMuxer;
///  * iOS — AVAssetWriter (H.264 video, AAC audio from the mixed WAV);
///  * anything else — null.
MovieEncoder? createMovieEncoder() => createPlatformMovieEncoder();

/// Thrown when an encoder step fails for a reason the user can act on.
class MovieEncodeException implements Exception {
  const MovieEncodeException(this.message);

  final String message;

  @override
  String toString() => message;
}
