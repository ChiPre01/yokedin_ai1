import 'package:flutter/foundation.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:yoked_in/ai/characters/voice/device_voice.dart';

/// Reads the voices installed on this device.
///
/// The result is cached for the app session only and never persisted, because
/// it describes this device, not the character. Enumeration is best-effort:
/// every failure returns an empty list so a call can still fall back to text.
class DeviceVoiceCatalog {
  DeviceVoiceCatalog({FlutterTts? tts}) : _tts = tts ?? FlutterTts();

  final FlutterTts _tts;

  List<DeviceVoice>? _voices;
  DeviceVoice? _defaultVoice;
  bool _loaded = false;

  /// Chrome can report no voices until its engine has warmed up, so a short
  /// bounded retry is used instead of trusting the first empty answer.
  static const List<Duration> _retryDelays = [
    Duration(milliseconds: 120),
    Duration(milliseconds: 300),
    Duration(milliseconds: 600),
  ];

  Future<List<DeviceVoice>> load({bool refresh = false}) async {
    if (_loaded && !refresh) return _voices ?? const <DeviceVoice>[];

    for (var attempt = 0; attempt <= _retryDelays.length; attempt += 1) {
      final voices = await _readVoices();
      if (voices.isNotEmpty) {
        _voices = voices;
        _loaded = true;
        return voices;
      }
      if (attempt < _retryDelays.length) {
        await Future<void>.delayed(_retryDelays[attempt]);
      }
    }

    _voices = const <DeviceVoice>[];
    _loaded = true;
    return _voices!;
  }

  Future<List<DeviceVoice>> _readVoices() async {
    try {
      final raw = await _tts.getVoices;
      if (raw is! List) return const <DeviceVoice>[];

      final voices = <DeviceVoice>[];
      for (final entry in raw) {
        if (entry is Map) {
          final voice = DeviceVoice.fromTtsMap(entry);
          if (voice.hasLocale) voices.add(voice);
        }
      }
      return voices;
    } catch (error) {
      debugPrint('Device voices could not be listed: $error');
      return const <DeviceVoice>[];
    }
  }

  /// The engine's own default voice, when the platform reports one.
  Future<DeviceVoice?> defaultVoice() async {
    if (_defaultVoice != null) return _defaultVoice;
    try {
      final raw = await _tts.getDefaultVoice;
      if (raw is Map) {
        final voice = DeviceVoice.fromTtsMap(raw);
        if (voice.hasLocale) {
          _defaultVoice = voice;
          return voice;
        }
      }
    } catch (error) {
      debugPrint('Device default voice could not be read: $error');
    }
    return null;
  }

  /// Whether the device can speak [locale] at all, language pack included.
  Future<bool> isLanguageAvailable(String locale) async {
    if (locale.trim().isEmpty) return false;
    try {
      final result = await _tts.isLanguageAvailable(locale);
      return result == true;
    } catch (error) {
      debugPrint('Language availability could not be checked: $error');
      return false;
    }
  }
}
