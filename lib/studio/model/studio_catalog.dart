import 'dart:math' as math;

import 'package:yoked_in/studio/engine/studio_editing.dart';
import 'package:yoked_in/studio/model/studio_project.dart';

/// A one-tap look: a colour grade plus optional effects.
class StudioFilterPreset {
  const StudioFilterPreset({
    required this.id,
    required this.name,
    required this.grade,
    this.effects = const [],
  });

  final String id;
  final String name;
  final StudioColorGrade grade;
  final List<StudioEffect> effects;

  StudioClip apply(StudioClip clip) {
    final existing = clip.effects.where(
      (effect) =>
          effect.type != StudioEffectType.vignette &&
          effect.type != StudioEffectType.grain,
    );
    return clip.copyWith(
      grade: grade,
      effects: [...existing, ...effects],
    );
  }
}

class StudioTextPreset {
  const StudioTextPreset({
    required this.id,
    required this.name,
    required this.text,
    required this.spec,
    this.y = 0.82,
    this.scale = 1,
    this.shape = StudioShapeType.rectangle,
    this.shapeColor = 0x00000000,
  });

  final String id;
  final String name;
  final String text;
  final StudioTextSpec spec;
  final double y;
  final double scale;
  final StudioShapeType shape;
  final int shapeColor;
}

class StudioTemplateSpec {
  const StudioTemplateSpec({
    required this.id,
    required this.name,
    required this.description,
    required this.durationMs,
    this.width = 1920,
    this.height = 1080,
    this.badge = '',
  });

  final String id;
  final String name;
  final String description;
  final int durationMs;
  final int width;
  final int height;
  final String badge;
}

class StudioSoundTrack {
  const StudioSoundTrack({
    required this.id,
    required this.name,
    required this.kind,
    required this.durationMs,
    this.bpm = 0,
    this.description = '',
  });

  final String id;
  final String name;

  /// 'music' or 'sfx'.
  final String kind;
  final int durationMs;
  final int bpm;
  final String description;

  bool get isMusic => kind == 'music';
}

/// The built-in creative library.
///
/// Every entry is generated from data or from code in this app: no bundled
/// third-party music, fonts, LUT files or sticker packs, so there is nothing to
/// license and nothing that can be withdrawn later. The music and sound effects
/// are synthesised on the device by [StudioSoundGenerator].
class StudioCatalog {
  const StudioCatalog._();

  static const List<String> fonts = [
    '',
    'serif',
    'monospace',
    'cursive',
  ];

  static String fontLabel(String family) {
    switch (family) {
      case 'serif':
        return 'Serif';
      case 'monospace':
        return 'Mono';
      case 'cursive':
        return 'Handwritten';
      default:
        return 'Sans';
    }
  }

  static const List<String> stickers = [
    '⭐', '🔥', '❤️', '😂', '👏', '✨', '🎬', '🎵', '☀️', '🌙',
    '⚡', '💯', '🙌', '😎', '🥳', '💫', '🌊', '🍀', '🎯', '🚀',
  ];

  static const List<StudioFilterPreset> filters = [
    StudioFilterPreset(
      id: 'none',
      name: 'Original',
      grade: StudioColorGrade(),
    ),
    StudioFilterPreset(
      id: 'cinematic',
      name: 'Cinematic',
      grade: StudioColorGrade(
        contrast: 0.18,
        saturation: -0.06,
        shadows: -0.08,
        highlights: -0.04,
        lut: StudioLut.cinematic,
      ),
      effects: [StudioEffect(type: StudioEffectType.vignette, amount: 0.35)],
    ),
    StudioFilterPreset(
      id: 'golden',
      name: 'Golden hour',
      grade: StudioColorGrade(
        temperature: 0.32,
        brightness: 0.06,
        saturation: 0.14,
        lut: StudioLut.warm,
      ),
    ),
    StudioFilterPreset(
      id: 'arctic',
      name: 'Arctic',
      grade: StudioColorGrade(
        temperature: -0.3,
        tint: -0.04,
        contrast: 0.08,
        lut: StudioLut.cool,
      ),
    ),
    StudioFilterPreset(
      id: 'vintage',
      name: 'Vintage film',
      grade: StudioColorGrade(
        saturation: -0.22,
        contrast: -0.05,
        fade: 0.22,
        lut: StudioLut.vintage,
      ),
      effects: [
        StudioEffect(type: StudioEffectType.grain, amount: 0.4),
        StudioEffect(type: StudioEffectType.vignette, amount: 0.3),
      ],
    ),
    StudioFilterPreset(
      id: 'noir',
      name: 'Noir',
      grade: StudioColorGrade(
        saturation: -1,
        contrast: 0.3,
        lut: StudioLut.noir,
      ),
      effects: [StudioEffect(type: StudioEffectType.vignette, amount: 0.5)],
    ),
    StudioFilterPreset(
      id: 'vivid',
      name: 'Vivid',
      grade: StudioColorGrade(
        saturation: 0.42,
        contrast: 0.16,
        lut: StudioLut.vivid,
      ),
    ),
    StudioFilterPreset(
      id: 'faded',
      name: 'Faded',
      grade: StudioColorGrade(
        contrast: -0.12,
        saturation: -0.18,
        fade: 0.35,
        lut: StudioLut.faded,
      ),
    ),
    StudioFilterPreset(
      id: 'tealorange',
      name: 'Teal & orange',
      grade: StudioColorGrade(
        temperature: 0.18,
        tint: -0.12,
        saturation: 0.1,
        lut: StudioLut.tealOrange,
      ),
    ),
    StudioFilterPreset(
      id: 'cyberpunk',
      name: 'Cyberpunk',
      grade: StudioColorGrade(
        tint: 0.28,
        saturation: 0.3,
        contrast: 0.2,
        lut: StudioLut.cyberpunk,
      ),
      effects: [
        StudioEffect(type: StudioEffectType.chromatic, amount: 0.28),
        StudioEffect(type: StudioEffectType.glow, amount: 0.3),
      ],
    ),
  ];

  static const List<StudioTextPreset> textPresets = [
    StudioTextPreset(
      id: 'title',
      name: 'Bold title',
      text: 'YOUR TITLE',
      spec: StudioTextSpec(
        text: 'YOUR TITLE',
        fontSize: 76,
        bold: true,
        letterSpacing: 1.2,
        uppercase: true,
        outlineWidth: 4,
        outlineColor: 0xFF000000,
        animation: StudioTextAnimation.zoomIn,
      ),
      y: 0.5,
    ),
    StudioTextPreset(
      id: 'subtitle',
      name: 'Subtitle',
      text: 'A short line of dialogue',
      spec: StudioTextSpec(
        text: 'A short line of dialogue',
        fontSize: 38,
        bold: false,
        background: 0xCC000000,
        animation: StudioTextAnimation.fadeIn,
      ),
      y: 0.86,
    ),
    StudioTextPreset(
      id: 'caption',
      name: 'Caption',
      text: 'Caption',
      spec: StudioTextSpec(
        text: 'Caption',
        fontSize: 34,
        bold: true,
        color: 0xFFFFFFFF,
        background: 0xE6FF3B6B,
        animation: StudioTextAnimation.slideUp,
      ),
      y: 0.12,
    ),
    StudioTextPreset(
      id: 'quote',
      name: 'Quote',
      text: '“The best stories start somewhere.”',
      spec: StudioTextSpec(
        text: '“The best stories start somewhere.”',
        fontFamily: 'serif',
        fontSize: 46,
        italic: true,
        lineHeight: 1.35,
        animation: StudioTextAnimation.fadeIn,
      ),
      y: 0.5,
    ),
    StudioTextPreset(
      id: 'lowerthird',
      name: 'Lower third',
      text: 'Name\nRole',
      spec: StudioTextSpec(
        text: 'Name\nRole',
        fontSize: 40,
        align: 'left',
        bold: true,
        background: 0xB3000000,
        animation: StudioTextAnimation.slideLeft,
      ),
      y: 0.76,
    ),
    StudioTextPreset(
      id: 'typewriter',
      name: 'Typewriter',
      text: 'Once upon a time…',
      spec: StudioTextSpec(
        text: 'Once upon a time…',
        fontFamily: 'monospace',
        fontSize: 40,
        animation: StudioTextAnimation.typewriter,
      ),
      y: 0.5,
    ),
  ];

  static const List<StudioTemplateSpec> templates = [
    StudioTemplateSpec(
      id: 'cinematic_intro',
      name: 'Cinematic intro',
      description: 'Title, subtitle and a slow fade for the first four seconds.',
      durationMs: 5200,
      badge: 'Intro',
    ),
    StudioTemplateSpec(
      id: 'social_hook',
      name: 'Social hook',
      description: 'Vertical, bold hook at the top and a caption bar at the bottom.',
      durationMs: 4200,
      width: 1080,
      height: 1920,
      badge: '9:16',
    ),
    StudioTemplateSpec(
      id: 'lower_third',
      name: 'Interview lower third',
      description: 'Name and role appearing over your footage.',
      durationMs: 4500,
      badge: 'Overlay',
    ),
    StudioTemplateSpec(
      id: 'outro',
      name: 'Outro card',
      description: 'A closing line and a call to follow.',
      durationMs: 4200,
      badge: 'Outro',
    ),
    StudioTemplateSpec(
      id: 'chapter',
      name: 'Chapter card',
      description: 'A numbered chapter break between sections.',
      durationMs: 2600,
      badge: 'Chapter',
    ),
  ];

  static const List<StudioSoundTrack> sounds = [
    StudioSoundTrack(
      id: 'music_soft_pad',
      name: 'Soft pad',
      kind: 'music',
      durationMs: 30000,
      bpm: 72,
      description: 'Warm evolving chords',
    ),
    StudioSoundTrack(
      id: 'music_pulse',
      name: 'Pulse',
      kind: 'music',
      durationMs: 30000,
      bpm: 100,
      description: 'Steady rhythmic pulse',
    ),
    StudioSoundTrack(
      id: 'music_ambient',
      name: 'Ambient drift',
      kind: 'music',
      durationMs: 30000,
      bpm: 60,
      description: 'Slow atmospheric tones',
    ),
    StudioSoundTrack(
      id: 'music_drive',
      name: 'Drive',
      kind: 'music',
      durationMs: 30000,
      bpm: 124,
      description: 'Upbeat arpeggio',
    ),
    StudioSoundTrack(
      id: 'sfx_whoosh',
      name: 'Whoosh',
      kind: 'sfx',
      durationMs: 900,
      description: 'Transition swoosh',
    ),
    StudioSoundTrack(
      id: 'sfx_riser',
      name: 'Riser',
      kind: 'sfx',
      durationMs: 1600,
      description: 'Build-up before a reveal',
    ),
    StudioSoundTrack(
      id: 'sfx_impact',
      name: 'Impact',
      kind: 'sfx',
      durationMs: 1100,
      description: 'Low hit',
    ),
    StudioSoundTrack(
      id: 'sfx_pop',
      name: 'Pop',
      kind: 'sfx',
      durationMs: 300,
      description: 'Short pop',
    ),
    StudioSoundTrack(
      id: 'sfx_click',
      name: 'Click',
      kind: 'sfx',
      durationMs: 160,
      description: 'UI click',
    ),
    StudioSoundTrack(
      id: 'sfx_sparkle',
      name: 'Sparkle',
      kind: 'sfx',
      durationMs: 1200,
      description: 'Bright shimmer',
    ),
  ];

  static StudioSoundTrack? soundById(String id) {
    for (final sound in sounds) {
      if (sound.id == id) return sound;
    }
    return null;
  }

  static StudioFilterPreset? filterById(String id) {
    for (final filter in filters) {
      if (filter.id == id) return filter;
    }
    return null;
  }

  static StudioTextPreset? textPresetById(String id) {
    for (final preset in textPresets) {
      if (preset.id == id) return preset;
    }
    return null;
  }

  /// Colour matrix values for a [StudioLut], applied on top of the manual
  /// grade. Kept here so preview and export share one definition.
  static List<double> lutMatrix(StudioLut lut) {
    switch (lut) {
      case StudioLut.none:
        return _identity;
      case StudioLut.cinematic:
        return const [
          1.04, 0.0, 0.0, 0.0, -4,
          0.0, 1.01, 0.0, 0.0, -2,
          0.0, 0.0, 0.98, 0.0, 6,
          0, 0, 0, 1, 0,
        ];
      case StudioLut.warm:
        return const [
          1.06, 0.02, 0.0, 0.0, 6,
          0.01, 1.02, 0.0, 0.0, 2,
          0.0, 0.0, 0.92, 0.0, -4,
          0, 0, 0, 1, 0,
        ];
      case StudioLut.cool:
        return const [
          0.94, 0.0, 0.02, 0.0, -6,
          0.0, 1.0, 0.03, 0.0, 0,
          0.0, 0.02, 1.07, 0.0, 8,
          0, 0, 0, 1, 0,
        ];
      case StudioLut.vintage:
        return const [
          0.95, 0.08, 0.05, 0.0, 6,
          0.05, 0.92, 0.05, 0.0, 4,
          0.04, 0.08, 0.82, 0.0, 0,
          0, 0, 0, 1, 0,
        ];
      case StudioLut.noir:
        return const [
          0.35, 0.5, 0.12, 0.0, -6,
          0.35, 0.5, 0.12, 0.0, -6,
          0.35, 0.5, 0.12, 0.0, -6,
          0, 0, 0, 1, 0,
        ];
      case StudioLut.vivid:
        return const [
          1.16, -0.06, -0.04, 0.0, -4,
          -0.04, 1.14, -0.04, 0.0, -4,
          -0.04, -0.06, 1.16, 0.0, -4,
          0, 0, 0, 1, 0,
        ];
      case StudioLut.faded:
        return const [
          0.86, 0.04, 0.04, 0.0, 16,
          0.04, 0.86, 0.04, 0.0, 16,
          0.04, 0.04, 0.86, 0.0, 16,
          0, 0, 0, 1, 0,
        ];
      case StudioLut.tealOrange:
        return const [
          1.08, 0.04, -0.04, 0.0, 2,
          0.0, 1.0, 0.02, 0.0, 0,
          -0.04, 0.06, 1.06, 0.0, 2,
          0, 0, 0, 1, 0,
        ];
      case StudioLut.cyberpunk:
        return const [
          0.98, 0.0, 0.14, 0.0, 4,
          0.0, 0.92, 0.08, 0.0, -2,
          0.14, 0.02, 1.12, 0.0, 8,
          0, 0, 0, 1, 0,
        ];
    }
  }

  static const List<double> _identity = [
    1, 0, 0, 0, 0,
    0, 1, 0, 0, 0,
    0, 0, 1, 0, 0,
    0, 0, 0, 1, 0,
  ];
}

/// Builds editable projects and applies templates.
class StudioTemplates {
  const StudioTemplates._();

  static StudioProject apply(StudioProject project, String templateId) {
    switch (templateId) {
      case 'cinematic_intro':
        return _withTexts(
          project,
          startMs: 0,
          rows: const [
            _TemplateRow(
              text: 'YOUR STORY',
              spec: StudioTextSpec(
                text: 'YOUR STORY',
                fontSize: 88,
                bold: true,
                letterSpacing: 6,
                uppercase: true,
                animation: StudioTextAnimation.zoomIn,
              ),
              y: 0.46,
              durationMs: 3600,
            ),
            _TemplateRow(
              text: 'A Yoked In production',
              spec: StudioTextSpec(
                text: 'A Yoked In production',
                fontSize: 30,
                letterSpacing: 3,
                color: 0xFFE7E2F7,
                animation: StudioTextAnimation.fadeIn,
              ),
              y: 0.58,
              durationMs: 3600,
            ),
          ],
        );
      case 'social_hook':
        return _withTexts(
          project,
          startMs: 0,
          rows: const [
            _TemplateRow(
              text: 'WAIT FOR IT…',
              spec: StudioTextSpec(
                text: 'WAIT FOR IT…',
                fontSize: 64,
                bold: true,
                uppercase: true,
                background: 0xC9000000,
                animation: StudioTextAnimation.pop,
              ),
              y: 0.14,
              durationMs: 3200,
            ),
            _TemplateRow(
              text: 'Follow for more',
              spec: StudioTextSpec(
                text: 'Follow for more',
                fontSize: 36,
                bold: true,
                animation: StudioTextAnimation.slideUp,
              ),
              y: 0.88,
              durationMs: 3200,
            ),
          ],
        );
      case 'lower_third':
        return _withTexts(
          project,
          startMs: 600,
          rows: const [
            _TemplateRow(
              text: 'Alex Morgan',
              spec: StudioTextSpec(
                text: 'Alex Morgan',
                fontSize: 44,
                bold: true,
                align: 'left',
                animation: StudioTextAnimation.slideLeft,
              ),
              y: 0.74,
              durationMs: 3600,
            ),
            _TemplateRow(
              text: 'Founder, Yoked In',
              spec: StudioTextSpec(
                text: 'Founder, Yoked In',
                fontSize: 28,
                align: 'left',
                color: 0xFFD6CCF5,
                animation: StudioTextAnimation.slideLeft,
              ),
              y: 0.81,
              durationMs: 3600,
            ),
          ],
        );
      case 'outro':
        return _withTexts(
          project,
          startMs: 0,
          rows: const [
            _TemplateRow(
              text: 'Thanks for watching',
              spec: StudioTextSpec(
                text: 'Thanks for watching',
                fontSize: 62,
                bold: true,
                animation: StudioTextAnimation.fadeIn,
              ),
              y: 0.44,
              durationMs: 3600,
            ),
            _TemplateRow(
              text: 'Made with Creator Editor',
              spec: StudioTextSpec(
                text: 'Made with Creator Editor',
                fontSize: 28,
                color: 0xFFE7E2F7,
                animation: StudioTextAnimation.slideUp,
              ),
              y: 0.56,
              durationMs: 3600,
            ),
          ],
        );
      case 'chapter':
        return _withTexts(
          project,
          startMs: 0,
          rows: const [
            _TemplateRow(
              text: '01',
              spec: StudioTextSpec(
                text: '01',
                fontSize: 120,
                bold: true,
                color: 0xFFFF3B6B,
                animation: StudioTextAnimation.pop,
              ),
              y: 0.38,
              durationMs: 2200,
            ),
            _TemplateRow(
              text: 'THE BEGINNING',
              spec: StudioTextSpec(
                text: 'THE BEGINNING',
                fontSize: 38,
                letterSpacing: 4,
                animation: StudioTextAnimation.fadeIn,
              ),
              y: 0.55,
              durationMs: 2200,
            ),
          ],
        );
      default:
        return project;
    }
  }

  static StudioProject _withTexts(
    StudioProject project, {
    required int startMs,
    required List<_TemplateRow> rows,
  }) {
    var next = project;
    for (var index = 0; index < rows.length; index += 1) {
      final row = rows[index];
      final track = next.tracks.firstWhere(
        (item) => item.kind == StudioTrackKind.text,
        orElse: () => next.tracks.firstWhere((item) => !item.isAudio),
      );
      final start = startMs + index * 120;
      next = StudioEditing.addClip(
        next,
        track.id,
        StudioClip(
          id: StudioEditing.newId('clip'),
          kind: StudioClipKind.text,
          name: row.text,
          startMs: start,
          durationMs: math.max(400, row.durationMs - index * 120),
          transform: StudioTransform(x: 0.5, y: row.y),
          text: row.spec,
          transitionIn: const StudioTransition(
            type: StudioTransitionType.fade,
            durationMs: 500,
          ),
        ),
      );
    }
    return next;
  }
}

class _TemplateRow {
  const _TemplateRow({
    required this.text,
    required this.spec,
    required this.y,
    required this.durationMs,
  });

  final String text;
  final StudioTextSpec spec;
  final double y;
  final int durationMs;
}
