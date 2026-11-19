/// Structured performance information that travels with a character reply.
///
/// The Worker asks the model for five fields (`reply`, `speech`, `emotion`,
/// `action`, `intensity`). This file owns the two closed vocabularies and the
/// intensity range, so an unknown, misspelled or newer value degrades to
/// neutral/none instead of breaking the reply.
///
/// The ids here must stay in sync with `CHARACTER_EMOTIONS` and
/// `CHARACTER_ACTIONS` in `cloudflare/worker/src/index.js`.
library;

/// How the character feels while delivering a reply.
///
/// Ids are stable, stored values; the enum order is never used as an index in
/// persisted data.
enum CharacterEmotion {
  neutral('neutral', 'calm'),
  happy('happy', 'happy'),
  amused('amused', 'amused'),
  excited('excited', 'excited'),
  affectionate('affectionate', 'warm'),
  playful('playful', 'playful'),
  thoughtful('thoughtful', 'thoughtful'),
  proud('proud', 'proud'),
  shy('shy', 'shy'),
  surprised('surprised', 'surprised'),
  concerned('concerned', 'concerned'),
  sad('sad', 'sad'),
  angry('angry', 'angry'),
  fearful('fearful', 'fearful'),
  tired('tired', 'tired');

  const CharacterEmotion(this.id, this.label);

  /// Stored and transported value.
  final String id;

  /// Human-readable label, used only for display.
  final String label;

  bool get isNeutral => this == CharacterEmotion.neutral;

  /// Every id the Worker may send, in a stable order.
  static List<String> get ids =>
      CharacterEmotion.values.map((emotion) => emotion.id).toList();

  /// Spellings seen in the wild that mean one of the canonical emotions.
  static const Map<String, CharacterEmotion> _aliases = {
    'joy': CharacterEmotion.happy,
    'joyful': CharacterEmotion.happy,
    'cheerful': CharacterEmotion.happy,
    'content': CharacterEmotion.happy,
    'glad': CharacterEmotion.happy,
    'calm': CharacterEmotion.neutral,
    'amused_laughing': CharacterEmotion.amused,
    'funny': CharacterEmotion.amused,
    'teasing': CharacterEmotion.playful,
    'silly': CharacterEmotion.playful,
    'loving': CharacterEmotion.affectionate,
    'tender': CharacterEmotion.affectionate,
    'warm': CharacterEmotion.affectionate,
    'curious': CharacterEmotion.thoughtful,
    'pensive': CharacterEmotion.thoughtful,
    'confident': CharacterEmotion.proud,
    'embarrassed': CharacterEmotion.shy,
    'bashful': CharacterEmotion.shy,
    'shocked': CharacterEmotion.surprised,
    'startled': CharacterEmotion.surprised,
    'worried': CharacterEmotion.concerned,
    'anxious': CharacterEmotion.concerned,
    'nervous': CharacterEmotion.concerned,
    'upset': CharacterEmotion.sad,
    'sorrow': CharacterEmotion.sad,
    'sorrowful': CharacterEmotion.sad,
    'melancholy': CharacterEmotion.sad,
    'mad': CharacterEmotion.angry,
    'furious': CharacterEmotion.angry,
    'grumpy': CharacterEmotion.angry,
    'scared': CharacterEmotion.fearful,
    'afraid': CharacterEmotion.fearful,
    'sleepy': CharacterEmotion.tired,
    'exhausted': CharacterEmotion.tired,
    'bored': CharacterEmotion.tired,
  };

  /// Parses a stored or model-supplied value. Unknown values are neutral.
  static CharacterEmotion fromId(Object? value) {
    final raw = value?.toString().trim().toLowerCase() ?? '';
    if (raw.isEmpty) return CharacterEmotion.neutral;

    final normalised = raw.replaceAll(RegExp(r'[\s-]+'), '_');

    for (final emotion in CharacterEmotion.values) {
      if (emotion.id == normalised) return emotion;
    }

    return _aliases[normalised] ?? CharacterEmotion.neutral;
  }
}

/// A small physical beat that accompanies a reply.
///
/// Deliberately coarse: it describes what the portrait should do, not how an
/// individual body part moves, so a human, animal, mythical or object character
/// can all interpret the same value through its motion profile.
enum CharacterGesture {
  none('none', ''),
  smile('smile', 'smiles'),
  laugh('laugh', 'laughs'),
  wave('wave', 'waves'),
  nod('nod', 'nods'),
  shakeHead('shake_head', 'shakes their head'),
  shrug('shrug', 'shrugs'),
  lookAway('look_away', 'looks away'),
  leanIn('lean_in', 'leans in'),
  tiltHead('tilt_head', 'tilts their head'),
  sigh('sigh', 'sighs'),
  wink('wink', 'winks'),
  frown('frown', 'frowns'),
  gasp('gasp', 'gasps');

  const CharacterGesture(this.id, this.label);

  /// Stored and transported value.
  final String id;

  /// Present-tense description, shown in chat as a stage direction.
  final String label;

  bool get isNone => this == CharacterGesture.none;

  /// Every id the Worker may send, in a stable order.
  static List<String> get ids =>
      CharacterGesture.values.map((gesture) => gesture.id).toList();

  static const Map<String, CharacterGesture> _aliases = {
    'smiling': CharacterGesture.smile,
    'grin': CharacterGesture.smile,
    'grinning': CharacterGesture.smile,
    'laughing': CharacterGesture.laugh,
    'chuckle': CharacterGesture.laugh,
    'waving': CharacterGesture.wave,
    'wave_hand': CharacterGesture.wave,
    'nodding': CharacterGesture.nod,
    'headshake': CharacterGesture.shakeHead,
    'shaking_head': CharacterGesture.shakeHead,
    'shrugs': CharacterGesture.shrug,
    'shakes_head': CharacterGesture.shakeHead,
    'looking_away': CharacterGesture.lookAway,
    'looks_away': CharacterGesture.lookAway,
    'leans_in': CharacterGesture.leanIn,
    'leaning_in': CharacterGesture.leanIn,
    'head_tilt': CharacterGesture.tiltHead,
    'tilts_head': CharacterGesture.tiltHead,
    'sighing': CharacterGesture.sigh,
    'winking': CharacterGesture.wink,
    'frowning': CharacterGesture.frown,
    'gasping': CharacterGesture.gasp,
  };

  /// Parses a stored or model-supplied value. Unknown values are [none].
  static CharacterGesture fromId(Object? value) {
    final raw = value?.toString().trim().toLowerCase() ?? '';
    if (raw.isEmpty) return CharacterGesture.none;

    final normalised = raw.replaceAll(RegExp(r'[\s-]+'), '_');

    for (final gesture in CharacterGesture.values) {
      if (gesture.id == normalised) return gesture;
    }

    return _aliases[normalised] ?? CharacterGesture.none;
  }
}

/// Emotion, gesture and how strongly they play.
///
/// Persisted on character messages as `emotion`, `action` and `intensity`, so
/// old documents (which have none of these) read back as
/// `CharacterExpression.neutral`.
class CharacterExpression {
  const CharacterExpression({
    this.emotion = CharacterEmotion.neutral,
    this.gesture = CharacterGesture.none,
    this.intensity = defaultIntensity,
  });

  /// The safe fallback for missing or unusable values.
  static const CharacterExpression neutral = CharacterExpression();

  /// Intensity used when the model omits the field or sends something that is
  /// not a number; neutral, not minimal.
  static const double defaultIntensity = 0.5;

  final CharacterEmotion emotion;
  final CharacterGesture gesture;

  /// How strongly [emotion] and [gesture] play, always within 0..1.
  final double intensity;

  /// True when nothing is being performed. Intensity alone is inert: with a
  /// neutral emotion and no gesture there is nothing for it to scale.
  bool get isNeutral => emotion.isNeutral && gesture.isNone;

  /// Reads either a Worker reply object or a persisted message map.
  ///
  /// Accepts `gesture`/`mood` as alternate keys so a future field rename does
  /// not silently drop the information.
  factory CharacterExpression.fromJson(Map<String, dynamic>? json) {
    if (json == null || json.isEmpty) return CharacterExpression.neutral;

    return CharacterExpression.fromIds(
      emotion: json['emotion'] ?? json['mood'],
      action: json['action'] ?? json['gesture'],
      intensity: json['intensity'],
    );
  }

  /// Builds from raw stored values, normalising each one.
  factory CharacterExpression.fromIds({
    Object? emotion,
    Object? action,
    Object? intensity,
  }) {
    return CharacterExpression(
      emotion: CharacterEmotion.fromId(emotion),
      gesture: CharacterGesture.fromId(action),
      intensity: clampIntensity(intensity),
    );
  }

  /// Clamps any incoming intensity to 0..1.
  ///
  /// `null`, non-numeric strings and `NaN` fall back to
  /// [defaultIntensity]; infinities clamp to the nearest bound.
  static double clampIntensity(Object? value) {
    double? parsed;
    if (value is num) {
      parsed = value.toDouble();
    } else if (value is String) {
      parsed = double.tryParse(value.trim());
    }

    if (parsed == null || parsed.isNaN) return defaultIntensity;
    if (parsed.isInfinite) return parsed.isNegative ? 0 : 1;

    return parsed.clamp(0, 1).toDouble();
  }

  CharacterExpression copyWith({
    CharacterEmotion? emotion,
    CharacterGesture? gesture,
    double? intensity,
  }) {
    return CharacterExpression(
      emotion: emotion ?? this.emotion,
      gesture: gesture ?? this.gesture,
      intensity: intensity == null ? this.intensity : clampIntensity(intensity),
    );
  }

  /// The Firestore fields. Only written for character messages.
  Map<String, dynamic> toMap() => {
        'emotion': emotion.id,
        'action': gesture.id,
        'intensity': intensity,
      };

  @override
  bool operator ==(Object other) {
    return other is CharacterExpression &&
        other.emotion == emotion &&
        other.gesture == gesture &&
        other.intensity == intensity;
  }

  @override
  int get hashCode => Object.hash(emotion, gesture, intensity);

  @override
  String toString() => 'CharacterExpression(${emotion.id}, ${gesture.id}, '
      '${intensity.toStringAsFixed(2)})';
}
