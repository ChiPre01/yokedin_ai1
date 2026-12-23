import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:yoked_in/ai/movies/voice/wav_audio.dart';
import 'package:yoked_in/studio/media/studio_media_source.dart';
import 'package:yoked_in/studio/model/studio_asset.dart';

/// Decodes and reuses the pictures and video frames a project needs.
///
/// The cache is small and explicit: stills are kept at the width they were
/// requested, video frames live in a short LRU because the next frame will
/// replace them. Nothing here touches the network.
class StudioMediaCache {
  StudioMediaCache({
    StudioMediaPlatform? platform,
    this.maxVideoFrames = 6,
  }) : platform = platform ?? createStudioMediaPlatform();

  final StudioMediaPlatform platform;

  /// Enough for a transition that needs the outgoing frame plus the incoming
  /// clip, without letting a long timeline accumulate decoded frames.
  final int maxVideoFrames;

  final LinkedHashMap<String, ui.Image> _images = LinkedHashMap();
  final Map<String, Future<ui.Image?>> _pending = {};
  final Map<String, Future<WavAudio?>> _pcmPending = {};
  final Map<String, WavAudio?> _pcm = {};
  final Map<String, StudioMediaInfo> _probes = {};

  int get cachedImageCount => _images.length;

  /// Decodes a still picture, scaled down to [maxWidth] when it is larger.
  Future<ui.Image?> still(StudioAsset asset, {required int maxWidth}) {
    final key = '${asset.id}:${asset.path.hashCode}:$maxWidth';
    final cached = _images[key];
    if (cached != null) {
      _touch(key, cached);
      return Future.value(cached);
    }
    final pending = _pending[key];
    if (pending != null) return pending;

    final future = _decodeStill(asset, maxWidth, key);
    _pending[key] = future;
    return future.whenComplete(() => _pending.remove(key));
  }

  Future<ui.Image?> _decodeStill(
    StudioAsset asset,
    int maxWidth,
    String key,
  ) async {
    try {
      final bytes = await platform.readBytes(asset.path);
      if (bytes == null || bytes.isEmpty) return null;

      final width = asset.width;
      final target = width > 0 && width <= maxWidth ? null : maxWidth;
      final codec = await ui.instantiateImageCodec(
        bytes,
        targetWidth: target,
        allowUpscaling: false,
      );
      final frame = await codec.getNextFrame();
      codec.dispose();
      _remember(key, frame.image);
      return frame.image;
    } catch (error) {
      debugPrint('Studio picture could not be decoded: $error');
      return null;
    }
  }

  /// Decodes one video frame near [timeMs], fitted inside the requested box.
  Future<ui.Image?> videoFrame(
    StudioAsset asset,
    int timeMs, {
    required int width,
    required int height,
  }) async {
    if (asset.path.trim().isEmpty || width <= 0 || height <= 0) return null;

    // Frames are bucketed to roughly one output frame so seeking twice for the
    // same picture reuses the decode without visibly moving the frame.
    final bucket = timeMs ~/ 34;
    final key = '${asset.id}:v:$bucket:$width:$height';
    final cached = _images[key];
    if (cached != null) {
      _touch(key, cached);
      return cached;
    }
    final pending = _pending[key];
    if (pending != null) return pending;

    final future = _decodeVideoFrame(asset, timeMs, width, height, key);
    _pending[key] = future;
    return future.whenComplete(() => _pending.remove(key));
  }

  Future<ui.Image?> _decodeVideoFrame(
    StudioAsset asset,
    int timeMs,
    int width,
    int height,
    String key,
  ) async {
    try {
      final frame = await platform.frame(
        asset.path,
        timeMs,
        width: width,
        height: height,
      );
      if (frame == null || frame.rgba.isEmpty) return null;

      final completer = Completer<ui.Image?>();
      ui.decodeImageFromPixels(
        frame.rgba,
        frame.width,
        frame.height,
        ui.PixelFormat.rgba8888,
        completer.complete,
      );
      final image = await completer.future;
      if (image != null) _remember(key, image);
      return image;
    } catch (error) {
      debugPrint('Studio video frame could not be decoded: $error');
      return null;
    }
  }

  /// The audio track of a media file as 16-bit PCM, or null when it has none.
  Future<WavAudio?> pcm(StudioAsset asset) async {
    if (asset.path.trim().isEmpty) return null;
    if (_pcm.containsKey(asset.path)) return _pcm[asset.path];

    final pending = _pcmPending[asset.path];
    if (pending != null) return pending;

    final future = _loadPcm(asset);
    _pcmPending[asset.path] = future;
    return future.whenComplete(() => _pcmPending.remove(asset.path));
  }

  Future<WavAudio?> _loadPcm(StudioAsset asset) async {
    try {
      final bytes = await platform.pcmWav(asset.path);
      final audio = bytes == null ? null : WavAudio.tryParse(bytes);
      // A failed decode is not remembered: an export must be able to try the
      // same file again instead of replaying an earlier failure forever.
      if (audio != null) _pcm[asset.path] = audio;
      return audio;
    } catch (error) {
      debugPrint('Studio audio could not be decoded: $error');
      return null;
    }
  }

  Future<StudioMediaInfo> probe(StudioAsset asset) async {
    final cached = _probes[asset.path];
    if (cached != null) return cached;
    final info = await platform.probe(asset.path, asset.kind);
    _probes[asset.path] = info;
    return info;
  }

  Future<Uint8List?> bytes(String path) => platform.readBytes(path);

  void _remember(String key, ui.Image image) {
    _images.remove(key);
    _images[key] = image;
    while (_images.length > maxVideoFrames + 24) {
      final oldest = _images.keys.first;
      final removed = _images.remove(oldest);
      removed?.dispose();
    }
  }

  void _touch(String key, ui.Image image) {
    _images.remove(key);
    _images[key] = image;
  }

  void forgetAsset(String assetId) {
    final keys = _images.keys
        .where((key) => key.startsWith('$assetId:'))
        .toList();
    for (final key in keys) {
      _images.remove(key)?.dispose();
    }
    _pending.removeWhere((key, _) => key.startsWith('$assetId:'));
    _pcm.clear();
    _probes.clear();
  }

  void dispose() {
    for (final image in _images.values) {
      image.dispose();
    }
    _images.clear();
    _pending.clear();
    _pcm.clear();
    _pcmPending.clear();
    _probes.clear();
  }
}
