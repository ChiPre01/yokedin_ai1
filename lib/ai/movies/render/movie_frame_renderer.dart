import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:yoked_in/ai/characters/expression/character_motion_profile.dart';
import 'package:yoked_in/ai/movies/models/movie_model.dart';
import 'package:yoked_in/ai/movies/models/movie_scene.dart';
import 'package:yoked_in/ai/movies/models/movie_timeline.dart';
import 'package:yoked_in/ai/movies/render/movie_scene_painter.dart';

/// Renders movie frames off-screen, one at a time, at an exact timeline
/// position.
///
/// The Canvas/`PictureRecorder` path is deliberate: `RepaintBoundary.toImage()`
/// needs a mounted widget, a live frame and the screen's own size, which makes
/// export depend on what happens to be on screen. Here the output size is a
/// parameter, so a 640×360 export of a 1280×720 phone is exact.
///
/// Memory stays flat because nothing is retained between frames: each call
/// builds a picture, rasterises one image, and hands it back. Callers convert
/// and release it before asking for the next one.
class MovieFrameRenderer {
  MovieFrameRenderer({
    required MovieTimeline timeline,
    required this.width,
    required this.height,
    required Map<String, ui.Image> characters,
    required Map<int, ui.Image> backgrounds,
    Map<String, CharacterMotionProfile> profiles = const {},
    int poseSamplesPerSecond = 12,
    this.subtitleScale = 1.0,
  })  : _timeline = timeline,
        _painter = MovieScenePainter(
          timeline: timeline,
          characters: characters,
          backgrounds: backgrounds,
          profiles: profiles,
          poseSamplesPerSecond: poseSamplesPerSecond,
          subtitleScale: subtitleScale,
        );

  final MovieTimeline _timeline;
  final MovieScenePainter _painter;
  final int width;
  final int height;
  final double subtitleScale;

  /// Frames already produced for a dissolve, keyed by the scene being entered.
  ///
  /// A dissolve needs the outgoing scene's last picture. It is rendered once
  /// and reused for the ~13 frames of the blend instead of twice per frame.
  final Map<int, ui.Image> _dissolveCache = {};

  int get frameCount => _timeline.frameCount(MovieRenderProfile.fps);

  int frameTimeMs(int index) =>
      _timeline.frameTimeMs(index, MovieRenderProfile.fps);

  MovieTimeline get timeline => _timeline;

  /// Renders [timeMs] and returns the decoded image.
  ///
  /// The caller owns the result and must `dispose()` it.
  Future<ui.Image> renderFrame(int timeMs) async {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    final size = Size(width.toDouble(), height.toDouble());

    final timing = _timeline.sceneAt(timeMs);
    final localMs = timing == null ? 0 : timeMs - timing.startMs;

    final needsDissolve = timing != null &&
        timing.scene.transition == MovieTransition.dissolve &&
        localMs < MovieScenePainter.blendMs &&
        timing.startMs > 0;

    if (needsDissolve) {
      final previous = await _dissolveFrame(timing);
      if (previous != null) {
        canvas.drawImageRect(
          previous,
          Rect.fromLTWH(0, 0, previous.width.toDouble(), previous.height.toDouble()),
          Offset.zero & size,
          Paint(),
        );
      }

      final alpha =
          (localMs / MovieScenePainter.blendMs).clamp(0.0, 1.0).toDouble();
      canvas.saveLayer(
        Offset.zero & size,
        Paint()..color = Color.fromRGBO(0, 0, 0, alpha),
      );
      _painter.paint(canvas, size, timeMs);
      canvas.restore();
    } else {
      _painter.paint(canvas, size, timeMs);
    }

    final picture = recorder.endRecording();
    try {
      return await picture.toImage(width, height);
    } finally {
      picture.dispose();
    }
  }

  /// The outgoing scene's final frame, rendered once per dissolve.
  Future<ui.Image?> _dissolveFrame(SceneTiming timing) async {
    final cached = _dissolveCache[timing.scene.index];
    if (cached != null) return cached;

    final previousTime = timing.startMs - 1;
    final previousTiming = _timeline.sceneAt(previousTime);
    if (previousTiming == null) return null;

    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    // Painted without the dissolve branch, so this cannot recurse.
    _painter.paint(
      canvas,
      Size(width.toDouble(), height.toDouble()),
      previousTime,
    );

    final picture = recorder.endRecording();
    try {
      final image = await picture.toImage(width, height);
      _dissolveCache[timing.scene.index] = image;
      return image;
    } finally {
      picture.dispose();
    }
  }

  /// Raw RGBA bytes for [timeMs], in the layout every platform encoder can
  /// accept directly (8-bit, non-premultiplied, row-major).
  ///
  /// Converting to PNG here would cost roughly as much as encoding the frame,
  /// so encoders that need bytes get the pixels instead.
  Future<Uint8List> renderFrameRgba(int timeMs) async {
    final image = await renderFrame(timeMs);
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (data == null) {
        throw StateError('The frame could not be read back from the canvas.');
      }
      return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    } finally {
      image.dispose();
    }
  }

  /// PNG of one frame. Used by the storyboard and by single-frame previews,
  /// never inside the export loop.
  Future<Uint8List> renderFramePng(int timeMs) async {
    final image = await renderFrame(timeMs);
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      if (data == null) {
        throw StateError('The frame could not be encoded.');
      }
      return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    } finally {
      image.dispose();
    }
  }

  void dispose() {
    _painter.dispose();
    for (final image in _dissolveCache.values) {
      image.dispose();
    }
    _dissolveCache.clear();
  }
}

/// Decodes image bytes to a `ui.Image`, or null when the bytes are not an
/// image this engine can read.
Future<ui.Image?> decodeMovieImage(Uint8List bytes, {int? targetWidth}) async {
  try {
    final codec = await ui.instantiateImageCodec(
      bytes,
      targetWidth: targetWidth,
    );
    final frame = await codec.getNextFrame();
    codec.dispose();
    return frame.image;
  } catch (error) {
    debugPrint('Movie image could not be decoded: $error');
    return null;
  }
}
