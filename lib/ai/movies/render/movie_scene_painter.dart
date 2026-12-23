import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:yoked_in/ai/characters/calls/character_animation_math.dart';
import 'package:yoked_in/ai/characters/calls/character_call_controller.dart';
import 'package:yoked_in/ai/characters/calls/speech_energy_tracker.dart';
import 'package:yoked_in/ai/characters/expression/character_motion_profile.dart';
import 'package:yoked_in/ai/movies/models/movie_scene.dart';
import 'package:yoked_in/ai/movies/models/movie_timeline.dart';

/// Draws one frame of a movie at a given timeline position.
///
/// This is the export renderer, not the call animator: it receives the time to
/// draw and paints that instant, with no AnimationController, ticker or screen
/// refresh involved. The same class paints the in-app preview, so what the user
/// watches is what the file contains.
///
/// Character motion is not re-invented here. Poses, gestures and mouth shading
/// all come from [CharacterAnimationMath], which is what the call screen uses.
class MovieScenePainter {
  MovieScenePainter({
    required this.timeline,
    required this.characters,
    required this.backgrounds,
    this.profiles = const {},
    this.poseSamplesPerSecond = 12,
    this.subtitleScale = 1.0,
  });

  final MovieTimeline timeline;

  /// Decoded character portraits, by character id.
  final Map<String, ui.Image> characters;

  /// Decoded scene backgrounds, by scene index.
  final Map<int, ui.Image> backgrounds;

  /// Motion profiles by character id. Missing ids fall back to the human
  /// profile, which is what the call animator does for an unknown category.
  final Map<String, CharacterMotionProfile> profiles;

  /// How often expensive pose maths runs. Frames between samples interpolate,
  /// so output stays at 24 fps while this runs 12 times a second.
  final int poseSamplesPerSecond;

  /// Subtitles are drawn relative to the frame so a 640×360 export reads the
  /// same as a 1280×720 one.
  final double subtitleScale;

  final Map<String, TextPainter> _subtitleCache = {};

  /// How long a transition blend lasts.
  static const int blendMs = 550;

  void paint(Canvas canvas, Size size, int timeMs) {
    final timing = timeline.sceneAt(timeMs);
    if (timing == null) {
      canvas.drawRect(
        Offset.zero & size,
        Paint()..color = const Color(0xFF0B0B10),
      );
      return;
    }

    final localMs = (timeMs - timing.startMs).clamp(0, timing.durationMs);
    final progress = timing.durationMs <= 0
        ? 0.0
        : (localMs / timing.durationMs).clamp(0.0, 1.0);

    // Slide and fade are applied to the scene content; the slide offset moves
    // the whole picture, so it has to be set up before anything is drawn.
    final slide = timing.scene.transition == MovieTransition.slide
        ? (1 - _blendProgress(localMs)) * size.width * 0.12
        : 0.0;

    canvas.save();
    if (slide != 0) canvas.translate(slide, 0);

    // The scene picture already shows the characters, so no portrait is
    // pasted over it. Only the background and the subtitles are drawn.
    _paintBackground(canvas, size, timing, progress);

    canvas.restore();

    // A fade sits above the picture, so it also dims the incoming scene's
    // characters instead of only the background.
    if (timing.scene.transition == MovieTransition.fade) {
      final alpha = 1 - _blendProgress(localMs);
      if (alpha > 0) {
        canvas.drawRect(
          Offset.zero & size,
          Paint()..color = Color.fromRGBO(0, 0, 0, alpha),
        );
      }
    }

    _paintSubtitles(canvas, size, timing, localMs, progress);
  }

  double _blendProgress(int localMs) {
    if (localMs >= blendMs) return 1;
    return (localMs / blendMs).clamp(0.0, 1.0);
  }

  // -------------------------------------------------------------------
  // Background and camera
  // -------------------------------------------------------------------

  void _paintBackground(
    Canvas canvas,
    Size size,
    SceneTiming timing,
    double progress,
  ) {
    final image = backgrounds[timing.scene.index];

    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = const Color(0xFF12121A),
    );

    if (image == null) {
      _paintPlaceholderBackground(canvas, size, timing);
      return;
    }

    // Camera: a slow move on an otherwise still picture. The values are small
    // on purpose; a big push on a flat image looks like a mistake.
    var zoom = 1.03;
    var panX = 0.0;
    var panY = 0.0;

    switch (timing.scene.camera) {
      case MovieCameraMove.still:
        zoom = 1.03;
        break;
      case MovieCameraMove.zoomIn:
        zoom = 1.0 + 0.10 * progress;
        break;
      case MovieCameraMove.zoomOut:
        zoom = 1.10 - 0.10 * progress;
        break;
      case MovieCameraMove.panLeft:
        zoom = 1.08;
        panX = 0.035 - 0.07 * progress;
        break;
      case MovieCameraMove.panRight:
        zoom = 1.08;
        panX = -0.035 + 0.07 * progress;
        break;
      case MovieCameraMove.drift:
        zoom = 1.05 + 0.02 * math.sin(progress * math.pi);
        panX = 0.02 * math.sin(progress * math.pi * 1.4);
        panY = 0.012 * math.cos(progress * math.pi);
        break;
    }

    // Cover fit: never stretch a landscape scene into a different aspect.
    final cover = math.max(
      size.width / image.width,
      size.height / image.height,
    );
    final drawWidth = image.width * cover * zoom;
    final drawHeight = image.height * cover * zoom;

    final left = (size.width - drawWidth) / 2 + panX * size.width;
    final top = (size.height - drawHeight) / 2 + panY * size.height;

    canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      Rect.fromLTWH(left, top, drawWidth, drawHeight),
      Paint()..filterQuality = FilterQuality.medium,
    );

    // Cinematic vignette: keeps subtitles readable over a bright sky.
    final vignette = ui.Gradient.radial(
      Offset(size.width / 2, size.height * 0.45),
      size.width * 0.72,
      const [Color(0x00000000), Color(0x55000000)],
      const [0.55, 1.0],
    );
    canvas.drawRect(
      Offset.zero & size,
      Paint()..shader = vignette,
    );
  }

  void _paintPlaceholderBackground(
    Canvas canvas,
    Size size,
    SceneTiming timing,
  ) {
    final rect = Offset.zero & size;
    canvas.drawRect(
      rect,
      Paint()
        ..shader = ui.Gradient.linear(
          Offset.zero,
          Offset(size.width, size.height),
          const [Color(0xFF2A2340), Color(0xFF12121A)],
        ),
    );

    final painter = _text(
      key: 'placeholder-${timing.scene.index}-${size.width}',
      text: timing.scene.title,
      maxWidth: size.width * 0.8,
      style: TextStyle(
        color: Colors.white.withValues(alpha: 0.7),
        fontSize: size.height * 0.05,
        fontWeight: FontWeight.w600,
      ),
      align: TextAlign.center,
    );

    painter.paint(
      canvas,
      Offset(
        (size.width - painter.width) / 2,
        (size.height - painter.height) / 2,
      ),
    );
  }

  // -------------------------------------------------------------------
  // Characters
  // -------------------------------------------------------------------

  // Kept for reference only: the scene picture already shows the characters,
  // so this overlay is no longer drawn.
  // ignore: unused_element
  void _paintCharacters(
    Canvas canvas,
    Size size,
    SceneTiming timing,
    int localMs,
    double progress,
  ) {
    final scene = timing.scene;
    if (scene.characters.isEmpty) return;

    final activeLine = _activeLine(scene, localMs);

    // Back to front, so a foreground character overlaps a background one.
    final ordered = [...scene.characters]
      ..sort((a, b) => a.slot.drawOrder.compareTo(b.slot.drawOrder));

    for (final character in ordered) {
      final image = characters[character.characterId];
      if (image == null) continue;

      final speaking = activeLine?.characterId == character.characterId;
      final expression = speaking
          ? activeLine!.expression
          : character.expression;

      final profile = profiles[character.characterId] ??
          CharacterMotionProfile.human;

      final mouthEnergy =
          speaking ? _lineEnergy(activeLine!, localMs) : 0.0;

      final pose = _sampledPose(
        timeMs: timing.startMs + localMs,
        profile: profile,
        status: speaking
            ? CharacterCallStatus.speaking
            : CharacterCallStatus.listening,
        emotion: CharacterAnimationMath.emotionOffsets(expression.emotion)
            .scaled(expression.intensity),
        mouthEnergy: mouthEnergy,
        sceneIndex: scene.index,
      );

      final gesture = expression.gesture;
      final gesturePose = gesture.isNone
          ? CharacterAnimationPose.rest
          : CharacterAnimationMath.gesturePose(
              gesture: gesture,
              // A gesture plays once, across the first two thirds of the scene,
              // then settles. Tying it to the whole scene keeps it visible.
              progress: (progress * 1.5).clamp(0.0, 1.0),
              profile: profile,
            );

      final combined = pose + gesturePose;

      final depthScale = 1 - character.slot.depth * 0.22;
      final height = size.height * 0.78 * character.scale * depthScale;
      final width = height * image.width / image.height;

      final anchorX =
          size.width * character.slot.x + combined.dx * size.width;
      // Portrait bottoms sit just below the frame, so a character reads as
      // standing in the scene rather than floating in it.
      final anchorY = size.height * 1.06 + combined.dy * size.height;

      // Grounding shadow.
      canvas.drawOval(
        Rect.fromCenter(
          center: Offset(anchorX, anchorY - height * 0.02),
          width: width * 0.55,
          height: size.height * 0.035,
        ),
        Paint()
          ..color = const Color(0x44000000)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 18),
      );

      canvas.save();
      canvas.translate(anchorX, anchorY);
      canvas.rotate(combined.rotation);
      canvas.scale(combined.scaleX, combined.scaleY);

      final destination = Rect.fromLTWH(-width / 2, -height, width, height);

      canvas.drawImageRect(
        image,
        Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
        destination,
        Paint()..filterQuality = FilterQuality.medium,
      );

      // Mouth shading: the same cue the call screen uses while a character is
      // talking. It is a shaded ellipse, not lip-sync, and it is the reason a
      // still portrait reads as speaking.
      final shade = CharacterAnimationMath.mouthShade(
        energy: mouthEnergy,
        expression: expression,
        profile: profile,
      );

      if (shade > 0.01) {
        final mouthCenter = Offset(
          destination.center.dx + width * 0.02,
          destination.top + height * profile.mouthCenterY,
        );
        final mouthRect = Rect.fromCenter(
          center: mouthCenter,
          width: width * profile.mouthWidth,
          height: height * profile.mouthHeight * (0.6 + mouthEnergy * 0.9),
        );

        canvas.drawOval(
          mouthRect,
          Paint()
            ..shader = ui.Gradient.radial(
              mouthRect.center,
              mouthRect.width * 0.62,
              [
                const Color(0xFF2A1414).withValues(alpha: 0.72 * shade),
                const Color(0xFF2A1414).withValues(alpha: 0.0),
              ],
            )
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
        );
      }

      canvas.restore();
    }
  }

  MovieDialogueLine? _activeLine(MovieScene scene, int localMs) {
    for (final line in scene.dialogue) {
      if (localMs >= line.startMs && localMs < line.startMs + line.durationMs) {
        return line;
      }
    }
    return null;
  }

  // ignore: unused_element
  double _lineEnergy(MovieDialogueLine line, int localMs) {
    if (line.durationMs <= 0) return 0;
    final progress = (localMs - line.startMs) / line.durationMs;
    return SpeechEnergyTracker.envelope(
      progress: progress.clamp(0.0, 1.0),
      syllables: SpeechEnergyTracker.syllableCount(line.text),
    );
  }

  /// Pose at [timeMs], sampled at [poseSamplesPerSecond] and interpolated.
  ///
  /// Evaluated on a continuous movie clock rather than a per-scene clock, so a
  /// scene boundary does not reset the breathing phase and cause a visible jump.
  // ignore: unused_element
  CharacterAnimationPose _sampledPose({
    required int timeMs,
    required CharacterMotionProfile profile,
    required CharacterCallStatus status,
    required CharacterEmotionOffsets emotion,
    required double mouthEnergy,
    required int sceneIndex,
  }) {
    final samplesPerSecond = poseSamplesPerSecond <= 0 ? 12 : poseSamplesPerSecond;
    final periodMs = 1000 / samplesPerSecond;

    final position = timeMs / periodMs;
    final index = position.floor();
    final fraction = position - index;

    CharacterAnimationPose at(int sampleIndex) {
      final sampleMs = sampleIndex * periodMs;
      return CharacterAnimationMath.pose(
        time: sampleMs / 1000 + sceneIndex * 3.7,
        profile: profile,
        status: status,
        emotion: emotion,
        mouthEnergy: mouthEnergy,
      );
    }

    if (fraction == 0) return at(index);
    return CharacterAnimationPose.lerp(at(index), at(index + 1), fraction);
  }

  // -------------------------------------------------------------------
  // Subtitles
  // -------------------------------------------------------------------

  void _paintSubtitles(
    Canvas canvas,
    Size size,
    SceneTiming timing,
    int localMs,
    double progress,
  ) {
    final line = _activeLine(timing.scene, localMs);
    if (line == null || line.text.trim().isEmpty) return;

    final fontSize = size.height * 0.042 * subtitleScale;
    final maxWidth = size.width * 0.82;

    final painter = _text(
      key: 'sub-${line.text.hashCode}-${size.width}-$fontSize',
      text: line.text,
      maxWidth: maxWidth,
      style: TextStyle(
        color: Colors.white,
        fontSize: fontSize,
        height: 1.28,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.1,
        shadows: const [
          Shadow(color: Color(0xCC000000), offset: Offset(0, 2), blurRadius: 8),
        ],
      ),
      align: TextAlign.center,
    );

    final padding = EdgeInsets.symmetric(
      horizontal: size.width * 0.035,
      vertical: size.height * 0.018,
    );

    final boxWidth = math.min(painter.width + padding.horizontal, size.width * 0.9);
    final boxHeight = painter.height + padding.vertical;

    final center = Offset(
      size.width / 2,
      size.height - size.height * 0.085 - boxHeight / 2,
    );

    final rect = Rect.fromCenter(
      center: center,
      width: boxWidth,
      height: boxHeight,
    );

    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, Radius.circular(size.height * 0.014)),
      Paint()..color = const Color(0x99000000),
    );

    painter.paint(
      canvas,
      Offset(center.dx - painter.width / 2, center.dy - painter.height / 2),
    );

    // Speaker chip: makes multiple characters in one scene readable without
    // colour-coding portraits.
    final name = line.characterName.trim();
    if (name.isNotEmpty) {
      final namePainter = _text(
        key: 'name-$name-${size.width}-$fontSize',
        text: name.toUpperCase(),
        maxWidth: size.width * 0.5,
        style: TextStyle(
          color: Colors.white.withValues(alpha: 0.75),
          fontSize: fontSize * 0.58,
          fontWeight: FontWeight.w700,
          letterSpacing: 1.4,
        ),
        align: TextAlign.left,
      );

      namePainter.paint(
        canvas,
        Offset(
          size.width / 2 - namePainter.width / 2,
          rect.top - namePainter.height - size.height * 0.008,
        ),
      );
    }

    // A soft bottom gradient behind the subtitle band.
    final gradient = ui.Gradient.linear(
      Offset(0, size.height * 0.7),
      Offset(0, size.height),
      const [Color(0x00000000), Color(0x66000000)],
    );

    canvas.drawRect(
      Rect.fromLTWH(0, size.height * 0.7, size.width, size.height * 0.3),
      Paint()..shader = gradient,
    );
  }

  TextPainter _text({
    required String key,
    required String text,
    required double maxWidth,
    required TextStyle style,
    TextAlign align = TextAlign.center,
  }) {
    final cached = _subtitleCache[key];
    if (cached != null && cached.width <= maxWidth + 1) return cached;

    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textAlign: align,
      textDirection: TextDirection.ltr,
      maxLines: 4,
      ellipsis: '…',
    )..layout(maxWidth: maxWidth);

    // Bounded: a long movie has a few dozen distinct subtitle strings, and the
    // cache is what keeps text layout out of the per-frame cost.
    if (_subtitleCache.length > 120) _subtitleCache.clear();
    _subtitleCache[key] = painter;
    return painter;
  }

  void dispose() {
    _subtitleCache.clear();
  }
}
