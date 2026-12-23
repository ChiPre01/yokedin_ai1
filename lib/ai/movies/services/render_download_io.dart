import 'dart:async';
import 'dart:io';

import 'package:yoked_in/ai/movies/services/render_download_types.dart';

/// Streams a finished MP4 to a temporary file chunk by chunk.
///
/// Memory use stays bounded by the stream chunk size, so files well above the
/// old 64 MB in-memory limit download normally. The file is deleted if the
/// download fails, stalls, returns something that is not an MP4, or is
/// cancelled, so a failed download can be retried from the cloud copy.
Future<DownloadedRender> saveDownloadStream({
  required Stream<List<int>> stream,
  required String path,
  int? expectedBytes,
  void Function(int received, int? total)? onProgress,
  bool Function()? isCancelled,
}) async {
  final file = File(path);
  await file.parent.create(recursive: true);
  final sink = file.openWrite();
  var received = 0;
  final head = <int>[];
  var closed = false;

  Future<void> closeSink() async {
    if (closed) return;
    closed = true;
    try {
      await sink.flush();
      await sink.close();
    } catch (_) {
      // The error path already has a more useful exception.
    }
  }

  try {
    final bounded = stream.timeout(
      const Duration(seconds: 60),
      onTimeout: (sample) => throw const RenderDownloadException(
        'The download stalled. Check your connection and try again.',
      ),
    );
    await for (final chunk in bounded) {
      if (isCancelled?.call() ?? false) {
        throw const RenderDownloadCancelled();
      }
      if (chunk.isEmpty) continue;
      if (head.length < 12) {
        head.addAll(chunk.take(12 - head.length));
      }
      sink.add(chunk);
      received += chunk.length;
      onProgress?.call(received, expectedBytes);
    }
    await closeSink();

    final looksLikeMp4 = head.length >= 12 &&
        head[4] == 0x66 && // f
        head[5] == 0x74 && // t
        head[6] == 0x79 && // y
        head[7] == 0x70; // p
    if (received < 1024 || !looksLikeMp4) {
      throw const RenderDownloadException(
        'The downloaded file is not a playable MP4. The cloud video is still '
        'available; try again.',
      );
    }
    return DownloadedRender(path: path, bytes: received);
  } catch (error) {
    await closeSink();
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {
      // A leftover temp file will be cleaned by the OS.
    }
    if (error is RenderDownloadException || error is RenderDownloadCancelled) {
      rethrow;
    }
    if (error is TimeoutException) {
      throw const RenderDownloadException(
        'The download timed out. Check your connection and try again.',
      );
    }
    throw RenderDownloadException(
      'The video download failed: ${error.toString()}. The cloud video is '
      'still available; try again.',
    );
  }
}
