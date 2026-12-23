/// Shared result and exception types for streaming render downloads.
class DownloadedRender {
  const DownloadedRender({required this.path, required this.bytes});

  final String path;
  final int bytes;
}

class RenderDownloadException implements Exception {
  const RenderDownloadException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Thrown when the user cancels while the MP4 is streaming to a local file.
class RenderDownloadCancelled implements Exception {
  const RenderDownloadCancelled();
}
