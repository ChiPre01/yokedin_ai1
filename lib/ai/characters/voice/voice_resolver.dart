import 'package:yoked_in/ai/characters/voice/character_accent.dart';
import 'package:yoked_in/ai/characters/voice/character_voice_settings.dart';
import 'package:yoked_in/ai/characters/voice/device_voice.dart';

/// How closely the chosen voice matches what the character asked for.
enum VoiceMatchKind {
  exact,
  relatedRegion,
  sameLanguage,
  preferredVoice,
  deviceDefault,
}

class ResolvedVoice {
  const ResolvedVoice({
    required this.kind,
    required this.effectiveRate,
    required this.effectivePitch,
    this.voice,
    this.notice,
  });

  final DeviceVoice? voice;
  final VoiceMatchKind kind;

  /// User-facing explanation when the match is not exact, otherwise null.
  final String? notice;

  final double effectiveRate;
  final double effectivePitch;

  bool get isExact => kind == VoiceMatchKind.exact;

  bool get hasVoice => voice != null;
}

/// Pure resolution of a character's voice preferences against what one device
/// actually has installed.
///
/// No plugins, no storage: given the same inputs it always returns the same
/// answer, which is what makes the fallback ladder testable.
class VoiceResolver {
  VoiceResolver._();

  static ResolvedVoice resolve({
    required CharacterVoiceSettings settings,
    required List<DeviceVoice> available,
    String characterLanguage = '',
    String role = '',
    DeviceVoice? deviceDefault,
  }) {
    final rate = CharacterVoiceSettings.clampRate(settings.rate);
    final pitch = CharacterVoiceSettings.effectivePitch(settings, role);

    if (available.isEmpty) {
      return ResolvedVoice(
        kind: VoiceMatchKind.deviceDefault,
        effectiveRate: rate,
        effectivePitch: pitch,
        voice: deviceDefault,
        notice: 'This device did not list any installed voices. Its default '
            'voice will be used.',
      );
    }

    final accent = CharacterAccentCatalog.byId(settings.accentId);
    // Only a runtime hint for characters saved before accents existed. The
    // stored language text is never changed.
    final hintLocale = accent == null
        ? CharacterAccentCatalog.localeForLanguageText(characterLanguage)
        : null;
    final hintAccent =
        hintLocale == null ? null : CharacterAccentCatalog.byId(hintLocale);

    // 1. A voice the user explicitly picked is respected even when the accent
    //    or gender preference would have chosen something else.
    final preferred = _findByName(available, settings.preferredVoiceName);
    if (preferred != null) {
      return ResolvedVoice(
        kind: VoiceMatchKind.preferredVoice,
        effectiveRate: rate,
        effectivePitch: pitch,
        voice: preferred,
        notice: _preferredVoiceNotice(
          voice: preferred,
          accent: accent,
          preference: settings.genderPreference,
        ),
      );
    }

    var notice = settings.hasPreferredVoice
        ? 'The voice you chose is not installed here. Using the closest '
            'available voice instead.'
        : null;

    // 2. Gender first: a voice known to be the opposite gender is never picked
    //    while an unknown-gender or matching voice exists.
    final preferredGender = settings.genderPreference;
    var candidates = available;
    if (preferredGender != VoiceGenderPreference.any) {
      final safe = available
          .where(
              (voice) => !voice.hasGender || voice.gender == preferredGender.id)
          .toList();
      if (safe.isEmpty) {
        notice = [
          if (notice != null) notice,
          'Only ${preferredGender == VoiceGenderPreference.male ? 'female' : 'male'} '
              'voices are installed on this device.',
        ].join(' ');
      } else {
        candidates = safe;
      }
    }

    // 3. Accent ladder inside the gender-safe candidates.
    final hasAccentRequest = accent != null || hintAccent != null;
    DeviceVoice? best;
    var bestRank = -1;
    for (final voice in candidates) {
      final rank = _accentRank(
        voice: voice,
        accent: accent ?? hintAccent,
      );
      if (rank > bestRank) {
        best = voice;
        bestRank = rank;
      }
    }

    if (!hasAccentRequest) {
      final fallback = _defaultFor(candidates, deviceDefault) ?? best;
      return ResolvedVoice(
        kind: VoiceMatchKind.deviceDefault,
        effectiveRate: rate,
        effectivePitch: pitch,
        voice: fallback,
        notice: notice,
      );
    }

    if (best == null || bestRank <= 0) {
      final fallback = deviceDefault ?? best ?? candidates.first;
      final label = (accent ?? hintAccent)?.label ?? 'requested accent';
      return ResolvedVoice(
        kind: VoiceMatchKind.deviceDefault,
        effectiveRate: rate,
        effectivePitch: pitch,
        voice: fallback,
        notice: [
          if (notice != null) notice,
          'No $label voice is installed on this device. '
              '${fallback.locale.isEmpty ? 'Its default voice' : fallback.locale.toUpperCase()} '
              'will be used.',
        ].join(' '),
      );
    }

    final kind = switch (bestRank) {
      3 => VoiceMatchKind.exact,
      2 => VoiceMatchKind.relatedRegion,
      _ => VoiceMatchKind.sameLanguage,
    };

    if (kind != VoiceMatchKind.exact) {
      final label = (accent ?? hintAccent)?.label ?? 'requested accent';
      final closest =
          best.locale.isEmpty ? best.name : best.locale.toUpperCase();
      notice = [
        if (notice != null) notice,
        'An exact $label voice is not installed, so the closest match '
            '($closest) is used.',
      ].join(' ');
    }

    return ResolvedVoice(
      kind: kind,
      effectiveRate: rate,
      effectivePitch: pitch,
      voice: best,
      notice: notice,
    );
  }

  static DeviceVoice? _findByName(
    List<DeviceVoice> available,
    String name,
  ) {
    final wanted = name.trim().toLowerCase();
    if (wanted.isEmpty) return null;
    for (final voice in available) {
      if (voice.name.trim().toLowerCase() == wanted) return voice;
    }
    return null;
  }

  static DeviceVoice? _defaultFor(
    List<DeviceVoice> candidates,
    DeviceVoice? deviceDefault,
  ) {
    if (deviceDefault == null) return null;
    for (final voice in candidates) {
      if (voice.name == deviceDefault.name &&
          voice.locale == deviceDefault.locale) {
        return voice;
      }
    }
    return deviceDefault;
  }

  static int _accentRank({
    required DeviceVoice voice,
    required CharacterAccent? accent,
  }) {
    if (accent == null) return 0;
    if (voice.language != accent.language) return 0;
    if (voice.locale.toLowerCase() == accent.id.toLowerCase()) return 3;
    if (accent.neighbours
        .any((locale) => locale.toLowerCase() == voice.locale.toLowerCase())) {
      return 2;
    }
    return 1;
  }

  static String? _preferredVoiceNotice({
    required DeviceVoice voice,
    required CharacterAccent? accent,
    required VoiceGenderPreference preference,
  }) {
    final notes = <String>[];

    if (accent != null &&
        voice.locale.toLowerCase() != accent.id.toLowerCase() &&
        voice.language == accent.language) {
      notes.add(
        'Your chosen voice (${voice.locale.toUpperCase()}) is not '
        '${accent.label}, but it is kept because you selected it.',
      );
    } else if (accent != null && voice.language != accent.language) {
      notes.add(
        'Your chosen voice speaks a different language from '
        '${accent.label}. It is kept because you selected it.',
      );
    }

    if (preference != VoiceGenderPreference.any &&
        voice.hasGender &&
        voice.gender != preference.id) {
      notes.add(
        'Your chosen voice is marked as ${voice.gender} on this device; '
        'your ${preference.label.toLowerCase()} preference is not applied to '
        'a voice you picked yourself.',
      );
    }

    return notes.isEmpty ? null : notes.join(' ');
  }
}
