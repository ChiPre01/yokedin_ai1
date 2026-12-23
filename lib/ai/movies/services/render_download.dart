import 'package:yoked_in/ai/movies/services/render_download_stub.dart'
    if (dart.library.io) 'package:yoked_in/ai/movies/services/render_download_io.dart'
    as impl;
import 'package:yoked_in/ai/movies/services/render_download_types.dart';

export 'package:yoked_in/ai/movies/services/render_download_types.dart';

/// Streams an MP4 response into [path] without loading it into memory.
///
/// On Android and iOS this writes small chunks to disk, verifies the MP4
/// `ftyp` header and size, and deletes the partial file on failure or cancel.
/// It is never called on the web, where the browser downloads from a signed URL.
Future<DownloadedRender> saveDownloadStream({
  required Stream<List<int>> stream,
  required String path,
  int? expectedBytes,
  void Function(int received, int? total)? onProgress,
  bool Function()? isCancelled,
}) {
  return impl.saveDownloadStream(
    stream: stream,
    path: path,
    expectedBytes: expectedBytes,
    onProgress: onProgress,
    isCancelled: isCancelled,
  );
}
