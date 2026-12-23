import 'dart:typed_data';

/// Web implementation: there is no filesystem, so every operation is a no-op
/// that reports "nothing here". The finished movie lives in memory instead.
Future<String> platformWorkDirectory() async => '';

Future<void> platformDeleteFile(String path) async {}

Future<int> platformFileSize(String path) async => 0;

Future<bool> platformFileExists(String path) async => false;

Future<Uint8List?> platformReadFile(String path) async => null;

Future<bool> platformWriteFile(String path, Uint8List bytes) async => false;
