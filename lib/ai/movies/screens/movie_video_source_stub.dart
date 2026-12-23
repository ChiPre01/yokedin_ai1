import 'dart:typed_data';

import 'package:video_player/video_player.dart';

Future<VideoPlayerController?> platformCreateMovieVideoController({
  required String path,
  Uint8List? bytes,
}) async {
  return null;
}

void platformDisposeMovieVideoController(VideoPlayerController? controller) {}
