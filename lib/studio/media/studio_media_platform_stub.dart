import 'dart:typed_data';

import 'package:yoked_in/studio/media/studio_media_source.dart';
import 'package:yoked_in/studio/model/studio_asset.dart';

/// Desktop and other platforms without a Studio media provider.
///
/// Studio targets Android, iOS and the web, so this only exists to keep the
/// project compiling everywhere; it reports honestly that nothing is readable
/// instead of pretending to decode.
class _StudioMediaStub implements StudioMediaPlatform {
  @override
  bool get isWeb => false;

  @override
  Future<StudioMediaInfo> probe(String path, StudioAssetKind kind) async =>
      const StudioMediaInfo();

  @override
  Future<Uint8List?> readBytes(String path) async => null;

  @override
  Future<StudioFrameData?> frame(
    String path,
    int timeMs, {
    required int width,
    required int height,
  }) async =>
      null;

  @override
  Future<Uint8List?> pcmWav(String path) async => null;

  @override
  Future<String> importBytes(Uint8List bytes, String name) async => '';

  @override
  Future<String> importPath(String sourcePath, String name) async => '';

  @override
  Future<bool> writeBytes(String path, Uint8List bytes) async => false;

  @override
  Future<void> deleteFile(String path) async {}

  @override
  Future<String> workDirectory() async => '';

  @override
  Future<int> fileSize(String path) async => 0;

  @override
  Future<bool> exists(String path) async => false;
}

StudioMediaPlatform createPlatformStudioMedia() => _StudioMediaStub();
