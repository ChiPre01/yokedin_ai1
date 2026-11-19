/// A curated accent a character can be given, independent of what any single
/// device has installed.
///
/// The catalog is the source of truth for what a user may choose. A device's
/// installed voices are only matched against it at runtime, so a character
/// keeps its intended identity on a phone that has never had that voice.
class CharacterAccent {
  const CharacterAccent({
    required this.id,
    required this.label,
    this.neighbours = const [],
  });

  /// A BCP-47 style locale, e.g. `en-NG`. Stored on the character.
  final String id;
  final String label;

  /// Locales that are treated as the closest regional match when [id] itself
  /// is not installed. Never matches a different language.
  final List<String> neighbours;

  String get language => id.split('-').first;

  String get region => id.contains('-') ? id.split('-')[1] : '';
}

class CharacterAccentCatalog {
  CharacterAccentCatalog._();

  /// English varieties are listed first because most characters speak English;
  /// the list is curated, not derived from any device.
  static const List<CharacterAccent> all = [
    CharacterAccent(
        id: 'en-US', label: 'American English', neighbours: ['en-CA']),
    CharacterAccent(
      id: 'en-GB',
      label: 'British English',
      neighbours: [
        'en-IE',
        'en-AU',
        'en-NZ',
        'en-ZA',
        'en-NG',
        'en-GH',
        'en-KE',
        'en-IN',
      ],
    ),
    CharacterAccent(
      id: 'en-NG',
      label: 'Nigerian English',
      neighbours: ['en-GH', 'en-KE', 'en-ZA', 'en-GB'],
    ),
    CharacterAccent(
      id: 'en-GH',
      label: 'Ghanaian English',
      neighbours: ['en-NG', 'en-GB'],
    ),
    CharacterAccent(
      id: 'en-KE',
      label: 'Kenyan English',
      neighbours: ['en-NG', 'en-ZA', 'en-GB'],
    ),
    CharacterAccent(
      id: 'en-ZA',
      label: 'South African English',
      neighbours: ['en-NG', 'en-KE', 'en-GB'],
    ),
    CharacterAccent(
      id: 'en-IN',
      label: 'Indian English',
      neighbours: ['en-GB', 'en-US'],
    ),
    CharacterAccent(
      id: 'en-AU',
      label: 'Australian English',
      neighbours: ['en-NZ', 'en-GB'],
    ),
    CharacterAccent(
      id: 'en-NZ',
      label: 'New Zealand English',
      neighbours: ['en-AU', 'en-GB'],
    ),
    CharacterAccent(
      id: 'en-IE',
      label: 'Irish English',
      neighbours: ['en-GB'],
    ),
    CharacterAccent(
      id: 'en-CA',
      label: 'Canadian English',
      neighbours: ['en-US', 'en-GB'],
    ),
    CharacterAccent(
        id: 'es-ES', label: 'Spanish (Spain)', neighbours: ['es-MX']),
    CharacterAccent(
        id: 'es-MX', label: 'Mexican Spanish', neighbours: ['es-ES']),
    CharacterAccent(id: 'fr-FR', label: 'French'),
    CharacterAccent(
        id: 'pt-BR', label: 'Brazilian Portuguese', neighbours: ['pt-PT']),
    CharacterAccent(id: 'ar-EG', label: 'Egyptian Arabic'),
    CharacterAccent(id: 'sw-KE', label: 'Swahili'),
    CharacterAccent(id: 'yo-NG', label: 'Yoruba'),
    CharacterAccent(id: 'ha-NG', label: 'Hausa'),
    CharacterAccent(id: 'ig-NG', label: 'Igbo'),
  ];

  /// Returns null for an unset or unknown accent. Unset stays unset: no accent
  /// is ever assigned on the user's behalf.
  static CharacterAccent? byId(String? id) {
    final value = (id ?? '').trim();
    if (value.isEmpty) return null;
    for (final accent in all) {
      if (accent.id.toLowerCase() == value.toLowerCase()) return accent;
    }
    return null;
  }

  static String? labelFor(String? id) => byId(id)?.label;

  /// A runtime-only hint for characters saved before accents existed.
  ///
  /// The stored `language` text is never rewritten; this only helps pick a
  /// starting locale when the character has no explicit accent.
  static String? localeForLanguageText(String? language) {
    final value = (language ?? '').trim().toLowerCase();
    if (value.isEmpty) return null;

    const map = <String, String>{
      'english': 'en-US',
      'spanish': 'es-ES',
      'french': 'fr-FR',
      'portuguese': 'pt-BR',
      'arabic': 'ar-EG',
      'swahili': 'sw-KE',
      'yoruba': 'yo-NG',
      'hausa': 'ha-NG',
      'igbo': 'ig-NG',
      'german': 'de-DE',
      'italian': 'it-IT',
      'hindi': 'hi-IN',
      'japanese': 'ja-JP',
      'korean': 'ko-KR',
      'mandarin': 'zh-CN',
      'chinese': 'zh-CN',
    };

    for (final entry in map.entries) {
      if (value.contains(entry.key)) return entry.value;
    }
    return null;
  }
}
