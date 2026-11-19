/// The voice the user wants a character to speak with.
///
/// Only preferences are stored. Which voices are actually installed is a
/// device fact resolved at runtime, never written to Firestore.
enum VoiceGenderPreference {
  any('any', 'Any voice'),
  male('male', 'Male voice'),
  female('female', 'Female voice');

  const VoiceGenderPreference(this.id, this.label);

  final String id;
  final String label;

  static VoiceGenderPreference fromId(String? raw) {
    final value = (raw ?? '').trim().toLowerCase();
    for (final preference in values) {
      if (preference.id == value) return preference;
    }
    return VoiceGenderPreference.any;
  }
}

class CharacterVoiceSettings {
  const CharacterVoiceSettings({
    this.accentId = '',
    this.accentLabel = '',
    this.genderPreference = VoiceGenderPreference.any,
    this.preferredVoiceName = '',
    this.rate = defaultRate,
    this.pitch,
    this.autoSpeak = false,
  });

  static const double minRate = 0.40;
  static const double maxRate = 0.60;
  static const double defaultRate = 0.50;

  static const double minPitch = 0.90;
  static const double maxPitch = 1.12;
  static const double defaultPitch = 1.00;

  static const CharacterVoiceSettings defaults = CharacterVoiceSettings();

  /// A curated [CharacterAccent] id. Empty means the user has not chosen one.
  final String accentId;
  final String accentLabel;

  final VoiceGenderPreference genderPreference;

  /// A soft hint: the name of a voice the user picked on some device. It is
  /// ignored when that voice is not installed, and it never blocks the accent
  /// fallback.
  final String preferredVoiceName;

  final double rate;

  /// Null means "no explicit preference", so the role-based default is kept
  /// for characters saved before pitch was editable.
  final double? pitch;

  /// Reserved for Phase 3 chat speech. Present so the document shape is stable.
  final bool autoSpeak;

  bool get hasExplicitAccent => accentId.trim().isNotEmpty;

  bool get hasExplicitPitch => pitch != null;

  bool get hasPreferredVoice => preferredVoiceName.trim().isNotEmpty;

  static double clampRate(double? value) {
    final rate = value ?? defaultRate;
    if (rate.isNaN) return defaultRate;
    return rate.clamp(minRate, maxRate).toDouble();
  }

  static double clampPitch(double? value) {
    final pitch = value ?? defaultPitch;
    if (pitch.isNaN) return defaultPitch;
    return pitch.clamp(minPitch, maxPitch).toDouble();
  }

  /// The pitch a character spoke with before pitch became editable, kept so
  /// legacy characters sound exactly as they did.
  static double rolePitch(String role) {
    switch (role.trim().toLowerCase()) {
      case 'companion':
      case 'storyteller':
        return 1.08;
      case 'tutor':
        return 0.98;
      default:
        return defaultPitch;
    }
  }

  /// An explicitly saved pitch always wins; otherwise the role default applies.
  static double effectivePitch(CharacterVoiceSettings settings, String role) {
    return clampPitch(settings.pitch ?? rolePitch(role));
  }

  static const Object _unset = Object();

  factory CharacterVoiceSettings.fromMap(Object? raw) {
    if (raw is! Map) return defaults;
    final map = Map<String, dynamic>.from(raw);

    final rawRate = map['rate'];
    final rawPitch = map['pitch'];
    final rawGender = map['genderPreference'];

    return CharacterVoiceSettings(
      accentId: (map['accentId'] ?? '').toString().trim(),
      accentLabel: (map['accentLabel'] ?? '').toString().trim(),
      genderPreference: VoiceGenderPreference.fromId(rawGender?.toString()),
      preferredVoiceName: (map['preferredVoiceName'] ?? '').toString().trim(),
      rate: clampRate(rawRate is num ? rawRate.toDouble() : null),
      pitch: rawPitch is num ? clampPitch(rawPitch.toDouble()) : null,
      autoSpeak: map['autoSpeak'] == true,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'accentId': accentId,
      'accentLabel': accentLabel,
      'genderPreference': genderPreference.id,
      'preferredVoiceName': preferredVoiceName,
      'rate': clampRate(rate),
      // Only an explicit pitch is stored, so the role default keeps applying
      // to characters that never chose one.
      if (pitch != null) 'pitch': clampPitch(pitch),
      'autoSpeak': autoSpeak,
    };
  }

  /// [pitch] uses a sentinel so it can be cleared back to the role default.
  CharacterVoiceSettings copyWith({
    String? accentId,
    String? accentLabel,
    VoiceGenderPreference? genderPreference,
    String? preferredVoiceName,
    double? rate,
    Object? pitch = _unset,
    bool? autoSpeak,
  }) {
    return CharacterVoiceSettings(
      accentId: accentId ?? this.accentId,
      accentLabel: accentLabel ?? this.accentLabel,
      genderPreference: genderPreference ?? this.genderPreference,
      preferredVoiceName: preferredVoiceName ?? this.preferredVoiceName,
      rate: clampRate(rate ?? this.rate),
      pitch: identical(pitch, _unset) ? this.pitch : pitch as double?,
      autoSpeak: autoSpeak ?? this.autoSpeak,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is CharacterVoiceSettings &&
        other.accentId == accentId &&
        other.accentLabel == accentLabel &&
        other.genderPreference == genderPreference &&
        other.preferredVoiceName == preferredVoiceName &&
        other.rate == rate &&
        other.pitch == pitch &&
        other.autoSpeak == autoSpeak;
  }

  @override
  int get hashCode => Object.hash(
        accentId,
        accentLabel,
        genderPreference,
        preferredVoiceName,
        rate,
        pitch,
        autoSpeak,
      );
}
