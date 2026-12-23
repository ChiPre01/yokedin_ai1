import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:yoked_in/studio/media/studio_media_cache.dart';
import 'package:yoked_in/studio/model/studio_asset.dart';
import 'package:yoked_in/studio/model/studio_catalog.dart';
import 'package:yoked_in/studio/model/studio_project.dart';

/// Paints one Studio frame at an exact timeline position.
///
/// The same renderer is used by the preview and by the exporter, at different
/// output sizes. That is the only reliable way for an export to match what the
/// editor showed: there is no second implementation to drift.
///
/// Nothing is retained between frames except small caches, so a ten minute
/// project exports with roughly one frame of memory.
class StudioFrameRenderer {
  StudioFrameRenderer({
    required this.project,
    required this.media,
    int? width,
    int? height,
    int? fps,
    this.showSubtitles = true,
  })  : width = width ?? project.width,
        height = height ?? project.height,
        fps = fps ?? project.fps;

  final StudioProject project;
  final StudioMediaCache media;
  final int width;
  final int height;

  /// Frame rate of the frames this renderer produces. The exporter passes its
  /// own setting here: the encoder writes the timestamps under that rate, so
  /// counting frames at the project's rate instead would export a movie whose
  /// speed and length do not match the timeline.
  final int fps;

  /// Kept for the caption editor: a user styling subtitles may want to hide
  /// them while looking at the picture.
  final bool showSubtitles;

  ui.Image? _grain;
  final math.Random _random = math.Random(7);

  int get frameCount {
    final duration = project.durationMs;
    if (duration <= 0 || fps <= 0) return 0;
    return (duration * fps / 1000).ceil();
  }

  int frameTimeMs(int index) {
    if (fps <= 0) return 0;
    return ((index * 1000) / fps).round().clamp(0, project.durationMs);
  }

  /// Renders [timeMs]. The caller owns the returned image.
  Future<ui.Image> render(int timeMs) async {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    final size = Size(width.toDouble(), height.toDouble());

    canvas.drawColor(Color(project.backgroundColor), BlendMode.src);

    // The track list runs from the background up (Video 1 first, then overlay,
    // text and captions), so it is painted in order: later tracks land on top
    // of the footage instead of being hidden behind it.
    for (final track in project.tracks) {
      if (track.isAudio || !track.visible) continue;
      await _paintTrack(canvas, size, track, timeMs);
    }

    final picture = recorder.endRecording();
    try {
      return await picture.toImage(width, height);
    } finally {
      picture.dispose();
    }
  }

  /// RGBA pixels for the exporter, in the layout every encoder accepts.
  Future<Uint8List> renderRgba(int timeMs) async {
    final image = await render(timeMs);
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

  Future<Uint8List> renderPng(int timeMs) async {
    final image = await render(timeMs);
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

  // -----------------------------------------------------------------------
  // Tracks, clips and transitions
  // -----------------------------------------------------------------------

  Future<void> _paintTrack(
    Canvas canvas,
    Size size,
    StudioTrack track,
    int timeMs,
  ) async {
    final clip = track.clipAt(timeMs);
    if (clip == null) return;
    if (track.kind == StudioTrackKind.subtitle && !showSubtitles) return;

    final local = timeMs - clip.startMs;
    final transitionMs = math.min(
      clip.transitionIn.durationMs,
      math.max(0, clip.durationMs ~/ 3),
    );
    final previous = _previousClip(track, clip);

    if (!clip.transitionIn.type.isCut &&
        transitionMs > 60 &&
        local < transitionMs &&
        previous != null) {
      await _paintClip(
        canvas,
        size,
        clip: previous,
        localMs: math.max(0, previous.durationMs - 1),
      );
      await _paintTransition(canvas, size, clip, local, transitionMs);
    } else {
      await _paintClip(canvas, size, clip: clip, localMs: local);
    }
  }

  StudioClip? _previousClip(StudioTrack track, StudioClip clip) {
    StudioClip? best;
    for (final other in track.clips) {
      if (other.id == clip.id) continue;
      if (other.endMs > clip.startMs) continue;
      if (best == null || other.endMs > best.endMs) best = other;
    }
    return best;
  }

  Future<void> _paintTransition(
    Canvas canvas,
    Size size,
    StudioClip clip,
    int localMs,
    int durationMs,
  ) async {
    final p = (localMs / durationMs).clamp(0.0, 1.0);
    final type = clip.transitionIn.type;

    switch (type) {
      case StudioTransitionType.cut:
      case StudioTransitionType.dissolve:
      case StudioTransitionType.fade:
        await _paintClip(
          canvas,
          size,
          clip: clip,
          localMs: localMs,
          opacityOverride: p,
        );
      case StudioTransitionType.slide:
      case StudioTransitionType.push:
        canvas.save();
        canvas.translate(size.width * (1 - p), 0);
        await _paintClip(canvas, size, clip: clip, localMs: localMs);
        canvas.restore();
      case StudioTransitionType.wipe:
        canvas.save();
        canvas.clipRect(Rect.fromLTWH(0, 0, size.width * p, size.height));
        await _paintClip(canvas, size, clip: clip, localMs: localMs);
        canvas.restore();
      case StudioTransitionType.zoom:
        await _paintClip(
          canvas,
          size,
          clip: clip,
          localMs: localMs,
          opacityOverride: p,
          scaleMultiplier: 1.28 - 0.28 * p,
        );
      case StudioTransitionType.spin:
        canvas.save();
        canvas.translate(size.width / 2, size.height / 2);
        canvas.rotate((1 - p) * 1.0);
        canvas.scale(1.18 - 0.18 * p);
        canvas.translate(-size.width / 2, -size.height / 2);
        await _paintClip(
          canvas,
          size,
          clip: clip,
          localMs: localMs,
          opacityOverride: p,
        );
        canvas.restore();
      case StudioTransitionType.blur:
        await _paintClip(
          canvas,
          size,
          clip: clip,
          localMs: localMs,
          opacityOverride: p,
          blurSigma: (1 - p) * 24,
        );
      case StudioTransitionType.flash:
        await _paintClip(canvas, size, clip: clip, localMs: localMs);
        canvas.drawRect(
          Offset.zero & size,
          Paint()
            ..color = Colors.white.withValues(
              alpha: (math.sin(p * math.pi) * 0.9).clamp(0.0, 1.0),
            ),
        );
      case StudioTransitionType.glitch:
        canvas.save();
        canvas.translate(math.sin(p * 38) * 14 * (1 - p), 0);
        await _paintClip(
          canvas,
          size,
          clip: clip,
          localMs: localMs,
          opacityOverride: p,
        );
        canvas.restore();
        final bars = 9;
        for (var index = 0; index < bars; index += 1) {
          final y = _random.nextDouble() * size.height;
          final h = 2 + _random.nextDouble() * 10;
          canvas.drawRect(
            Rect.fromLTWH(0, y, size.width, h),
            Paint()
              ..color = (index.isEven ? Colors.white : Colors.black)
                  .withValues(alpha: 0.22 * (1 - p)),
          );
        }
      case StudioTransitionType.maskCircle:
        canvas.save();
        canvas.clipPath(
          Path()
            ..addOval(
              Rect.fromCircle(
                center: size.center(Offset.zero),
                radius: p * size.longestSide * 0.78,
              ),
            ),
        );
        await _paintClip(canvas, size, clip: clip, localMs: localMs);
        canvas.restore();
      case StudioTransitionType.maskStar:
        canvas.save();
        canvas.clipPath(
          _starPath(
            Rect.fromCenter(
              center: size.center(Offset.zero),
              width: p * size.longestSide * 1.5,
              height: p * size.longestSide * 1.5,
            ),
            points: 6,
            innerRatio: 0.52,
          ),
        );
        await _paintClip(canvas, size, clip: clip, localMs: localMs);
        canvas.restore();
    }
  }

  Future<void> _paintClip(
    Canvas canvas,
    Size size, {
    required StudioClip clip,
    required int localMs,
    double? opacityOverride,
    double scaleMultiplier = 1,
    double blurSigma = 0,
  }) async {
    final baseOpacity = clip.keyframes.valueAt(
      StudioKeyframes.opacity,
      clip.transform.opacity,
      localMs,
    );
    final opacity =
        (baseOpacity * (opacityOverride ?? 1)).clamp(0.0, 1.0);
    if (opacity <= 0.002) return;

    if (clip.kind == StudioClipKind.text) {
      _paintText(
        canvas,
        size,
        clip: clip,
        localMs: localMs,
        opacity: opacity,
        scaleMultiplier: scaleMultiplier,
      );
      return;
    }

    if (clip.kind == StudioClipKind.shape) {
      _paintShape(
        canvas,
        size,
        clip: clip,
        localMs: localMs,
        opacity: opacity,
        scaleMultiplier: scaleMultiplier,
      );
      return;
    }

    final asset = project.assetFor(clip.assetId);
    if (asset == null) return;

    final source = await _sourceImage(clip, asset, localMs, size);
    if (source == null) return;

    ui.Image? processed;
    var drawable = source;
    if (clip.hasPixelEffects) {
      processed = await _applyPixelEffects(source, clip);
      if (processed != null) drawable = processed;
    }

    try {
      final frame = _frameRect(size, clip);
      final transform = clip.transform;
      final grade = clip.grade;
      final blurEffect = clip.effect(StudioEffectType.blur);
      final motionBlur = clip.effect(StudioEffectType.motionBlur);
      final sigma = blurSigma +
          (blurEffect == null ? 0 : blurEffect.amount * 18) +
          (motionBlur == null ? 0 : motionBlur.amount * 8);

      final layerPaint = Paint()
        ..color = const Color(0xFF000000).withValues(alpha: opacity);
      if (!grade.isNeutral) {
        layerPaint.colorFilter = ColorFilter.matrix(studioColorMatrix(grade));
      }
      if (sigma > 0.05) {
        layerPaint.imageFilter = ui.ImageFilter.blur(
          sigmaX: sigma,
          sigmaY: sigma,
          tileMode: TileMode.decal,
        );
      }

      canvas.saveLayer(null, layerPaint);

      final scale = clip.scaleAt(localMs) * scaleMultiplier;
      final rotation = clip.rotationAt(localMs) * math.pi / 180;

      canvas.save();
      canvas.clipRect(frame);
      if (clip.mask.isActive) {
        canvas.clipPath(_maskPath(clip.mask, frame));
      }

      canvas.translate(
        frame.center.dx + (clip.xAt(localMs) - 0.5) * frame.width,
        frame.center.dy + (clip.yAt(localMs) - 0.5) * frame.height,
      );
      canvas.rotate(rotation);
      canvas.scale(
        scale * (transform.flipHorizontal ? -1 : 1),
        scale * (transform.flipVertical ? -1 : 1),
      );

      _drawCover(canvas, drawable, frame, clip, localMs);

      // Glow is the same picture blurred and added on top, which is how a real
      // bloom reads on screen.
      final glow = clip.effect(StudioEffectType.glow);
      if (glow != null) {
        canvas.saveLayer(
          null,
          Paint()
            ..blendMode = BlendMode.plus
            ..color = const Color(0xFF000000)
                .withValues(alpha: glow.amount * 0.65)
            ..imageFilter = ui.ImageFilter.blur(
              sigmaX: 6 + glow.amount * 26,
              sigmaY: 6 + glow.amount * 26,
            ),
        );
        _drawCover(canvas, drawable, frame, clip, localMs);
        canvas.restore();
      }

      final chromatic = clip.effect(StudioEffectType.chromatic);
      if (chromatic != null) {
        final shift = 1 + chromatic.amount * 12;
        canvas.saveLayer(
          null,
          Paint()..blendMode = BlendMode.plus,
        );
        _drawCover(
          canvas,
          drawable,
          frame,
          clip,
          localMs,
          dx: shift,
          paint: Paint()
            ..filterQuality = FilterQuality.low
            ..colorFilter = ColorFilter.matrix(const [
              1, 0, 0, 0, 0,
              0, 0, 0, 0, 0,
              0, 0, 0, 0, 0,
              0, 0, 0, 1, 0,
            ]),
        );
        _drawCover(
          canvas,
          drawable,
          frame,
          clip,
          localMs,
          dx: -shift,
          paint: Paint()
            ..filterQuality = FilterQuality.low
            ..colorFilter = ColorFilter.matrix(const [
              0, 0, 0, 0, 0,
              0, 0, 0, 0, 0,
              0, 0, 1, 0, 0,
              0, 0, 0, 1, 0,
            ]),
        );
        canvas.restore();
      }

      canvas.restore();

      _paintOverlays(canvas, frame, clip, localMs);

      canvas.restore();
    } finally {
      processed?.dispose();
    }
  }

  Future<ui.Image?> _sourceImage(
    StudioClip clip,
    StudioAsset asset,
    int localMs,
    Size size,
  ) async {
    if (clip.kind == StudioClipKind.image) {
      return media.still(asset, maxWidth: math.max(640, width));
    }
    if (clip.kind == StudioClipKind.video) {
      return media.videoFrame(
        asset,
        clip.sourceTimeAt(clip.startMs + localMs),
        width: width,
        height: height,
      );
    }
    return null;
  }

  Rect _frameRect(Size size, StudioClip clip) {
    final frame = clip.transform.frame;
    return Rect.fromLTWH(
      frame.left * size.width,
      frame.top * size.height,
      frame.width * size.width,
      frame.height * size.height,
    );
  }

  void _drawCover(
    Canvas canvas,
    ui.Image image,
    Rect frame,
    StudioClip clip,
    int localMs, {
    double dx = 0,
    Paint? paint,
  }) {
    final crop = clip.transform.crop;
    final src = Rect.fromLTWH(
      image.width * crop.left,
      image.height * crop.top,
      math.max(1, image.width * crop.widthFraction),
      math.max(1, image.height * crop.heightFraction),
    );

    final ratio = src.width / src.height;
    final boxRatio = frame.width / frame.height;
    double drawWidth;
    double drawHeight;
    if (ratio > boxRatio) {
      drawHeight = frame.height;
      drawWidth = drawHeight * ratio;
    } else {
      drawWidth = frame.width;
      drawHeight = drawWidth / ratio;
    }

    final dst = Rect.fromCenter(
      center: Offset(dx, 0),
      width: drawWidth,
      height: drawHeight,
    );

    final distortion = clip.effect(StudioEffectType.distortion);
    if (distortion == null) {
      canvas.drawImageRect(
        image,
        src,
        dst,
        paint ?? (Paint()..filterQuality = FilterQuality.medium),
      );
      return;
    }

    // Ribbon distortion: the picture is drawn in thin horizontal strips, each
    // offset by a moving sine wave. It is a real per-pixel displacement, not a
    // colour overlay, so it also shows in the export.
    final strips = 90;
    final stripHeight = dst.height / strips;
    final sourceStrip = src.height / strips;
    final phase = localMs / 420.0;
    final strength = distortion.amount * 26;
    for (var index = 0; index < strips; index += 1) {
      final wave = math.sin(phase + index * 0.18);
      canvas.drawImageRect(
        image,
        Rect.fromLTWH(
          src.left,
          src.top + index * sourceStrip,
          src.width,
          sourceStrip,
        ),
        Rect.fromLTWH(
          dst.left + wave * strength,
          dst.top + index * stripHeight,
          dst.width,
          stripHeight + 0.6,
        ),
        paint ?? (Paint()..filterQuality = FilterQuality.low),
      );
    }
  }

  void _paintOverlays(
    Canvas canvas,
    Rect frame,
    StudioClip clip,
    int localMs,
  ) {
    final vignette = clip.effect(StudioEffectType.vignette);
    if (vignette != null) {
      canvas.drawRect(
        frame,
        Paint()
          ..shader = ui.Gradient.radial(
            frame.center,
            frame.longestSide * 0.62,
            [
              const Color(0x00000000),
              Colors.black.withValues(alpha: vignette.amount * 0.85),
            ],
            [0.42, 1.0],
          ),
      );
    }

    final grain = clip.effect(StudioEffectType.grain);
    if (grain != null) {
      final texture = _grainTexture();
      if (texture != null) {
        canvas.drawImageRect(
          texture,
          Rect.fromLTWH(
            0,
            0,
            texture.width.toDouble(),
            texture.height.toDouble(),
          ),
          frame,
          Paint()
            ..blendMode = BlendMode.overlay
            ..color = const Color(0xFF000000)
                .withValues(alpha: grain.amount * 0.5),
        );
      }
    }

    final relight = clip.effect(StudioEffectType.relight);
    if (relight != null) {
      final flicker =
          0.85 + 0.15 * math.sin((localMs % 4000) / 4000 * math.pi * 2);
      canvas.drawRect(
        frame,
        Paint()
          ..blendMode = BlendMode.softLight
          ..shader = ui.Gradient.radial(
            Offset(frame.left + frame.width * 0.28, frame.top + frame.height * 0.2),
            frame.longestSide * 0.9,
            [
              Colors.white.withValues(alpha: relight.amount * flicker),
              const Color(0x00FFFFFF),
            ],
            [0.0, 1.0],
          ),
      );
    }
  }

  ui.Image? _grainTexture() {
    final existing = _grain;
    if (existing != null) return existing;

    const edge = 192;
    final rgba = Uint8List(edge * edge * 4);
    for (var index = 0; index < edge * edge; index += 1) {
      final value = 90 + _random.nextInt(140);
      rgba[index * 4] = value;
      rgba[index * 4 + 1] = value;
      rgba[index * 4 + 2] = value;
      rgba[index * 4 + 3] = 190;
    }

    ui.Image? image;
    ui.decodeImageFromPixels(
      rgba,
      edge,
      edge,
      ui.PixelFormat.rgba8888,
      (decoded) => image = decoded,
    );
    _grain = image;
    return _grain;
  }

  // -----------------------------------------------------------------------
  // Text
  // -----------------------------------------------------------------------

  void _paintText(
    Canvas canvas,
    Size size, {
    required StudioClip clip,
    required int localMs,
    required double opacity,
    double scaleMultiplier = 1,
  }) {
    final spec = clip.text;
    final frame = _frameRect(size, clip);
    final scale = size.height / 1080;

    var text = spec.displayText;
    var alpha = opacity;
    var offset = Offset.zero;
    var animationScale = 1.0;

    final animMs = math.min(700, math.max(120, clip.durationMs ~/ 3));
    final p = (localMs / animMs).clamp(0.0, 1.0);

    switch (spec.animation) {
      case StudioTextAnimation.none:
        break;
      case StudioTextAnimation.fadeIn:
        alpha *= p;
      case StudioTextAnimation.slideUp:
        alpha *= p;
        offset += Offset(0, (1 - p) * 60 * scale);
      case StudioTextAnimation.slideLeft:
        alpha *= p;
        offset += Offset((1 - p) * 140 * scale, 0);
      case StudioTextAnimation.pop:
        alpha *= math.min(1, p * 1.6);
        animationScale = 0.72 + 0.28 * StudioEasing.bounceOut.apply(p);
      case StudioTextAnimation.typewriter:
        final count = (text.length * p).floor().clamp(0, text.length);
        text = text.substring(0, count);
      case StudioTextAnimation.bounce:
        alpha *= math.min(1, p * 2);
        offset += Offset(
          0,
          -math.sin(p * math.pi * 2) * 22 * scale * (1 - p),
        );
      case StudioTextAnimation.zoomIn:
        alpha *= p;
        animationScale = 0.7 + 0.3 * StudioEasing.easeOut.apply(p);
    }

    if (text.trim().isEmpty || alpha <= 0.002) return;

    final fontSize = spec.fontSize * scale;
    final TextStyle baseStyle = TextStyle(
      fontSize: fontSize,
      fontWeight: spec.bold ? FontWeight.w800 : FontWeight.w500,
      fontStyle: spec.italic ? FontStyle.italic : FontStyle.normal,
      decoration: spec.underline ? TextDecoration.underline : TextDecoration.none,
      decorationColor: Color(spec.color),
      color: Color(spec.color),
      height: spec.lineHeight,
      letterSpacing: spec.letterSpacing * scale,
      fontFamily: spec.fontFamily.trim().isEmpty ? null : spec.fontFamily,
      shadows: spec.shadow
          ? [
              Shadow(
                color: Colors.black.withValues(alpha: 0.45),
                blurRadius: 12 * scale,
                offset: Offset(0, 3 * scale),
              ),
            ]
          : null,
    );

    final maxWidth = frame.width * spec.maxWidth;
    final textAlign = switch (spec.align) {
      'left' => TextAlign.left,
      'right' => TextAlign.right,
      _ => TextAlign.center,
    };

    final painter = TextPainter(
      text: TextSpan(text: text, style: baseStyle),
      textAlign: textAlign,
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: maxWidth);

    final centre = Offset(
      frame.center.dx + (clip.xAt(localMs) - 0.5) * frame.width,
      frame.center.dy + (clip.yAt(localMs) - 0.5) * frame.height,
    ) + offset;

    final slideScale = clip.scaleAt(localMs) * scaleMultiplier * animationScale;
    final rotation = clip.rotationAt(localMs) * math.pi / 180;

    canvas.saveLayer(
      null,
      Paint()
        ..color = const Color(0xFF000000).withValues(alpha: alpha.clamp(0.0, 1.0)),
    );
    canvas.translate(centre.dx, centre.dy);
    canvas.rotate(rotation);
    canvas.scale(slideScale, slideScale);
    canvas.translate(-centre.dx, -centre.dy);

    final textOrigin = Offset(
      centre.dx - painter.width / 2,
      centre.dy - painter.height / 2,
    );

    if ((spec.background >> 24) & 0xFF != 0) {
      final padding = 16 * scale;
      final rect = Rect.fromLTWH(
        textOrigin.dx - padding,
        textOrigin.dy - padding * 0.7,
        painter.width + padding * 2,
        painter.height + padding * 1.4,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, Radius.circular(10 * scale)),
        Paint()..color = Color(spec.background),
      );
    }

    if (spec.outlineWidth > 0) {
      final outlineStyle = TextStyle(
        fontSize: fontSize,
        fontWeight: spec.bold ? FontWeight.w800 : FontWeight.w500,
        fontStyle: spec.italic ? FontStyle.italic : FontStyle.normal,
        height: spec.lineHeight,
        letterSpacing: spec.letterSpacing * scale,
        fontFamily: spec.fontFamily.trim().isEmpty ? null : spec.fontFamily,
        foreground: Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = spec.outlineWidth * scale
          ..strokeJoin = StrokeJoin.round
          ..color = Color(spec.outlineColor),
      );
      final outlinePainter = TextPainter(
        text: TextSpan(text: text, style: outlineStyle),
        textAlign: textAlign,
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: maxWidth);
      outlinePainter.paint(canvas, textOrigin);
    }

    painter.paint(canvas, textOrigin);
    canvas.restore();
  }

  // -----------------------------------------------------------------------
  // Shapes and stickers
  // -----------------------------------------------------------------------

  void _paintShape(
    Canvas canvas,
    Size size, {
    required StudioClip clip,
    required int localMs,
    required double opacity,
    double scaleMultiplier = 1,
  }) {
    final frame = _frameRect(size, clip);
    final spec = clip.shape;
    final centre = Offset(
      frame.center.dx + (clip.xAt(localMs) - 0.5) * frame.width,
      frame.center.dy + (clip.yAt(localMs) - 0.5) * frame.height,
    );
    final base = math.min(frame.width, frame.height) * 0.45;
    final side = base * clip.scaleAt(localMs) * scaleMultiplier;
    final rotation = clip.rotationAt(localMs) * math.pi / 180;
    final colour = Color(spec.color).withValues(alpha: opacity);

    canvas.save();
    canvas.translate(centre.dx, centre.dy);
    canvas.rotate(rotation);

    if (spec.type == StudioShapeType.emoji) {
      final painter = TextPainter(
        text: TextSpan(
          text: spec.emoji,
          style: TextStyle(fontSize: side, color: Colors.white.withValues(alpha: opacity)),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      painter.paint(canvas, Offset(-painter.width / 2, -painter.height / 2));
      canvas.restore();
      return;
    }

    final rect = Rect.fromCenter(center: Offset.zero, width: side, height: side);
    final Path path;
    switch (spec.type) {
      case StudioShapeType.circle:
        path = Path()..addOval(rect);
      case StudioShapeType.rounded:
        path = Path()
          ..addRRect(
            RRect.fromRectAndRadius(rect, Radius.circular(side * 0.18)),
          );
      case StudioShapeType.triangle:
        path = Path()
          ..moveTo(0, -side / 2)
          ..lineTo(side / 2, side / 2)
          ..lineTo(-side / 2, side / 2)
          ..close();
      case StudioShapeType.star:
        path = _starPath(rect, points: 5, innerRatio: 0.45);
      case StudioShapeType.heart:
        path = _heartPath(rect);
      case StudioShapeType.arrow:
        path = Path()
          ..moveTo(-side / 2, -side * 0.12)
          ..lineTo(side * 0.1, -side * 0.12)
          ..lineTo(side * 0.1, -side * 0.32)
          ..lineTo(side / 2, 0)
          ..lineTo(side * 0.1, side * 0.32)
          ..lineTo(side * 0.1, side * 0.12)
          ..lineTo(-side / 2, side * 0.12)
          ..close();
      case StudioShapeType.line:
        path = Path()
          ..addRect(
            Rect.fromCenter(
              center: Offset.zero,
              width: side,
              height: math.max(4, side * 0.045),
            ),
          );
      case StudioShapeType.speechBubble:
        path = Path()
          ..addRRect(
            RRect.fromRectAndRadius(
              Rect.fromLTWH(-side / 2, -side * 0.4, side, side * 0.66),
              Radius.circular(side * 0.16),
            ),
          )
          ..moveTo(-side * 0.1, side * 0.26)
          ..lineTo(0, side * 0.5)
          ..lineTo(side * 0.12, side * 0.26)
          ..close();
      case StudioShapeType.rectangle:
      case StudioShapeType.emoji:
        path = Path()..addRect(rect);
    }

    if (spec.strokeOnly) {
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = spec.strokeWidth
          ..strokeJoin = StrokeJoin.round
          ..color = colour,
      );
    } else {
      canvas.drawPath(path, Paint()..color = colour);
    }
    canvas.restore();
  }

  // -----------------------------------------------------------------------
  // Pixel effects
  // -----------------------------------------------------------------------

  Future<ui.Image?> _applyPixelEffects(ui.Image image, StudioClip clip) async {
    final effects = clip.effects
        .where((effect) => effect.enabled && effect.type.needsPixels)
        .toList();
    if (effects.isEmpty) return null;

    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (data == null) return null;

    final bytes = Uint8List.fromList(
      data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
    );
    final width = image.width;
    final height = image.height;
    var changed = false;

    for (final effect in effects) {
      switch (effect.type) {
        case StudioEffectType.chromaKey:
          _keyColour(
            bytes,
            width,
            height,
            Color(effect.color),
            effect.tolerance,
            effect.amount,
          );
          changed = true;
        case StudioEffectType.backgroundRemoval:
          final key = _cornerAverage(bytes, width, height);
          _keyColour(bytes, width, height, key, effect.tolerance + 0.1, 1);
          changed = true;
        case StudioEffectType.sharpen:
          _sharpen(bytes, width, height, effect.amount);
          changed = true;
        case StudioEffectType.denoise:
          _denoise(bytes, width, height, effect.amount);
          changed = true;
        case StudioEffectType.faceSmooth:
          _smoothSkin(bytes, width, height, effect.amount);
          changed = true;
        default:
          break;
      }
    }

    if (!changed) return null;

    final completer = Completer<ui.Image?>();
    ui.decodeImageFromPixels(
      bytes,
      width,
      height,
      ui.PixelFormat.rgba8888,
      completer.complete,
    );
    return completer.future;
  }

  static void _keyColour(
    Uint8List rgba,
    int width,
    int height,
    Color key,
    double tolerance,
    double amount,
  ) {
    final kr = (key.r * 255).round();
    final kg = (key.g * 255).round();
    final kb = (key.b * 255).round();
    final softness = math.max(0.02, tolerance) * 441.0;
    final strength = amount.clamp(0.0, 1.0);

    for (var index = 0; index < rgba.length; index += 4) {
      // Already transparent: leave it alone.
      if (rgba[index + 3] == 0) continue;

      final dr = rgba[index] - kr;
      final dg = rgba[index + 1] - kg;
      final db = rgba[index + 2] - kb;
      final distance = math.sqrt((dr * dr + dg * dg + db * db).toDouble());

      if (distance < softness) {
        final edge = (distance / softness).clamp(0.0, 1.0);
        final alpha = (edge * rgba[index + 3] * (1 - strength * 0.9)).round();
        rgba[index + 3] = alpha.clamp(0, 255);
      }
    }
  }

  static Color _cornerAverage(Uint8List rgba, int width, int height) {
    final points = <int>[0, (width - 1) * 4, (height - 1) * width * 4];
    var r = 0;
    var g = 0;
    var b = 0;
    for (final at in points) {
      r += rgba[at];
      g += rgba[at + 1];
      b += rgba[at + 2];
    }
    return Color.fromARGB(255, r ~/ points.length, g ~/ points.length, b ~/ points.length);
  }

  static void _sharpen(Uint8List rgba, int width, int height, double amount) {
    final strength = (amount * 1.1).clamp(0.0, 1.4);
    if (strength <= 0.02) return;
    final source = Uint8List.fromList(rgba);

    for (var y = 1; y < height - 1; y += 1) {
      for (var x = 1; x < width - 1; x += 1) {
        final index = (y * width + x) * 4;
        for (var channel = 0; channel < 3; channel += 1) {
          final centre = source[index + channel];
          final neighbours =
              source[index - 4 + channel] +
                  source[index + 4 + channel] +
                  source[index - width * 4 + channel] +
                  source[index + width * 4 + channel];
          final value = centre + (centre - neighbours / 4) * strength;
          rgba[index + channel] = value.clamp(0, 255).round();
        }
      }
    }
  }

  static void _denoise(Uint8List rgba, int width, int height, double amount) {
    final mix = (amount * 0.75).clamp(0.0, 0.9);
    final source = Uint8List.fromList(rgba);

    for (var y = 1; y < height - 1; y += 1) {
      for (var x = 1; x < width - 1; x += 1) {
        final index = (y * width + x) * 4;
        for (var channel = 0; channel < 3; channel += 1) {
          final sum = source[index - 4 + channel] +
              source[index + 4 + channel] +
              source[index - width * 4 + channel] +
              source[index + width * 4 + channel] +
              source[index + channel];
          final average = sum / 5;
          rgba[index + channel] =
              (source[index + channel] * (1 - mix) + average * mix)
                  .clamp(0, 255)
                  .round();
        }
      }
    }
  }

  static void _smoothSkin(Uint8List rgba, int width, int height, double amount) {
    final mix = (amount * 0.55).clamp(0.0, 0.7);
    final source = Uint8List.fromList(rgba);

    for (var y = 1; y < height - 1; y += 2) {
      for (var x = 1; x < width - 1; x += 2) {
        final index = (y * width + x) * 4;
        final r = source[index];
        final g = source[index + 1];
        final b = source[index + 2];
        // Rough skin-tone test: red dominant, warm, not near-grey. Enough to
        // keep smoothing off backgrounds and dark clothing.
        final skin = r > 70 &&
            r > g &&
            g > b * 0.85 &&
            (r - b) > 12 &&
            (r - g) < 110;
        if (!skin) continue;

        for (var channel = 0; channel < 3; channel += 1) {
          final sum = source[index - 4 + channel] +
              source[index + 4 + channel] +
              source[index - width * 4 + channel] +
              source[index + width * 4 + channel] +
              source[index + channel];
          final average = sum / 5;
          rgba[index + channel] =
              (source[index + channel] * (1 - mix) + average * mix)
                  .clamp(0, 255)
                  .round();
        }
      }
    }
  }

  // -----------------------------------------------------------------------
  // Geometry
  // -----------------------------------------------------------------------

  static Path _maskPath(StudioMask mask, Rect frame) {
    var path = Path();
    switch (mask.type) {
      case StudioMaskType.none:
        path.addRect(frame);
      case StudioMaskType.rectangle:
        path.addRect(frame);
      case StudioMaskType.rounded:
        path.addRRect(
          RRect.fromRectAndRadius(
            frame,
            Radius.circular(frame.shortestSide * mask.roundness),
          ),
        );
      case StudioMaskType.circle:
        path.addOval(
          Rect.fromCenter(
            center: frame.center,
            width: frame.shortestSide,
            height: frame.shortestSide,
          ),
        );
      case StudioMaskType.ellipse:
        path.addOval(frame);
      case StudioMaskType.star:
        path = _starPath(frame, points: 5, innerRatio: 0.46);
      case StudioMaskType.heart:
        path = _heartPath(frame);
      case StudioMaskType.triangle:
        path
          ..moveTo(frame.center.dx, frame.top)
          ..lineTo(frame.right, frame.bottom)
          ..lineTo(frame.left, frame.bottom)
          ..close();
    }
    return path;
  }

  static Path _starPath(Rect rect, {required int points, required double innerRatio}) {
    final path = Path();
    final centre = rect.center;
    final outer = math.min(rect.width, rect.height) / 2;
    final inner = outer * innerRatio;
    for (var index = 0; index < points * 2; index += 1) {
      final radius = index.isEven ? outer : inner;
      final angle = -math.pi / 2 + index * math.pi / points;
      final point = Offset(
        centre.dx + math.cos(angle) * radius,
        centre.dy + math.sin(angle) * radius,
      );
      if (index == 0) {
        path.moveTo(point.dx, point.dy);
      } else {
        path.lineTo(point.dx, point.dy);
      }
    }
    path.close();
    return path;
  }

  static Path _heartPath(Rect rect) {
    final centre = rect.center;
    final width = rect.width;
    final height = rect.height;
    final path = Path()
      ..moveTo(centre.dx, centre.dy + height * 0.34)
      ..cubicTo(
        centre.dx - width * 0.52,
        centre.dy - height * 0.02,
        centre.dx - width * 0.28,
        centre.dy - height * 0.5,
        centre.dx,
        centre.dy - height * 0.18,
      )
      ..cubicTo(
        centre.dx + width * 0.28,
        centre.dy - height * 0.5,
        centre.dx + width * 0.52,
        centre.dy - height * 0.02,
        centre.dx,
        centre.dy + height * 0.34,
      )
      ..close();
    return path;
  }

  void dispose() {
    _grain?.dispose();
    _grain = null;
  }
}

/// The colour matrix that carries a clip's colour grade.
///
/// Preview and export both call this, so a slider cannot look different in the
/// finished file. Values are folded into one 4×5 matrix to keep it to a single
/// GPU pass per clip.
List<double> studioColorMatrix(StudioColorGrade grade) {
  var matrix = _identity;

  if (grade.exposure != 0) {
    final factor = 1 + grade.exposure * 0.8;
    matrix = _multiply(_scale(factor), matrix);
  }
  if (grade.brightness != 0) {
    matrix = _multiply(_offset(grade.brightness * 90), matrix);
  }
  if (grade.contrast != 0) {
    matrix = _multiply(_contrast(1 + grade.contrast * 0.9), matrix);
  }
  if (grade.saturation != 0) {
    matrix = _multiply(_saturation(1 + grade.saturation), matrix);
  }
  if (grade.temperature != 0) {
    matrix = _multiply(
      _channelScale(
        1 + grade.temperature * 0.22,
        1,
        1 - grade.temperature * 0.22,
      ),
      matrix,
    );
  }
  if (grade.tint != 0) {
    matrix = _multiply(
      _channelScale(1 - grade.tint * 0.1, 1 + grade.tint * 0.2, 1 - grade.tint * 0.1),
      matrix,
    );
  }
  if (grade.shadows != 0) {
    matrix = _multiply(_offset(grade.shadows * 45), matrix);
  }
  if (grade.highlights != 0) {
    matrix = _multiply(
      _multiply(_scale(1 + grade.highlights * 0.18), _offset(-grade.highlights * 12)),
      matrix,
    );
  }
  if (grade.fade > 0) {
    final lift = grade.fade * 34;
    final contrast = 1 - grade.fade * 0.3;
    matrix = _multiply(
      _multiply(_offset(lift), _contrast(contrast)),
      matrix,
    );
  }

  matrix = _multiply(_lut(grade.lut), matrix);
  return matrix;
}

const List<double> _identity = [
  1, 0, 0, 0, 0,
  0, 1, 0, 0, 0,
  0, 0, 1, 0, 0,
  0, 0, 0, 1, 0,
];

List<double> _multiply(List<double> a, List<double> b) {
  final out = List<double>.filled(20, 0);
  for (var row = 0; row < 4; row += 1) {
    for (var column = 0; column < 4; column += 1) {
      var sum = 0.0;
      for (var k = 0; k < 4; k += 1) {
        sum += a[row * 5 + k] * b[k * 5 + column];
      }
      out[row * 5 + column] = sum;
    }
    var offset = a[row * 5 + 4];
    for (var k = 0; k < 4; k += 1) {
      offset += a[row * 5 + k] * b[k * 5 + 4];
    }
    out[row * 5 + 4] = offset;
  }
  return out;
}

List<double> _scale(double factor) => [
      factor, 0, 0, 0, 0,
      0, factor, 0, 0, 0,
      0, 0, factor, 0, 0,
      0, 0, 0, 1, 0,
    ];

List<double> _offset(double amount) => [
      1, 0, 0, 0, amount,
      0, 1, 0, 0, amount,
      0, 0, 1, 0, amount,
      0, 0, 0, 1, 0,
    ];

List<double> _contrast(double factor) => [
      factor, 0, 0, 0, 128 * (1 - factor),
      0, factor, 0, 0, 128 * (1 - factor),
      0, 0, factor, 0, 128 * (1 - factor),
      0, 0, 0, 1, 0,
    ];

List<double> _saturation(double factor) {
  const lr = 0.2126;
  const lg = 0.7152;
  const lb = 0.0722;
  final inverse = 1 - factor;
  return [
    lr * inverse + factor, lg * inverse, lb * inverse, 0, 0,
    lr * inverse, lg * inverse + factor, lb * inverse, 0, 0,
    lr * inverse, lg * inverse, lb * inverse + factor, 0, 0,
    0, 0, 0, 1, 0,
  ];
}

List<double> _channelScale(double r, double g, double b) => [
      r, 0, 0, 0, 0,
      0, g, 0, 0, 0,
      0, 0, b, 0, 0,
      0, 0, 0, 1, 0,
    ];

List<double> _lut(StudioLut lut) {
  if (lut == StudioLut.none) return _identity;
  return StudioCatalog.lutMatrix(lut);
}
