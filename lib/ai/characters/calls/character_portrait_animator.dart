import 'package:flutter/material.dart';
import 'package:yoked_in/ai/characters/calls/character_animation_math.dart';
import 'package:yoked_in/ai/characters/calls/character_call_controller.dart';
import 'package:yoked_in/ai/characters/calls/speech_energy_tracker.dart';
import 'package:yoked_in/ai/characters/expression/character_expression.dart';
import 'package:yoked_in/ai/characters/expression/character_motion_profile.dart';

/// Independent switches for the procedural portrait animation.
///
/// Every effect can be turned off on its own: the mouth shading is
/// experimental (it is a shading cue, not lip-sync), and head motion can be
/// uncomfortable for some users. Turning any of these off leaves the rest of
/// the call untouched.
class CharacterAnimationSettings {
  CharacterAnimationSettings._();

  /// Experimental speaking shade over the mouth area. Off is a valid choice.
  static bool mouthShadingEnabled = true;

  /// Drift and tilt of the whole portrait.
  static bool headMotionEnabled = true;

  /// One-shot beats such as a nod, wave or shrug.
  static bool gesturesEnabled = true;

  /// Breathing squash of the whole portrait.
  static bool idleBreathingEnabled = true;
}

/// Tier A procedural animation around a still portrait.
///
/// This wraps whatever renders the character (a circular call avatar, or a
/// full-screen backdrop) and applies:
///
/// * idle breathing and a slow drift, shaped by the character's category,
/// * a listening lean, a thinking tilt and a speaking bob,
/// * an emotion posture that cross-fades when the emotion changes,
/// * a one-shot gesture beat from the reply's action,
/// * an experimental mouth shading driven by [speechEnergy].
///
/// It never touches audio, the microphone, the camera or call state; it only
/// draws. Nothing here is real lip-sync: there are no face landmarks, so the
/// mouth shade follows speech *energy*, which can be disabled entirely via
/// [CharacterAnimationSettings.mouthShadingEnabled].
class CharacterPortraitAnimator extends StatefulWidget {
  const CharacterPortraitAnimator({
    super.key,
    required this.child,
    this.status = CharacterCallStatus.listening,
    this.expression = CharacterExpression.neutral,
    this.category = '',
    this.speechEnergy,
    this.clipToCircle = false,
    this.mouthShadingEnabled,
    this.headMotionEnabled,
    this.gesturesEnabled,
    this.idleBreathingEnabled,
    this.alignment = Alignment.center,
    this.size,
  });

  /// The portrait to animate. The animator sizes itself to this child.
  final Widget child;

  final CharacterCallStatus status;
  final CharacterExpression expression;

  /// `AiCharacter.category`; selects the motion profile (human, animal, …).
  final String category;

  /// Sampled once per frame while speaking. Null means no mouth motion.
  final SpeechEnergyTracker? speechEnergy;

  /// Clip the animated portrait and mouth shade to a circle (call avatars).
  final bool clipToCircle;

  /// Overrides for the global switches; null follows [CharacterAnimationSettings].
  final bool? mouthShadingEnabled;
  final bool? headMotionEnabled;
  final bool? gesturesEnabled;
  final bool? idleBreathingEnabled;

  final Alignment alignment;

  /// Fixed square edge. Call avatars pass their own size so motion is measured
  /// against the portrait rather than the looser space around it; a full-screen
  /// backdrop leaves this null and fills its constraints.
  final double? size;

  @override
  State<CharacterPortraitAnimator> createState() =>
      _CharacterPortraitAnimatorState();
}

class _CharacterPortraitAnimatorState extends State<CharacterPortraitAnimator>
    with TickerProviderStateMixin {
  /// Drives a rebuild every frame. Its value is only used as a tick; real time
  /// comes from [_clock] so the sine waves never jump when a cycle restarts.
  late final AnimationController _frames;
  late final AnimationController _gesture;
  late final AnimationController _expressionBlend;

  final Stopwatch _clock = Stopwatch();

  late CharacterMotionProfile _profile;
  CharacterEmotionOffsets _previousOffsets = CharacterEmotionOffsets.none;

  @override
  void initState() {
    super.initState();
    _profile = CharacterMotionProfile.forCategory(widget.category);
    _previousOffsets = _offsetsFor(widget.expression);

    _frames = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 1),
    )..repeat();
    _gesture = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 760),
    );
    _expressionBlend = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 420),
      value: 1,
    );

    _clock.start();
  }

  @override
  void didUpdateWidget(covariant CharacterPortraitAnimator oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (oldWidget.category != widget.category) {
      _profile = CharacterMotionProfile.forCategory(widget.category);
    }

    if (oldWidget.expression.emotion != widget.expression.emotion) {
      // Freeze where the previous emotion had the body, then cross-fade to the
      // new one. Blending offsets (not emotions) avoids inventing a half-state.
      _previousOffsets = _offsetsFor(oldWidget.expression);
      _expressionBlend.forward(from: 0);
    }

    if (oldWidget.expression.gesture != widget.expression.gesture &&
        _gesturesEnabled &&
        !widget.expression.gesture.isNone) {
      _gesture.forward(from: 0);
    }
  }

  bool get _mouthEnabled =>
      widget.mouthShadingEnabled ??
      CharacterAnimationSettings.mouthShadingEnabled;

  bool get _headMotionEnabled =>
      widget.headMotionEnabled ?? CharacterAnimationSettings.headMotionEnabled;

  bool get _gesturesEnabled =>
      widget.gesturesEnabled ?? CharacterAnimationSettings.gesturesEnabled;

  bool get _breathingEnabled =>
      widget.idleBreathingEnabled ??
      CharacterAnimationSettings.idleBreathingEnabled;

  CharacterEmotionOffsets _offsetsFor(CharacterExpression expression) {
    return CharacterAnimationMath.emotionOffsets(expression.emotion)
        .scaled(expression.intensity);
  }

  @override
  void dispose() {
    _frames.dispose();
    _gesture.dispose();
    _expressionBlend.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final size = widget.size;
    final animator = LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final height = constraints.maxHeight;
        final measurable =
            width.isFinite && height.isFinite && width > 0 && height > 0;

        return RepaintBoundary(
          child: AnimatedBuilder(
            animation: _frames,
            builder: (context, _) {
              final expression = widget.expression;
              final target = _offsetsFor(expression);
              final blended = CharacterEmotionOffsets.lerp(
                _previousOffsets,
                target,
                Curves.easeInOut.transform(_expressionBlend.value),
              );

              final energy = widget.speechEnergy?.value ?? 0;
              final pose = CharacterAnimationMath.pose(
                time: _clock.elapsedMicroseconds / 1000000,
                profile: _profile,
                status: widget.status,
                emotion: blended,
                mouthEnergy: energy,
                breathing: _breathingEnabled,
                headMotion: _headMotionEnabled,
              );

              // A finished gesture returns exactly to rest, so this can be
              // added unconditionally.
              final gesture = CharacterAnimationMath.gesturePose(
                gesture: _gesturesEnabled
                    ? expression.gesture
                    : CharacterGesture.none,
                progress: _gesture.value,
                profile: _profile,
              );

              final combined = pose + gesture;

              final art = Transform.translate(
                offset: Offset(
                  combined.dx * (measurable ? width : 0),
                  combined.dy * (measurable ? height : 0),
                ),
                child: Transform.rotate(
                  alignment: widget.alignment,
                  angle: combined.rotation,
                  child: Transform.scale(
                    scaleX: combined.scaleX,
                    scaleY: combined.scaleY,
                    child: widget.child,
                  ),
                ),
              );

              final shade = CharacterAnimationMath.mouthShade(
                energy: energy,
                expression: expression,
                profile: _profile,
              );

              final stack = Stack(
                clipBehavior: Clip.none,
                alignment: widget.alignment,
                children: [
                  art,
                  if (_mouthEnabled && measurable)
                    _MouthShade(
                      width: width,
                      height: height,
                      profile: _profile,
                      shade: shade,
                    ),
                ],
              );

              final framed = size == null
                  ? stack
                  : SizedBox(width: size, height: size, child: stack);

              if (widget.clipToCircle) {
                return ClipOval(child: framed);
              }
              return framed;
            },
          ),
        );
      },
    );

    if (size == null) return animator;
    return SizedBox(width: size, height: size, child: animator);
  }
}

/// The experimental mouth shading.
///
/// A soft dark ellipse positioned where a portrait's mouth usually falls. It
/// opens with [SpeechEnergyTracker] energy and closes to a faint line at rest.
/// It is intentionally subtle and completely optional.
class _MouthShade extends StatelessWidget {
  const _MouthShade({
    required this.width,
    required this.height,
    required this.profile,
    required this.shade,
  });

  final double width;
  final double height;
  final CharacterMotionProfile profile;
  final double shade;

  @override
  Widget build(BuildContext context) {
    final mouthWidth = width * profile.mouthWidth;
    final mouthHeight = height * profile.mouthHeight;

    return Positioned(
      left: (width - mouthWidth) / 2,
      top: height * profile.mouthCenterY - mouthHeight / 2,
      width: mouthWidth,
      height: mouthHeight,
      child: IgnorePointer(
        child: Opacity(
          opacity: shade.clamp(0.0, 1.0),
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.all(
                Radius.elliptical(mouthWidth / 2, mouthHeight / 2),
              ),
              gradient: RadialGradient(
                radius: 0.75,
                colors: [
                  Colors.black.withValues(alpha: 0.62),
                  Colors.black.withValues(alpha: 0.30),
                  Colors.black.withValues(alpha: 0),
                ],
                stops: const [0, 0.55, 1],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
