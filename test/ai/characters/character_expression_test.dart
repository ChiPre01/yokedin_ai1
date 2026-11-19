import 'package:flutter_test/flutter_test.dart';
import 'package:yoked_in/ai/characters/chat/character_chat_model.dart';
import 'package:yoked_in/ai/characters/expression/character_expression.dart';
import 'package:yoked_in/ai/characters/expression/character_reply.dart';

void main() {
  group('emotion parsing', () {
    test('canonical ids round-trip', () {
      for (final emotion in CharacterEmotion.values) {
        expect(CharacterEmotion.fromId(emotion.id), emotion);
      }
    });

    test('case, spacing and hyphens are tolerated', () {
      expect(CharacterEmotion.fromId(' Happy '), CharacterEmotion.happy);
      expect(CharacterEmotion.fromId('LOOK-AWAY'), CharacterEmotion.neutral);
      expect(CharacterEmotion.fromId(' Worried '), CharacterEmotion.concerned);
    });

    test('aliases map onto canonical emotions', () {
      expect(CharacterEmotion.fromId('joyful'), CharacterEmotion.happy);
      expect(CharacterEmotion.fromId('worried'), CharacterEmotion.concerned);
      expect(CharacterEmotion.fromId('furious'), CharacterEmotion.angry);
    });

    test('unknown, empty and null values fall back to neutral', () {
      expect(CharacterEmotion.fromId('smouldering'), CharacterEmotion.neutral);
      expect(CharacterEmotion.fromId(''), CharacterEmotion.neutral);
      expect(CharacterEmotion.fromId(null), CharacterEmotion.neutral);
      expect(CharacterEmotion.fromId(42), CharacterEmotion.neutral);
    });
  });

  group('gesture parsing', () {
    test('canonical ids round-trip', () {
      for (final gesture in CharacterGesture.values) {
        expect(CharacterGesture.fromId(gesture.id), gesture);
      }
    });

    test('aliases and casing are tolerated', () {
      expect(CharacterGesture.fromId('Waving'), CharacterGesture.wave);
      expect(
          CharacterGesture.fromId('shakes head'), CharacterGesture.shakeHead);
      expect(CharacterGesture.fromId('leans-in'), CharacterGesture.leanIn);
    });

    test('unknown and missing values fall back to none', () {
      expect(CharacterGesture.fromId('cartwheel'), CharacterGesture.none);
      expect(CharacterGesture.fromId(null), CharacterGesture.none);
    });
  });

  group('intensity clamping', () {
    test('numeric values are clamped to 0..1', () {
      expect(CharacterExpression.clampIntensity(-3), 0);
      expect(CharacterExpression.clampIntensity(0.35), 0.35);
      expect(CharacterExpression.clampIntensity(7), 1);
      expect(CharacterExpression.clampIntensity(1.5), 1);
    });

    test('numeric strings are accepted', () {
      expect(CharacterExpression.clampIntensity('0.7'), 0.7);
      expect(CharacterExpression.clampIntensity(' 2 '), 1);
    });

    test('missing, non-numeric and NaN fall back to the neutral default', () {
      expect(
        CharacterExpression.clampIntensity(null),
        CharacterExpression.defaultIntensity,
      );
      expect(
        CharacterExpression.clampIntensity('very'),
        CharacterExpression.defaultIntensity,
      );
      expect(
        CharacterExpression.clampIntensity(double.nan),
        CharacterExpression.defaultIntensity,
      );
    });

    test('infinities clamp to the nearest bound', () {
      expect(CharacterExpression.clampIntensity(double.infinity), 1);
      expect(CharacterExpression.clampIntensity(double.negativeInfinity), 0);
    });
  });

  group('CharacterExpression', () {
    test('neutral is emotion-free, gesture-free and quiet', () {
      expect(CharacterExpression.neutral.emotion, CharacterEmotion.neutral);
      expect(CharacterExpression.neutral.gesture, CharacterGesture.none);
      expect(CharacterExpression.neutral.isNeutral, isTrue);
    });

    test('parses the Worker reply fields', () {
      final expression = CharacterExpression.fromJson({
        'emotion': 'amused',
        'action': 'laugh',
        'intensity': 0.9,
      });

      expect(expression.emotion, CharacterEmotion.amused);
      expect(expression.gesture, CharacterGesture.laugh);
      expect(expression.intensity, 0.9);
    });

    test('accepts alternate keys and ignores unknown ones', () {
      final expression = CharacterExpression.fromJson({
        'mood': 'shy',
        'gesture': 'look_away',
        'intensity': 0.4,
        'speech': 'ignored',
      });

      expect(expression.emotion, CharacterEmotion.shy);
      expect(expression.gesture, CharacterGesture.lookAway);
    });

    test('an empty or missing map is neutral', () {
      expect(CharacterExpression.fromJson(null), CharacterExpression.neutral);
      expect(
        CharacterExpression.fromJson(const {}),
        CharacterExpression.neutral,
      );
    });

    test('toMap writes the persisted field names', () {
      const expression = CharacterExpression(
        emotion: CharacterEmotion.proud,
        gesture: CharacterGesture.nod,
        intensity: 0.25,
      );

      expect(expression.toMap(), {
        'emotion': 'proud',
        'action': 'nod',
        'intensity': 0.25,
      });
    });

    test('copyWith re-clamps intensity', () {
      const expression = CharacterExpression();
      expect(expression.copyWith(intensity: 4).intensity, 1);
      expect(expression.copyWith(intensity: 0.2).emotion,
          CharacterEmotion.neutral);
    });
  });

  group('CharacterReply parsing', () {
    test('reads all five fields', () {
      final reply = CharacterReply.tryParse({
        'provider': 'groq',
        'reply': '  *laughs* You made it!  ',
        'speech': 'You made it!',
        'emotion': 'amused',
        'action': 'laugh',
        'intensity': 0.8,
        'structured': true,
      });

      expect(reply, isNotNull);
      expect(reply!.reply, '*laughs* You made it!');
      expect(reply.speech, 'You made it!');
      expect(reply.hasDistinctSpeech, isTrue);
      expect(reply.expression.emotion, CharacterEmotion.amused);
      expect(reply.expression.gesture, CharacterGesture.laugh);
      expect(reply.expression.intensity, 0.8);
    });

    test('a pre-expression Worker reply still works', () {
      final reply = CharacterReply.tryParse({
        'provider': 'groq',
        'reply': 'Of course, tell me more.',
      });

      expect(reply, isNotNull);
      expect(reply!.reply, 'Of course, tell me more.');
      expect(reply.speech, reply.reply);
      expect(reply.hasDistinctSpeech, isFalse);
      expect(reply.expression, CharacterExpression.neutral);
    });

    test('an empty or missing speech falls back to the written reply', () {
      final blank = CharacterReply(reply: 'Hello.', speech: '   ');
      expect(blank.speech, 'Hello.');

      final missing = CharacterReply(reply: 'Hello.');
      expect(missing.speech, 'Hello.');
    });

    test('a reply with no text at all is rejected', () {
      expect(CharacterReply.tryParse({'reply': '   '}), isNull);
      expect(CharacterReply.tryParse(const {'provider': 'groq'}), isNull);
    });

    test('unknown expression values degrade instead of failing', () {
      final reply = CharacterReply.tryParse({
        'reply': 'Hmm.',
        'emotion': 'existential',
        'action': 'backflip',
        'intensity': 'lots',
      });

      expect(reply!.expression.emotion, CharacterEmotion.neutral);
      expect(reply.expression.gesture, CharacterGesture.none);
      expect(
        reply.expression.intensity,
        CharacterExpression.defaultIntensity,
      );
    });
  });

  group('expression persistence', () {
    test('a stored message keeps its expression', () {
      final message = CharacterChatMessage.fromData('m1', {
        'role': 'character',
        'text': 'Good to see you.',
        'emotion': 'happy',
        'action': 'wave',
        'intensity': 0.65,
      });

      expect(message.isUser, isFalse);
      expect(message.expression.emotion, CharacterEmotion.happy);
      expect(message.expression.gesture, CharacterGesture.wave);
      expect(message.expression.intensity, 0.65);
    });

    test('messages written before the expression fields read as neutral', () {
      final message = CharacterChatMessage.fromData('m2', {
        'role': 'character',
        'text': 'An older message.',
      });

      expect(message.expression, CharacterExpression.neutral);
      expect(message.text, 'An older message.');
    });

    test('user messages serialise without expression fields', () {
      final user = CharacterChatMessage.fromData('m3', {
        'role': 'user',
        'text': 'Hi',
      });

      expect(user.isUser, isTrue);
      expect(user.expression, CharacterExpression.neutral);
      expect(user.toPromptTurn(), {'role': 'user', 'text': 'Hi'});
    });
  });
}
