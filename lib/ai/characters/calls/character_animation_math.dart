import 'dart:math' as math;

import 'package:yoked_in/ai/characters/calls/character_call_controller.dart';
import 'package:yoked_in/ai/characters/expression/character_expression.dart';
import 'package:yoked_in/ai/characters/expression/character_motion_profile.dart';

/// A single frame of portrait motion.
///
/// All distances are fractions of the portrait box; the widget multiplies them
/// by its own size. Keeping the maths in plain numbers makes the performance
/// testable without pumping widgets.
class CharacterAnimationPose {
  const CharacterAnimationPose({
    this.dx = 0,
    this.dy = 0,
    this.rotation = 0,
    this.scaleX = 1,
    this.scaleY = 1,
  });

  static const CharacterAnimationPose rest = CharacterAnimationPose();

  final double dx;
  final double dy;
  final double rotation;
  final double scaleX;
  final double scaleY;

  CharacterAnimationPose operator +(CharacterAnimationPose other) {
    return CharacterAnimationPose(
      dx: dx + other.dx,
      dy: dy + other.dy,
      rotation: rotation + other.rotation,
      scaleX: scaleX * other.scaleX,
      scaleY: scaleY * other.scaleY,
    );
  }

  static CharacterAnimationPose lerp(
    CharacterAnimationPose a,
    CharacterAnimationPose b,
    double t,
  ) {
    final clamped = t.clamp(0.0, 1.0);
    return CharacterAnimationPose(
      dx: a.dx + (b.dx - a.dx) * clamped,
      dy: a.dy + (b.dy - a.dy) * clamped,
      rotation: a.rotation + (b.rotation - a.rotation) * clamped,
      scaleX: a.scaleX + (b.scaleX - a.scaleX) * clamped,
      scaleY: a.scaleY + (b.scaleY - a.scaleY) * clamped,
    );
  }

  @override
  String toString() => 'Pose(dx: ${dx.toStringAsFixed(4)}, '
      'dy: ${dy.toStringAsFixed(4)}, '
      'rot: ${rotation.toStringAsFixed(4)}, '
      'scale: ${scaleX.toStringAsFixed(3)}x${scaleY.toStringAsFixed(3)})';
}

/// How an emotion bends the body, before intensity is applied.
///
/// Kept separate from [CharacterExpression] so two expressions can be blended
/// smoothly during a transition without inventing half-emotions.
class CharacterEmotionOffsets {
  const CharacterEmotionOffsets({
    this.dy = 0,
    this.rotation = 0,
    this.scale = 1,
    this.breath = 1,
  });

  static const CharacterEmotionOffsets none = CharacterEmotionOffsets();

  final double dy;
  final double rotation;
  final double scale;
  final double breath;

  static CharacterEmotionOffsets lerp(
    CharacterEmotionOffsets a,
    CharacterEmotionOffsets b,
    double t,
  ) {
    final clamped = t.clamp(0.0, 1.0);
    return CharacterEmotionOffsets(
      dy: a.dy + (b.dy - a.dy) * clamped,
      rotation: a.rotation + (b.rotation - a.rotation) * clamped,
      scale: a.scale + (b.scale - a.scale) * clamped,
      breath: a.breath + (b.breath - a.breath) * clamped,
    );
  }

  /// Scales the bend by a 0..1 intensity.
  CharacterEmotionOffsets scaled(double intensity) {
    final weight = intensity.clamp(0.0, 1.0);
    return CharacterEmotionOffsets(
      dy: dy * weight,
      rotation: rotation * weight,
      scale: 1 + (scale - 1) * weight,
      breath: 1 + (breath - 1) * weight,
    );
  }
}

/// Pure procedural animation for a flat portrait.
///
/// Tier A by design: no face landmarks, no lip-sync. A speaking character gets
/// a bob and a mouth *shade* driven by speech energy, which reads as talking
/// without claiming to match phonemes.
class CharacterAnimationMath {
  CharacterAnimationMath._();

  /// Base motion for an emotion. Deliberately small: a portrait is a still
  /// image, so big motion reveals it as one.
  static CharacterEmotionOffsets emotionOffsets(CharacterEmotion emotion) {
    switch (emotion) {
      case CharacterEmotion.neutral:
        return CharacterEmotionOffsets.none;
      case CharacterEmotion.happy:
        return const CharacterEmotionOffsets(
          dy: -0.004,
          rotation: 0.006,
          scale: 1.006,
          breath: 1.1,
        );
      case CharacterEmotion.amused:
        return const CharacterEmotionOffsets(
          dy: -0.006,
          rotation: 0.012,
          scale: 1.008,
          breath: 1.25,
        );
      case CharacterEmotion.excited:
        return const CharacterEmotionOffsets(
          dy: -0.010,
          rotation: 0.004,
          scale: 1.012,
          breath: 1.5,
        );
      case CharacterEmotion.affectionate:
        return const CharacterEmotionOffsets(
          rotation: 0.010,
          scale: 1.006,
          breath: 1.05,
        );
      case CharacterEmotion.playful:
        return const CharacterEmotionOffsets(
          dy: -0.006,
          rotation: 0.016,
          scale: 1.008,
          breath: 1.3,
        );
      case CharacterEmotion.thoughtful:
        return const CharacterEmotionOffsets(
          dy: 0.002,
          rotation: -0.016,
          scale: 0.998,
          breath: 0.9,
        );
      case CharacterEmotion.proud:
        return const CharacterEmotionOffsets(
          dy: -0.006,
          rotation: -0.004,
          scale: 1.008,
          breath: 1.05,
        );
      case CharacterEmotion.shy:
        return const CharacterEmotionOffsets(
          dy: 0.004,
          rotation: 0.020,
          scale: 0.994,
          breath: 0.95,
        );
      case CharacterEmotion.surprised:
        return const CharacterEmotionOffsets(
          dy: -0.008,
          scale: 1.018,
          breath: 1.35,
        );
      case CharacterEmotion.concerned:
        return const CharacterEmotionOffsets(
          dy: 0.004,
          rotation: -0.010,
          scale: 0.996,
          breath: 0.9,
        );
      case CharacterEmotion.sad:
        return const CharacterEmotionOffsets(
          dy: 0.010,
          rotation: -0.018,
          scale: 0.992,
          breath: 0.72,
        );
      case CharacterEmotion.angry:
        return const CharacterEmotionOffsets(
          dy: -0.004,
          scale: 1.010,
          breath: 1.35,
        );
      case CharacterEmotion.fearful:
        return const CharacterEmotionOffsets(
          dy: 0.006,
          rotation: 0.008,
          scale: 0.996,
          breath: 1.2,
        );
      case CharacterEmotion.tired:
        return const CharacterEmotionOffsets(
          dy: 0.012,
          rotation: -0.012,
          scale: 0.994,
          breath: 0.62,
        );
    }
  }

  /// Continuous idle performance: breathing, drift, head tilt, plus what the
  /// call is currently doing.
  ///
  /// [time] is seconds since the animator started; [mouthEnergy] is 0..1.
  static CharacterAnimationPose pose({
    required double time,
    required CharacterMotionProfile profile,
    required CharacterCallStatus status,
    required CharacterEmotionOffsets emotion,
    double mouthEnergy = 0,
    bool breathing = true,
    bool headMotion = true,
  }) {
    final energy = mouthEnergy.clamp(0.0, 1.0);

    final breathRate = _rate(profile.breathPeriod);
    final swayRate = _rate(profile.swayPeriod);

    // Breathing is a volume-preserving squash: taller and slightly narrower.
    final breath = breathing
        ? math.sin(time * breathRate) * profile.breathAmplitude * emotion.breath
        : 0.0;

    final sway =
        headMotion ? math.sin(time * swayRate) * profile.swayAmplitude : 0.0;
    final bob = headMotion
        ? math.sin(time * swayRate * 0.7 + 1.2) * profile.swayAmplitude * 0.5
        : 0.0;
    final tilt =
        headMotion ? math.sin(time * swayRate * 0.5) * profile.headTilt : 0.0;

    var pose = CharacterAnimationPose(
      dx: sway,
      dy: bob,
      rotation: tilt,
      scaleX: 1 - breath * 0.45,
      scaleY: 1 + breath,
    );

    // Status beats. These are what make a call feel alive even before any
    // emotion arrives.
    switch (status) {
      case CharacterCallStatus.connecting:
        pose += const CharacterAnimationPose(scaleX: 0.992, scaleY: 0.992);
        break;
      case CharacterCallStatus.listening:
        // Lean in a touch while the user talks.
        pose += const CharacterAnimationPose(
          dy: -0.004,
          rotation: 0.006,
          scaleX: 1.008,
          scaleY: 1.008,
        );
        break;
      case CharacterCallStatus.thinking:
        pose += CharacterAnimationPose(
          dy: 0.004,
          rotation: math.sin(time * 0.9) * 0.012,
        );
        break;
      case CharacterCallStatus.speaking:
        // The mouth drives a small bob; slower than the mouth itself so it
        // reads as emphasis rather than a wobble.
        pose += CharacterAnimationPose(
          dy: -energy * 0.012,
          rotation: math.sin(time * 6.5) * 0.004 * energy,
          scaleY: 1 + energy * 0.004,
        );
        break;
      case CharacterCallStatus.ended:
        pose += const CharacterAnimationPose(scaleX: 0.995, scaleY: 0.995);
        break;
    }

    // Emotion bend, applied after the idle motion so it reads as posture.
    return pose +
        CharacterAnimationPose(
          dy: emotion.dy,
          rotation: emotion.rotation,
          scaleX: emotion.scale,
          scaleY: emotion.scale,
        );
  }

  /// One-shot gesture. [progress] is 0..1 over the gesture's own duration; the
  /// envelope returns exactly to rest at both ends so it can blend into idle.
  static CharacterAnimationPose gesturePose({
    required CharacterGesture gesture,
    required double progress,
    required CharacterMotionProfile profile,
  }) {
    if (gesture.isNone) return CharacterAnimationPose.rest;

    final t = progress.clamp(0.0, 1.0);
    // Sine envelope: 0 at the start and end, 1 in the middle.
    final weight = math.sin(math.pi * t);
    final scale = profile.gestureScale * weight;

    switch (gesture) {
      case CharacterGesture.none:
        return CharacterAnimationPose.rest;
      case CharacterGesture.smile:
        return CharacterAnimationPose(
          scaleX: 1 + 0.006 * scale,
          scaleY: 1 + 0.006 * scale,
        );
      case CharacterGesture.laugh:
        return CharacterAnimationPose(
          dy: -0.018 * scale,
          scaleX: 1 + 0.010 * scale,
          scaleY: 1 + 0.014 * scale,
        );
      case CharacterGesture.wave:
        return CharacterAnimationPose(
          rotation: math.sin(t * math.pi * 4) * 0.045 * scale,
        );
      case CharacterGesture.nod:
        return CharacterAnimationPose(
          dy: math.sin(t * math.pi * 2) * 0.008 * scale,
        );
      case CharacterGesture.shakeHead:
        return CharacterAnimationPose(
          rotation: math.sin(t * math.pi * 4) * 0.028 * scale,
        );
      case CharacterGesture.shrug:
        return CharacterAnimationPose(
          dy: -0.010 * scale,
          rotation: 0.008 * scale,
        );
      case CharacterGesture.lookAway:
        return CharacterAnimationPose(
          dx: 0.020 * scale,
          rotation: -0.020 * scale,
        );
      case CharacterGesture.leanIn:
        return CharacterAnimationPose(
          dy: -0.014 * scale,
          scaleX: 1 + 0.014 * scale,
          scaleY: 1 + 0.014 * scale,
        );
      case CharacterGesture.tiltHead:
        return CharacterAnimationPose(rotation: 0.040 * scale);
      case CharacterGesture.sigh:
        return CharacterAnimationPose(
          dy: 0.012 * scale,
          scaleY: 1 - 0.012 * scale,
        );
      case CharacterGesture.wink:
        return CharacterAnimationPose(scaleX: 1 - 0.008 * scale);
      case CharacterGesture.frown:
        return CharacterAnimationPose(
          dy: 0.005 * scale,
          rotation: -0.008 * scale,
        );
      case CharacterGesture.gasp:
        return CharacterAnimationPose(
          dy: -0.006 * scale,
          scaleX: 1 + 0.020 * scale,
          scaleY: 1 + 0.020 * scale,
        );
    }
  }

  /// Opacity of the experimental mouth shading.
  ///
  /// This is a shading cue, not lip-sync: it opens and closes with speech
  /// energy, and can be switched off independently in
  /// `CharacterAnimationSettings`.
  static double mouthShade({
    required double energy,
    required CharacterExpression expression,
    required CharacterMotionProfile profile,
  }) {
    final open = energy.clamp(0.0, 1.0);
    final weight = 0.55 + 0.45 * expression.intensity.clamp(0.0, 1.0);

    // Idle characters keep a very faint closed mouth; speaking ones open.
    final base = 0.18 * weight;
    return (base + open * 0.82 * weight).clamp(0.0, 1.0) *
        profile.mouthOpacity /
        0.42;
  }

  static double _rate(Duration period) {
    final ms = period.inMilliseconds;
    if (ms <= 0) return 0;
    return 2 * math.pi / (ms / 1000);
  }
}
