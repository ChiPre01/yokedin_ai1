import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:video_player/video_player.dart';

Future<VideoPlayerController?> platformCreateMovieVideoController({
  required String path,
  Uint8List? bytes,
}) async {
  if (path.trim().isEmpty) return null;

  try {
    final file = File(path);
    if (!await file.exists()) return null;
    return VideoPlayerController.file(file);
  } catch (error) {
    debugPrint('Movie file could not be opened: $error');
    return null;
  }
}

void platformDisposeMovieVideoController(VideoPlayerController? controller) {
  controller?.dispose();
}
