/// One voice reported by the device's text-to-speech engine.
///
/// Platform differences are normalised here: locales use `-`, names are kept
/// verbatim, and gender is optional because Android does not report it.
class DeviceVoice {
  const DeviceVoice({
    required this.name,
    required this.locale,
    this.gender,
    this.identifier,
    this.quality,
  });

  final String name;

  /// Normalised locale, e.g. `en-NG`.
  final String locale;

  /// `male` or `female` when the platform reports it, otherwise null.
  final String? gender;

  /// iOS/macOS voice identifier when available.
  final String? identifier;

  /// Android voice quality marker, kept only for display/debugging.
  final String? quality;

  String get language => locale.isEmpty ? '' : locale.split('-').first;

  String get region {
    final parts = locale.split('-');
    return parts.length > 1 ? parts[1] : '';
  }

  bool get hasGender => gender == 'male' || gender == 'female';

  bool get hasLocale => locale.isNotEmpty;

  String get displayLabel {
    final parts = <String>[name.trim()];
    if (locale.isNotEmpty) parts.add(locale.toUpperCase());
    if (hasGender) parts.add(gender == 'female' ? 'Female' : 'Male');
    return parts.join(' · ');
  }

  static String normalizeLocale(String? value) {
    final text = (value ?? '').trim();
    if (text.isEmpty) return '';
    return text.replaceAll('_', '-');
  }

  /// Parses the loosely-typed map `flutter_tts.getVoices` returns.
  factory DeviceVoice.fromTtsMap(Map raw) {
    final name = (raw['name'] ?? raw['voiceUri'] ?? '').toString().trim();
    final locale = normalizeLocale(
      (raw['locale'] ?? raw['language'] ?? raw['lang'] ?? '').toString(),
    );
    final rawGender =
        (raw['gender'] ?? raw['voiceGender'] ?? '').toString().toLowerCase();
    final gender =
        (rawGender == 'male' || rawGender == 'female') ? rawGender : null;

    final identifier =
        (raw['identifier'] ?? raw['voiceUri'] ?? '').toString().trim();
    final quality = (raw['quality'] ?? '').toString().trim();

    return DeviceVoice(
      name: name.isEmpty ? locale : name,
      locale: locale,
      gender: gender,
      identifier: identifier.isEmpty ? null : identifier,
      quality: quality.isEmpty ? null : quality,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is DeviceVoice &&
        other.name == name &&
        other.locale == locale &&
        other.gender == gender;
  }

  @override
  int get hashCode => Object.hash(name, locale, gender);
}
