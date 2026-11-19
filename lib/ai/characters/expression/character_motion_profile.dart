/// How a character's body behaves, independent of what it is.
///
/// The portrait animator only ever moves a flat picture: it scales, sways and
/// shades. A [CharacterMotionProfile] turns those primitives into a plausible
/// performance for a category of being, so adding "animal" or "legendary"
/// support means adding a preset here rather than a new animation system.
///
/// Nothing in this file is specific to a named character, and nothing is
/// persisted: profiles are derived from the character's stored category at
/// render time.
library;

/// The broad body plan a character animates as.
enum CharacterMotionFamily {
  human('human'),
  animal('animal'),
  mythical('mythical'),
  legendary('legendary'),
  fantasy('fantasy'),
  object('object');

  const CharacterMotionFamily(this.id);

  final String id;

  /// Maps `AiCharacter.category` to a body plan.
  ///
  /// Unknown, empty or new categories animate as a person, which is the
  /// safest neutral: nothing is expected of the body, so nothing looks wrong.
  static CharacterMotionFamily fromCategory(String category) {
    switch (category.trim().toLowerCase()) {
      case 'animal':
        return CharacterMotionFamily.animal;
      case 'mythical':
        return CharacterMotionFamily.mythical;
      case 'legendary':
        return CharacterMotionFamily.legendary;
      case 'fantasy':
        return CharacterMotionFamily.fantasy;
      case 'object':
        return CharacterMotionFamily.object;
      case 'human':
        return CharacterMotionFamily.human;
      default:
        return CharacterMotionFamily.human;
    }
  }
}

/// Numeric knobs for the procedural portrait animation.
///
/// Distances are fractions of the portrait's own size, so the same profile
/// drives a 140 px call avatar and a full-screen backdrop. Angles are radians.
class CharacterMotionProfile {
  const CharacterMotionProfile({
    required this.family,
    this.breathAmplitude = 0.012,
    this.breathPeriod = const Duration(milliseconds: 4400),
    this.swayAmplitude = 0.009,
    this.swayPeriod = const Duration(milliseconds: 7800),
    this.headTilt = 0.010,
    this.gestureScale = 1.0,
    this.mouthCenterY = 0.62,
    this.mouthWidth = 0.26,
    this.mouthHeight = 0.085,
    this.mouthOpacity = 0.42,
  });

  final CharacterMotionFamily family;

  /// Vertical breathing scale, as a fraction of size.
  final double breathAmplitude;

  /// One full breath in and out.
  final Duration breathPeriod;

  /// Horizontal drift, as a fraction of width.
  final double swayAmplitude;

  /// One full drift cycle.
  final Duration swayPeriod;

  /// Head tilt amplitude, in radians.
  final double headTilt;

  /// Multiplier for gesture beats, for characters that move bigger.
  final double gestureScale;

  /// Where the mouth sits vertically, 0 (top) to 1 (bottom).
  final double mouthCenterY;

  /// Mouth shading size, as fractions of the portrait box.
  final double mouthWidth;
  final double mouthHeight;

  /// Peak opacity of the experimental mouth shading.
  final double mouthOpacity;

  /// Default human performance.
  static const CharacterMotionProfile human = CharacterMotionProfile(
    family: CharacterMotionFamily.human,
  );

  /// A person with slower, larger breathing, as if a bigger body and lungs.
  static const CharacterMotionProfile mythical = CharacterMotionProfile(
    family: CharacterMotionFamily.mythical,
    breathAmplitude: 0.017,
    breathPeriod: Duration(milliseconds: 5600),
    swayAmplitude: 0.011,
    swayPeriod: Duration(milliseconds: 9200),
    headTilt: 0.012,
    gestureScale: 1.2,
    mouthCenterY: 0.63,
    mouthOpacity: 0.38,
  );

  /// The grandest preset: slow, wide and deliberate.
  static const CharacterMotionProfile legendary = CharacterMotionProfile(
    family: CharacterMotionFamily.legendary,
    breathAmplitude: 0.020,
    breathPeriod: Duration(milliseconds: 6400),
    swayAmplitude: 0.013,
    swayPeriod: Duration(milliseconds: 10400),
    headTilt: 0.014,
    gestureScale: 1.4,
    mouthCenterY: 0.60,
    mouthWidth: 0.30,
    mouthHeight: 0.095,
    mouthOpacity: 0.40,
  );

  /// Quicker, bouncier and lower-mouthed: a muzzle rather than a face.
  static const CharacterMotionProfile animal = CharacterMotionProfile(
    family: CharacterMotionFamily.animal,
    breathAmplitude: 0.016,
    breathPeriod: Duration(milliseconds: 2600),
    swayAmplitude: 0.014,
    swayPeriod: Duration(milliseconds: 4200),
    headTilt: 0.022,
    gestureScale: 1.3,
    mouthCenterY: 0.68,
    mouthWidth: 0.22,
    mouthHeight: 0.075,
    mouthOpacity: 0.46,
  );

  /// Mixed movement: a person's breathing with a little extra flourish.
  static const CharacterMotionProfile fantasy = CharacterMotionProfile(
    family: CharacterMotionFamily.fantasy,
    breathAmplitude: 0.014,
    breathPeriod: Duration(milliseconds: 4800),
    swayAmplitude: 0.012,
    swayPeriod: Duration(milliseconds: 8400),
    headTilt: 0.016,
    gestureScale: 1.15,
    mouthCenterY: 0.62,
    mouthOpacity: 0.40,
  );

  /// No head or mouth: things without a face bob and tilt as a whole.
  static const CharacterMotionProfile object = CharacterMotionProfile(
    family: CharacterMotionFamily.object,
    breathAmplitude: 0.008,
    breathPeriod: Duration(milliseconds: 5200),
    swayAmplitude: 0.016,
    swayPeriod: Duration(milliseconds: 6600),
    headTilt: 0.030,
    gestureScale: 0.9,
    mouthCenterY: 0.52,
    mouthWidth: 0.18,
    mouthHeight: 0.06,
    mouthOpacity: 0.18,
  );

  /// The preset for a stored category string.
  static CharacterMotionProfile forCategory(String category) {
    switch (CharacterMotionFamily.fromCategory(category)) {
      case CharacterMotionFamily.human:
        return CharacterMotionProfile.human;
      case CharacterMotionFamily.animal:
        return CharacterMotionProfile.animal;
      case CharacterMotionFamily.mythical:
        return CharacterMotionProfile.mythical;
      case CharacterMotionFamily.legendary:
        return CharacterMotionProfile.legendary;
      case CharacterMotionFamily.fantasy:
        return CharacterMotionProfile.fantasy;
      case CharacterMotionFamily.object:
        return CharacterMotionProfile.object;
    }
  }
}
