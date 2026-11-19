import 'package:flutter_test/flutter_test.dart';
import 'package:yoked_in/ai/characters/voice/character_voice_settings.dart';
import 'package:yoked_in/ai/characters/voice/device_voice.dart';
import 'package:yoked_in/ai/characters/voice/voice_resolver.dart';

DeviceVoice voice(String name, String locale, {String? gender}) {
  return DeviceVoice(name: name, locale: locale, gender: gender);
}

ResolvedVoice resolve(
  List<DeviceVoice> available, {
  CharacterVoiceSettings settings = CharacterVoiceSettings.defaults,
  String language = '',
  String role = '',
  DeviceVoice? deviceDefault,
}) {
  return VoiceResolver.resolve(
    settings: settings,
    available: available,
    characterLanguage: language,
    role: role,
    deviceDefault: deviceDefault,
  );
}

void main() {
  group('accent ladder', () {
    test('an exact accent wins', () {
      final result = resolve(
        [
          voice('Samantha', 'en-US', gender: 'female'),
          voice('Chinua', 'en-NG', gender: 'male'),
        ],
        settings: const CharacterVoiceSettings(accentId: 'en-NG'),
      );

      expect(result.kind, VoiceMatchKind.exact);
      expect(result.voice?.name, 'Chinua');
    });

    test('a neighbouring region is used instead of another language', () {
      final result = resolve(
        [
          voice('Daniel', 'en-GB'),
          voice('Monica', 'fr-FR'),
        ],
        settings: const CharacterVoiceSettings(accentId: 'en-NG'),
      );

      expect(result.kind, VoiceMatchKind.relatedRegion);
      expect(result.voice?.name, 'Daniel');
      expect(result.notice, isNotNull);
    });

    test('same language is the last resort before the device default', () {
      final result = resolve(
        [
          voice('Samantha', 'en-US'),
          voice('Monica', 'fr-FR'),
        ],
        settings: const CharacterVoiceSettings(accentId: 'en-NG'),
      );

      expect(result.kind, VoiceMatchKind.sameLanguage);
      expect(result.voice?.name, 'Samantha');
      expect(result.notice, isNotNull);
    });

    test('an unset accent stays unset and is never auto-assigned', () {
      final result = resolve(
        [
          voice('Samantha', 'en-US'),
          voice('Chinua', 'en-NG'),
        ],
      );

      expect(result.kind, VoiceMatchKind.deviceDefault);
      expect(result.notice, isNull);
    });

    test('legacy language is only a runtime hint, not a saved accent', () {
      final result = resolve(
        [voice('Samantha', 'en-US')],
        language: 'English',
      );

      expect(result.kind, VoiceMatchKind.exact);
      expect(result.voice?.name, 'Samantha');
    });
  });

  group('gender safety', () {
    test('an unknown-gender voice is allowed', () {
      final result = resolve(
        [voice('Local', 'en-NG')],
        settings: const CharacterVoiceSettings(
          accentId: 'en-NG',
          genderPreference: VoiceGenderPreference.male,
        ),
      );

      expect(result.kind, VoiceMatchKind.exact);
      expect(result.voice?.name, 'Local');
    });

    test('an opposite-gender voice is rejected when there is an alternative',
        () {
      final result = resolve(
        [
          voice('Chinua', 'en-NG', gender: 'male'),
          voice('Samantha', 'en-US', gender: 'female'),
        ],
        settings: const CharacterVoiceSettings(
          accentId: 'en-NG',
          genderPreference: VoiceGenderPreference.female,
        ),
      );

      expect(result.voice?.gender, 'female');
      expect(result.voice?.name, 'Samantha');
    });

    test('a preferred voice is honoured even when it conflicts', () {
      final result = resolve(
        [
          voice('Samantha', 'en-US', gender: 'female'),
          voice('Chinua', 'en-NG', gender: 'male'),
        ],
        settings: const CharacterVoiceSettings(
          accentId: 'en-NG',
          genderPreference: VoiceGenderPreference.male,
          preferredVoiceName: 'Samantha',
        ),
      );

      expect(result.kind, VoiceMatchKind.preferredVoice);
      expect(result.voice?.name, 'Samantha');
      expect(result.notice, isNotNull);
    });

    test('a missing preferred voice falls back and says so', () {
      final result = resolve(
        [voice('Chinua', 'en-NG')],
        settings: const CharacterVoiceSettings(
          accentId: 'en-NG',
          preferredVoiceName: 'Samantha',
        ),
      );

      expect(result.kind, VoiceMatchKind.exact);
      expect(result.voice?.name, 'Chinua');
      expect(result.notice, contains('not installed'));
    });
  });

  group('device fallbacks', () {
    test('no installed voices uses the device default and explains it', () {
      final result = resolve(
        const [],
        deviceDefault: voice('Default', 'en-US'),
      );

      expect(result.kind, VoiceMatchKind.deviceDefault);
      expect(result.voice?.name, 'Default');
      expect(result.notice, isNotNull);
    });
  });

  group('rate and pitch', () {
    test('rate and pitch are clamped to the supported range', () {
      final result = resolve(
        [voice('Samantha', 'en-US')],
        settings: const CharacterVoiceSettings(rate: 0.95, pitch: 2.0),
      );

      expect(result.effectiveRate, CharacterVoiceSettings.maxRate);
      expect(result.effectivePitch, CharacterVoiceSettings.maxPitch);
    });

    test('role pitch is kept for characters that never chose one', () {
      expect(
        CharacterVoiceSettings.effectivePitch(
          CharacterVoiceSettings.defaults,
          'companion',
        ),
        1.08,
      );
      expect(
        CharacterVoiceSettings.effectivePitch(
          CharacterVoiceSettings.defaults,
          'storyteller',
        ),
        1.08,
      );
      expect(
        CharacterVoiceSettings.effectivePitch(
          CharacterVoiceSettings.defaults,
          'tutor',
        ),
        0.98,
      );
      expect(
        CharacterVoiceSettings.effectivePitch(
          CharacterVoiceSettings.defaults,
          'friend',
        ),
        1.00,
      );
    });

    test('an explicit pitch beats the role default', () {
      expect(
        CharacterVoiceSettings.effectivePitch(
          const CharacterVoiceSettings(pitch: 0.95),
          'companion',
        ),
        0.95,
      );
    });
  });
}
