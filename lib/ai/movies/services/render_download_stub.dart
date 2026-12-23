import 'package:yoked_in/ai/movies/services/render_download_types.dart';

/// Web and unsupported platforms do not stream into a local filesystem.
Future<DownloadedRender> saveDownloadStream({
  required Stream<List<int>> stream,
  required String path,
  int? expectedBytes,
  void Function(int received, int? total)? onProgress,
  bool Function()? isCancelled,
}) async {
  throw const RenderDownloadException(
    'Streaming to a local file is not available in this browser. Use the '
    'browser download button instead.',
  );
}
