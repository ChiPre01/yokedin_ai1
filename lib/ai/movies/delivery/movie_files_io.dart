import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// Work directory for renders.
///
/// Temporary (not documents) on purpose: an interrupted render should be
/// cleaned up by the OS rather than counted against the user's storage forever.
/// The finished movie is moved out of here by the delivery step.
Future<String> platformWorkDirectory() async {
  final base = await getTemporaryDirectory();
  final directory = Directory('${base.path}/movie_studio');
  if (!await directory.exists()) {
    await directory.create(recursive: true);
  }
  return directory.path;
}

Future<void> platformDeleteFile(String path) async {
  if (path.trim().isEmpty) return;
  try {
    final file = File(path);
    if (await file.exists()) await file.delete();
  } catch (error) {
    debugPrint('Movie file could not be deleted: $error');
  }
}

Future<int> platformFileSize(String path) async {
  try {
    final file = File(path);
    if (!await file.exists()) return 0;
    return await file.length();
  } catch (_) {
    return 0;
  }
}

Future<bool> platformFileExists(String path) async {
  if (path.trim().isEmpty) return false;
  try {
    return await File(path).exists();
  } catch (_) {
    return false;
  }
}

Future<bool> platformWriteFile(String path, Uint8List bytes) async {
  try {
    final file = File(path);
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes, flush: true);
    return true;
  } catch (error) {
    debugPrint('Movie file could not be written: $error');
    return false;
  }
}

Future<Uint8List?> platformReadFile(String path) async {
  try {
    final file = File(path);
    if (!await file.exists()) return null;
    return await file.readAsBytes();
  } catch (error) {
    debugPrint('Movie file could not be read: $error');
    return null;
  }
}
