import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:yoked_in/ai/characters/calls/character_animation_math.dart';
import 'package:yoked_in/ai/characters/calls/character_call_controller.dart';
import 'package:yoked_in/ai/characters/expression/character_expression.dart';
import 'package:yoked_in/ai/characters/expression/character_motion_profile.dart';

CharacterAnimationPose idlePose({
  double time = 0,
  CharacterCallStatus status = CharacterCallStatus.listening,
  CharacterEmotion emotion = CharacterEmotion.neutral,
  double intensity = 0.5,
  double mouthEnergy = 0,
  CharacterMotionProfile profile = CharacterMotionProfile.human,
  bool breathing = true,
  bool headMotion = true,
}) {
  return CharacterAnimationMath.pose(
    time: time,
    profile: profile,
    status: status,
    emotion: CharacterAnimationMath.emotionOffsets(emotion).scaled(intensity),
    mouthEnergy: mouthEnergy,
    breathing: breathing,
    headMotion: headMotion,
  );
}

void main() {
  group('motion profiles', () {
    test('each stored category maps to a body plan', () {
      expect(CharacterMotionFamily.fromCategory('animal'),
          CharacterMotionFamily.animal);
      expect(CharacterMotionFamily.fromCategory('MYTHICAL'),
          CharacterMotionFamily.mythical);
      expect(CharacterMotionFamily.fromCategory('legendary'),
          CharacterMotionFamily.legendary);
      expect(CharacterMotionFamily.fromCategory('fantasy'),
          CharacterMotionFamily.fantasy);
      expect(CharacterMotionFamily.fromCategory('object'),
          CharacterMotionFamily.object);
    });

    test('unknown or empty categories animate as a person', () {
      expect(
          CharacterMotionFamily.fromCategory(''), CharacterMotionFamily.human);
      expect(CharacterMotionFamily.fromCategory('kryptonian'),
          CharacterMotionFamily.human);
      expect(CharacterMotionProfile.forCategory('kryptonian').family,
          CharacterMotionFamily.human);
    });

    test('presets differ in the ways that matter', () {
      final human = CharacterMotionProfile.forCategory('human');
      final animal = CharacterMotionProfile.forCategory('animal');
      final legendary = CharacterMotionProfile.forCategory('legendary');

      // Muzzles sit lower than human mouths; legendary breathing is slower.
      expect(animal.mouthCenterY, greaterThan(human.mouthCenterY));
      expect(animal.breathPeriod, lessThan(human.breathPeriod));
      expect(legendary.breathPeriod, greaterThan(human.breathPeriod));
      expect(legendary.gestureScale, greaterThan(human.gestureScale));
    });
  });

  group('emotion offsets', () {
    test('intensity scales the bend without inventing motion', () {
      final offsets = CharacterAnimationMath.emotionOffsets(
        CharacterEmotion.sad,
      );

      final zero = offsets.scaled(0);
      expect(zero.dy, 0);
      expect(zero.rotation, 0);
      expect(zero.scale, 1);

      final half = offsets.scaled(0.5);
      expect(half.dy, closeTo(offsets.dy * 0.5, 1e-9));
      expect(half.scale, closeTo(1 + (offsets.scale - 1) * 0.5, 1e-9));
    });

    test('sad droops and tilts down; excited lifts and grows', () {
      final sad = CharacterAnimationMath.emotionOffsets(CharacterEmotion.sad);
      final excited =
          CharacterAnimationMath.emotionOffsets(CharacterEmotion.excited);

      expect(sad.dy, greaterThan(0));
      expect(sad.rotation, lessThan(0));
      expect(sad.scale, lessThan(1));

      expect(excited.dy, lessThan(0));
      expect(excited.scale, greaterThan(1));
      expect(excited.breath, greaterThan(1));
    });

    test('neutral adds nothing', () {
      final neutral =
          CharacterAnimationMath.emotionOffsets(CharacterEmotion.neutral);
      expect(neutral.dy, 0);
      expect(neutral.rotation, 0);
      expect(neutral.scale, 1);
      expect(neutral.breath, 1);
    });

    test('transitions interpolate between two emotions', () {
      final happy =
          CharacterAnimationMath.emotionOffsets(CharacterEmotion.happy);
      final sad = CharacterAnimationMath.emotionOffsets(CharacterEmotion.sad);

      final start = CharacterEmotionOffsets.lerp(happy, sad, 0);
      final end = CharacterEmotionOffsets.lerp(happy, sad, 1);
      final middle = CharacterEmotionOffsets.lerp(happy, sad, 0.5);

      expect(start.dy, happy.dy);
      expect(end.dy, sad.dy);
      expect(middle.dy, closeTo((happy.dy + sad.dy) / 2, 1e-9));

      // Clamped outside 0..1, so a late frame cannot overshoot.
      expect(CharacterEmotionOffsets.lerp(happy, sad, 2).dy, sad.dy);
      expect(CharacterEmotionOffsets.lerp(happy, sad, -1).dy, happy.dy);
    });
  });

  group('idle performance', () {
    test('breathing changes the vertical scale over time', () {
      final start = idlePose(time: 0);
      final quarter = idlePose(
          time: CharacterMotionProfile.human.breathPeriod.inMilliseconds /
              1000 /
              4);

      // At time zero the breathing term is zero, so only the status beat shows.
      expect(quarter.scaleY, greaterThan(start.scaleY));
      // Volume is roughly preserved: growing taller narrows the portrait.
      expect(quarter.scaleX, lessThan(start.scaleX));
    });

    test('breathing and head motion can each be disabled', () {
      final still = idlePose(
        time: 2.2,
        breathing: false,
        headMotion: false,
        status: CharacterCallStatus.connecting,
      );

      expect(still.dx, 0);
      expect(still.rotation, 0);
      expect(still.scaleY, closeTo(0.992, 1e-9));
    });

    test('head motion produces drift and tilt', () {
      final swaying = idlePose(time: 1.3);
      final still = idlePose(time: 1.3, headMotion: false);

      expect(swaying.dx, isNot(closeTo(still.dx, 1e-9)));
      expect(swaying.rotation, isNot(closeTo(still.rotation, 1e-9)));
    });
  });

  group('status transitions', () {
    test('listening leans in', () {
      final listening = idlePose(status: CharacterCallStatus.listening);
      final thinking = idlePose(status: CharacterCallStatus.thinking);

      expect(listening.scaleY, greaterThan(thinking.scaleY));
      expect(listening.dy, lessThan(thinking.dy));
    });

    test('thinking tilts back and forth over time', () {
      final first = idlePose(time: 0, status: CharacterCallStatus.thinking);
      final later = idlePose(time: 0.9, status: CharacterCallStatus.thinking);

      expect(first.rotation, isNot(closeTo(later.rotation, 1e-9)));
    });

    test('speaking lifts more as mouth energy rises', () {
      final quiet = idlePose(
        status: CharacterCallStatus.speaking,
        mouthEnergy: 0,
      );
      final loud = idlePose(
        status: CharacterCallStatus.speaking,
        mouthEnergy: 1,
      );

      expect(loud.dy, lessThan(quiet.dy));
      expect(loud.scaleY, greaterThan(quiet.scaleY));
    });

    test('ended and connecting settle smaller than listening', () {
      final listening = idlePose(status: CharacterCallStatus.listening);
      final connecting = idlePose(status: CharacterCallStatus.connecting);
      final ended = idlePose(status: CharacterCallStatus.ended);

      expect(connecting.scaleX, lessThan(listening.scaleX));
      expect(ended.scaleX, lessThan(listening.scaleX));
    });
  });

  group('gesture beats', () {
    test('every gesture starts and ends exactly at rest', () {
      for (final gesture in CharacterGesture.values) {
        for (final progress in [0.0, 1.0]) {
          final pose = CharacterAnimationMath.gesturePose(
            gesture: gesture,
            progress: progress,
            profile: CharacterMotionProfile.human,
          );

          expect(pose.dx, closeTo(0, 1e-9), reason: '$gesture @ $progress');
          expect(pose.dy, closeTo(0, 1e-9), reason: '$gesture @ $progress');
          expect(pose.rotation, closeTo(0, 1e-9),
              reason: '$gesture @ $progress');
          expect(pose.scaleX, closeTo(1, 1e-9), reason: '$gesture @ $progress');
          expect(pose.scaleY, closeTo(1, 1e-9), reason: '$gesture @ $progress');
        }
      }
    });

    test('none is always rest', () {
      final pose = CharacterAnimationMath.gesturePose(
        gesture: CharacterGesture.none,
        progress: 0.5,
        profile: CharacterMotionProfile.human,
      );

      expect(pose.dx, 0);
      expect(pose.dy, 0);
      expect(pose.rotation, 0);
      expect(pose.scaleX, 1);
      expect(pose.scaleY, 1);
    });

    test('a wave rotates and a laugh bounces', () {
      final wave = CharacterAnimationMath.gesturePose(
        gesture: CharacterGesture.wave,
        progress: 0.125,
        profile: CharacterMotionProfile.human,
      );
      final laugh = CharacterAnimationMath.gesturePose(
        gesture: CharacterGesture.laugh,
        progress: 0.25,
        profile: CharacterMotionProfile.human,
      );

      expect(wave.rotation.abs(), greaterThan(0));
      expect(laugh.dy, lessThan(0));
      expect(laugh.scaleY, greaterThan(1));
    });

    test('a bigger character moves bigger', () {
      final small = CharacterAnimationMath.gesturePose(
        gesture: CharacterGesture.leanIn,
        progress: 0.5,
        profile: CharacterMotionProfile.human,
      );
      final large = CharacterAnimationMath.gesturePose(
        gesture: CharacterGesture.leanIn,
        progress: 0.5,
        profile: CharacterMotionProfile.legendary,
      );

      expect(large.dy.abs(), greaterThan(small.dy.abs()));
    });
  });

  group('mouth shading', () {
    test('opens with speech energy and stays bounded', () {
      const expression = CharacterExpression(
        emotion: CharacterEmotion.happy,
        intensity: 0.8,
      );

      final closed = CharacterAnimationMath.mouthShade(
        energy: 0,
        expression: expression,
        profile: CharacterMotionProfile.human,
      );
      final open = CharacterAnimationMath.mouthShade(
        energy: 1,
        expression: expression,
        profile: CharacterMotionProfile.human,
      );

      expect(closed, greaterThan(0));
      expect(open, greaterThan(closed));
      expect(open, lessThanOrEqualTo(1));
    });

    test('an object character shades less than a human', () {
      const expression = CharacterExpression();
      final human = CharacterAnimationMath.mouthShade(
        energy: 1,
        expression: expression,
        profile: CharacterMotionProfile.human,
      );
      final object = CharacterAnimationMath.mouthShade(
        energy: 1,
        expression: expression,
        profile: CharacterMotionProfile.object,
      );

      expect(object, lessThan(human));
    });
  });

  group('numerical safety', () {
    test('very large times stay finite', () {
      final pose = idlePose(time: 86400 * 30);
      expect(pose.dx.isFinite, isTrue);
      expect(pose.rotation.isFinite, isTrue);
      expect(pose.scaleX.isFinite, isTrue);
    });

    test('no pose leaves the portrait upside down or invisible', () {
      for (var step = 0; step <= 24; step += 1) {
        final pose = idlePose(
          time: step * 0.37,
          status: CharacterCallStatus.values[step % 5],
          emotion:
              CharacterEmotion.values[step % CharacterEmotion.values.length],
          mouthEnergy: (step % 4) / 3,
        );

        expect(pose.scaleX, greaterThan(0.9));
        expect(pose.scaleX, lessThan(1.1));
        expect(pose.rotation.abs(), lessThan(math.pi / 8));
      }
    });
  });
}
