import 'dart:typed_data';

import 'package:yoked_in/ai/movies/delivery/movie_files_stub.dart'
    if (dart.library.io) 'package:yoked_in/ai/movies/delivery/movie_files_io.dart';

/// Small file helpers that must compile on the web too.
///
/// Movie Studio writes real files on Android and iOS and keeps the finished
/// MP4 in memory on the web. `dart:io` cannot be imported by code that is
/// compiled for the browser, so every file operation goes through this seam.
class MovieFiles {
  MovieFiles._();

  /// A writable directory for temporary frames and the finished file.
  ///
  /// Empty on the web, where nothing is written to disk.
  static Future<String> workDirectory() => platformWorkDirectory();

  /// Deletes a temporary file, ignoring a file that is already gone.
  static Future<void> delete(String path) => platformDeleteFile(path);

  /// Size of a file on disk, or 0 when it cannot be read.
  static Future<int> sizeOf(String path) => platformFileSize(path);

  static Future<bool> exists(String path) => platformFileExists(path);

  /// Writes [bytes] to [path]. Returns false where there is no filesystem.
  static Future<bool> write(String path, Uint8List bytes) =>
      platformWriteFile(path, bytes);
}

/// Reads a file's bytes. Used to hand a finished MP4 to the gallery on mobile.
Future<Uint8List?> readMovieFile(String path) => platformReadFile(path);
