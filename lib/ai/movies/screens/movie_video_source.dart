import 'dart:typed_data';

import 'package:video_player/video_player.dart';
import 'package:yoked_in/ai/movies/screens/movie_video_source_stub.dart'
    if (dart.library.io) 'package:yoked_in/ai/movies/screens/movie_video_source_io.dart'
    if (dart.library.js_interop) 'package:yoked_in/ai/movies/screens/movie_video_source_web.dart';

/// Opens the finished movie in the platform's video player.
///
/// Android and iOS play the file on disk. The web has no file to point at: the
/// export exists as bytes in memory, so they are wrapped in a blob URL for the
/// session. Returns null when there is nothing playable.
Future<VideoPlayerController?> createMovieVideoController({
  required String path,
  Uint8List? bytes,
}) {
  return platformCreateMovieVideoController(path: path, bytes: bytes);
}

/// Releases anything the platform allocated (the web blob URL, mainly).
void disposeMovieVideoController(VideoPlayerController? controller) {
  platformDisposeMovieVideoController(controller);
}
