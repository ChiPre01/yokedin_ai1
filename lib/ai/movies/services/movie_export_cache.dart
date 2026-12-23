import 'dart:typed_data';

/// Keeps a finished MP4 in memory for the current session.
///
/// Only used on the web, where the file is produced in memory and a browser
/// download cannot be reopened as a local file by the page. On Android and iOS
/// the file on disk is the source of truth.
///
/// The cache holds one movie at a time on purpose: a 30 second 720p export is
/// tens of megabytes and keeping several would be worse than re-rendering.
class MovieExportCache {
  MovieExportCache._();

  static final Map<String, Uint8List> _bytes = {};

  static void put(String movieId, Uint8List bytes) {
    _bytes.clear();
    _bytes[movieId] = bytes;
  }

  static Uint8List? get(String movieId) => _bytes[movieId];

  static void remove(String movieId) {
    _bytes.remove(movieId);
  }

  static void clear() {
    _bytes.clear();
  }
}
