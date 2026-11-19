/// How a character is defined, kept deliberately separate from the voice the
/// user wants it to speak with.
///
/// A character gender is never inferred from its name, portrait, role or the
/// selected voice, and it is optional: an empty [id] means the user has not
/// said. This is not a voice preference; see `VoiceGenderPreference`.
class CharacterGender {
  const CharacterGender(this.id, this.label);

  /// Stored value. Empty string means "not specified".
  final String id;
  final String label;

  static const CharacterGender male = CharacterGender('male', 'Male');
  static const CharacterGender female = CharacterGender('female', 'Female');
  static const CharacterGender nonBinary =
      CharacterGender('non_binary', 'Non-binary');

  /// "Not specified" is shown as a choice but is never preselected.
  static const CharacterGender unspecified =
      CharacterGender('', 'Not specified');

  static const List<CharacterGender> all = [
    male,
    female,
    nonBinary,
    unspecified,
  ];

  /// The values accepted from Firestore. Anything else becomes unspecified, so
  /// a document edited by hand cannot break a character.
  static String normalized(String? raw) {
    final value = (raw ?? '').trim().toLowerCase();
    for (final gender in all) {
      if (gender.id == value) return gender.id;
    }
    return unspecified.id;
  }

  static String labelFor(String? id) {
    final value = normalized(id);
    for (final gender in all) {
      if (gender.id == value) return gender.label;
    }
    return unspecified.label;
  }
}
