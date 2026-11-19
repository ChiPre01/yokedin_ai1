import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:yoked_in/ai/characters/character_model.dart';
import 'package:yoked_in/ai/characters/voice/character_voice_settings.dart';
import 'package:yoked_in/ai/characters/voice/device_voice_catalog.dart';
import 'package:yoked_in/ai/characters/voice/voice_resolver.dart';

/// Session-scoped: device voice availability is a property of this device and
/// is never written to Firestore.
final deviceVoiceCatalogProvider = Provider<DeviceVoiceCatalog>((ref) {
  return DeviceVoiceCatalog();
});

final characterVoiceControllerProvider =
    Provider<CharacterVoiceController>((ref) {
  return CharacterVoiceController(ref.watch(deviceVoiceCatalogProvider));
});

/// The single place a character's saved voice preferences are turned into
/// concrete TTS settings. Calls use it now; chat speech reuses it in Phase 3.
class CharacterVoiceController {
  CharacterVoiceController(this._catalog);

  final DeviceVoiceCatalog _catalog;
  FlutterTts? _previewTts;

  Future<ResolvedVoice> resolve([AiCharacter? character]) {
    return resolveSettings(
      settings: character?.voice ?? CharacterVoiceSettings.defaults,
      role: character?.role ?? '',
      language: character?.language ?? '',
    );
  }

  /// Resolves a settings object directly, so the edit sheet can preview
  /// choices before anything is saved.
  Future<ResolvedVoice> resolveSettings({
    required CharacterVoiceSettings settings,
    String role = '',
    String language = '',
  }) async {
    final voices = await _catalog.load();
    final defaultVoice = await _catalog.defaultVoice();

    return VoiceResolver.resolve(
      settings: settings,
      characterLanguage: language,
      role: role,
      available: voices,
      deviceDefault: defaultVoice,
    );
  }

  /// Applies the resolved voice to [tts] and returns what was chosen, so the
  /// caller can tell the user when an exact voice was unavailable.
  Future<ResolvedVoice> applyTo(FlutterTts tts, [AiCharacter? character]) {
    return applySettingsTo(
      tts,
      character?.voice ?? CharacterVoiceSettings.defaults,
      role: character?.role ?? '',
      language: character?.language ?? '',
    );
  }

  Future<ResolvedVoice> applySettingsTo(
    FlutterTts tts,
    CharacterVoiceSettings settings, {
    String role = '',
    String language = '',
  }) async {
    final resolved = await resolveSettings(
      settings: settings,
      role: role,
      language: language,
    );
    final voice = resolved.voice;

    try {
      if (voice != null && voice.locale.isNotEmpty) {
        await tts.setLanguage(voice.locale);
        try {
          await tts.setVoice({'name': voice.name, 'locale': voice.locale});
        } catch (error) {
          // setVoice is not implemented on every platform (notably some web
          // builds). The language is already set, so speaking still works.
          debugPrint('TTS voice could not be selected: $error');
        }
      }

      await tts.setSpeechRate(resolved.effectiveRate);
      await tts.setPitch(resolved.effectivePitch);
      await tts.setVolume(1.0);
    } catch (error) {
      debugPrint('TTS settings could not be applied: $error');
    }

    return resolved;
  }

  /// A short sample used by the edit screen, so the user hears the accent,
  /// speed and pitch before saving.
  Future<void> preview([AiCharacter? character]) {
    return previewSettings(
      character?.voice ?? CharacterVoiceSettings.defaults,
      role: character?.role ?? '',
      language: character?.language ?? '',
    );
  }

  Future<void> previewSettings(
    CharacterVoiceSettings settings, {
    String role = '',
    String language = '',
  }) async {
    final tts = _previewTts ??= FlutterTts();
    try {
      // Repeated taps should not queue samples on top of each other.
      await tts.stop();
      await applySettingsTo(tts, settings, role: role, language: language);
      await tts.speak('Hi, this is how I will sound when we talk.');
    } catch (error) {
      debugPrint('Voice preview failed: $error');
    }
  }

  Future<void> stopPreview() async {
    try {
      await _previewTts?.stop();
    } catch (_) {
      // Nothing to stop.
    }
  }
}
