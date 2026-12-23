import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:yoked_in/studio/media/studio_media_source.dart';
import 'package:yoked_in/studio/model/studio_asset.dart';

/// Android and iOS media access.
///
/// Everything is decoded on the device from a local file: the channel returns
/// raw pixels or PCM, and the Dart side does not need to know which framework
/// (MediaCodec, AVFoundation) produced them.
class _StudioMediaIo implements StudioMediaPlatform {
  static const MethodChannel _channel = MethodChannel('yoked_in/studio_media');

  @override
  bool get isWeb => false;

  @override
  Future<StudioMediaInfo> probe(String path, StudioAssetKind kind) async {
    if (path.trim().isEmpty) return const StudioMediaInfo();
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>(
        'probe',
        {'path': path, 'kind': kind.id},
      );
      if (raw == null) return const StudioMediaInfo();
      return StudioMediaInfo(
        durationMs: (raw['durationMs'] as num?)?.round() ?? 0,
        width: (raw['width'] as num?)?.round() ?? 0,
        height: (raw['height'] as num?)?.round() ?? 0,
        hasAudio: raw['hasAudio'] == true,
      );
    } on MissingPluginException {
      return const StudioMediaInfo();
    } on PlatformException catch (error) {
      debugPrint('Studio media probe failed: ${error.message}');
      return const StudioMediaInfo();
    }
  }

  @override
  Future<Uint8List?> readBytes(String path) async {
    if (path.trim().isEmpty) return null;
    try {
      final file = File(path);
      if (!await file.exists()) return null;
      return await file.readAsBytes();
    } catch (error) {
      debugPrint('Studio media read failed: $error');
      return null;
    }
  }

  @override
  Future<StudioFrameData?> frame(
    String path,
    int timeMs, {
    required int width,
    required int height,
  }) async {
    if (path.trim().isEmpty || width <= 0 || height <= 0) return null;
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>('frame', {
        'path': path,
        'timeMs': timeMs,
        'width': width,
        'height': height,
      });
      if (raw == null) return null;

      final bytes = raw['bytes'];
      if (bytes is! Uint8List) return null;

      final frameWidth = (raw['width'] as num?)?.round() ?? 0;
      final frameHeight = (raw['height'] as num?)?.round() ?? 0;
      if (frameWidth <= 0 || frameHeight <= 0) return null;
      if (bytes.length != frameWidth * frameHeight * 4) return null;

      return StudioFrameData(
        rgba: bytes,
        width: frameWidth,
        height: frameHeight,
      );
    } on MissingPluginException {
      return null;
    } on PlatformException catch (error) {
      debugPrint('Studio frame decode failed: ${error.message}');
      return null;
    }
  }

  @override
  Future<Uint8List?> pcmWav(String path) async {
    if (path.trim().isEmpty) return null;
    String? tempPath;
    try {
      tempPath = await _channel.invokeMethod<String>('pcm', {'path': path});
      if (tempPath == null || tempPath.isEmpty) return null;
      final file = File(tempPath);
      if (!await file.exists()) return null;
      final bytes = await file.readAsBytes();
      return bytes;
    } on MissingPluginException {
      return null;
    } on PlatformException catch (error) {
      debugPrint('Studio audio extraction failed: ${error.message}');
      return null;
    } catch (error) {
      debugPrint('Studio audio extraction failed: $error');
      return null;
    } finally {
      if (tempPath != null && tempPath.isNotEmpty) {
        try {
          final file = File(tempPath);
          if (await file.exists()) await file.delete();
        } catch (_) {
          // A leftover scratch file is harmless.
        }
      }
    }
  }

  @override
  Future<String> importBytes(Uint8List bytes, String name) async {
    try {
      final directory = await _mediaDirectory();
      final path = '${directory.path}/${_uniqueName(name)}';
      await File(path).writeAsBytes(bytes, flush: true);
      return path;
    } catch (error) {
      debugPrint('Studio media import failed: $error');
      return '';
    }
  }

  @override
  Future<String> importPath(String sourcePath, String name) async {
    try {
      final source = File(sourcePath);
      if (!await source.exists()) return sourcePath;
      final directory = await _mediaDirectory();
      final extension = _extensionOf(name);
      final path =
          '${directory.path}/${_uniqueName(name)}${extension.isEmpty ? '' : '.$extension'}';
      await source.copy(path);
      return path;
    } catch (error) {
      debugPrint('Studio media copy failed: $error');
      return sourcePath;
    }
  }

  @override
  Future<bool> writeBytes(String path, Uint8List bytes) async {
    if (path.trim().isEmpty) return false;
    try {
      final file = File(path);
      await file.parent.create(recursive: true);
      await file.writeAsBytes(bytes, flush: true);
      return true;
    } catch (error) {
      debugPrint('Studio file write failed: $error');
      return false;
    }
  }

  @override
  Future<void> deleteFile(String path) async {
    if (path.trim().isEmpty) return;
    try {
      final file = File(path);
      if (await file.exists()) await file.delete();
    } catch (_) {
      // Already gone is fine.
    }
  }

  @override
  Future<String> workDirectory() async {
    try {
      final base = await getTemporaryDirectory();
      final directory = Directory('${base.path}/studio');
      if (!await directory.exists()) {
        await directory.create(recursive: true);
      }
      return directory.path;
    } catch (error) {
      debugPrint('Studio work directory failed: $error');
      return '';
    }
  }

  @override
  Future<int> fileSize(String path) async {
    try {
      final file = File(path);
      if (!await file.exists()) return 0;
      return await file.length();
    } catch (_) {
      return 0;
    }
  }

  @override
  Future<bool> exists(String path) async {
    if (path.trim().isEmpty) return false;
    try {
      return await File(path).exists();
    } catch (_) {
      return false;
    }
  }

  Future<Directory> _mediaDirectory() async {
    final base = await getApplicationDocumentsDirectory();
    final directory = Directory('${base.path}/studio_media');
    if (!await directory.exists()) {
      await directory.create(recursive: true);
    }
    return directory;
  }

  static String _uniqueName(String name) {
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final safe = name.replaceAll(RegExp(r'[^\w\-.]'), '_');
    return '${stamp}_${safe.isEmpty ? 'media' : safe}';
  }

  static String _extensionOf(String name) {
    final dot = name.lastIndexOf('.');
    if (dot < 0 || dot == name.length - 1) return '';
    return name.substring(dot + 1).toLowerCase();
  }
}

StudioMediaPlatform createPlatformStudioMedia() => _StudioMediaIo();
