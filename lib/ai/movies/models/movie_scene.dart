import 'package:yoked_in/ai/characters/expression/character_expression.dart';

/// How the camera moves across a scene's still image.
///
/// The renderer turns these into a zoom/pan on the background layer only, so a
/// scene never looks frozen without pretending to be real video.
enum MovieCameraMove {
  still('still', 'Still'),
  zoomIn('zoom_in', 'Slow push in'),
  zoomOut('zoom_out', 'Slow pull out'),
  panLeft('pan_left', 'Pan left'),
  panRight('pan_right', 'Pan right'),
  drift('drift', 'Gentle drift');

  const MovieCameraMove(this.id, this.label);

  final String id;
  final String label;

  static MovieCameraMove fromId(Object? value) {
    final raw = value?.toString().trim().toLowerCase() ?? '';
    for (final move in values) {
      if (move.id == raw) return move;
    }
    return MovieCameraMove.still;
  }
}

/// How a scene arrives.
///
/// Deliberately a small set: each one is a cheap canvas operation, which keeps
/// a 60-frame-per-scene render affordable on a mid-range phone.
enum MovieTransition {
  cut('cut', 'Cut'),
  fade('fade', 'Fade'),
  slide('slide', 'Slide'),
  dissolve('dissolve', 'Dissolve');

  const MovieTransition(this.id, this.label);

  final String id;
  final String label;

  /// One second of blend, never more than a quarter of the shortest scene.
  static const Duration blend = Duration(milliseconds: 550);

  static MovieTransition fromId(Object? value) {
    final raw = value?.toString().trim().toLowerCase() ?? '';
    for (final transition in values) {
      if (transition.id == raw) return transition;
    }
    return MovieTransition.cut;
  }
}

/// Where a character stands in the frame.
///
/// Slots are named for the viewer, not the character, so "left" is always the
/// left edge of the picture on every screen.
enum SceneSlot {
  left('left', 0.26, 0.0),
  centre('centre', 0.5, 0.0),
  right('right', 0.74, 0.0),
  backLeft('back_left', 0.34, 1.0),
  backRight('back_right', 0.66, 1.0);

  const SceneSlot(this.id, this.x, this.depth);

  final String id;

  /// Horizontal centre as a fraction of the frame width.
  final double x;

  /// 0 is foreground, 1 is background. Background characters are drawn smaller
  /// and behind foreground ones.
  final double depth;

  static SceneSlot fromId(Object? value) {
    final raw = value?.toString().trim().toLowerCase().replaceAll(' ', '_');
    for (final slot in values) {
      if (slot.id == raw) return slot;
    }
    switch (raw) {
      case 'center':
        return SceneSlot.centre;
      case 'back':
      case 'background':
        return SceneSlot.backLeft;
      default:
        return SceneSlot.centre;
    }
  }

  /// A stable order so characters sort back-to-front when drawn.
  int get drawOrder => depth == 0 ? 1 : 0;
}

/// A character standing in one scene.
class SceneCharacter {
  const SceneCharacter({
    required this.characterId,
    required this.name,
    this.slot = SceneSlot.centre,
    this.scale = 1.0,
    this.expression = CharacterExpression.neutral,
  });

  final String characterId;

  /// Cached for display before the character list loads, and for the renderer's
  /// subtitle labels. Never used for identity.
  final String name;

  final SceneSlot slot;

  /// 0.75..1.35, relative to the renderer's default character height.
  final double scale;

  final CharacterExpression expression;

  SceneCharacter copyWith({
    SceneSlot? slot,
    double? scale,
    CharacterExpression? expression,
  }) {
    return SceneCharacter(
      characterId: characterId,
      name: name,
      slot: slot ?? this.slot,
      scale: scale ?? this.scale,
      expression: expression ?? this.expression,
    );
  }

  static double clampScale(Object? value) {
    final parsed = value is num
        ? value.toDouble()
        : double.tryParse(value?.toString() ?? '');
    if (parsed == null || parsed.isNaN) return 1.0;
    return parsed.clamp(0.75, 1.35).toDouble();
  }

  factory SceneCharacter.fromMap(Map<String, dynamic> map) {
    return SceneCharacter(
      characterId: (map['characterId'] ?? '').toString(),
      name: (map['name'] ?? '').toString(),
      slot: SceneSlot.fromId(map['slot']),
      scale: clampScale(map['scale']),
      expression: CharacterExpression.fromIds(
        emotion: map['emotion'],
        action: map['action'],
        intensity: map['intensity'],
      ),
    );
  }

  Map<String, dynamic> toMap() => {
        'characterId': characterId,
        'name': name,
        'slot': slot.id,
        'scale': scale,
        'emotion': expression.emotion.id,
        'action': expression.gesture.id,
        'intensity': expression.intensity,
      };
}

/// One spoken line.
///
/// [startMs] and [durationMs] are timeline values, filled in when the movie is
/// prepared. Before that they are zero and the timeline estimates them from
/// the text, so a screenplay can be previewed before any audio exists.
class MovieDialogueLine {
  const MovieDialogueLine({
    required this.characterId,
    required this.text,
    this.characterName = '',
    this.expression = CharacterExpression.neutral,
    this.startMs = 0,
    this.durationMs = 0,
    this.audioPath = '',
  });

  final String characterId;
  final String characterName;
  final String text;
  final CharacterExpression expression;

  /// Position inside the scene, in milliseconds.
  final int startMs;

  /// Measured audio length when available, otherwise the estimate.
  final int durationMs;

  /// Local file containing this line's speech, empty when it was not
  /// synthesised (web, or a voice the device could not export).
  final String audioPath;

  bool get hasAudio => audioPath.trim().isNotEmpty;

  MovieDialogueLine copyWith({
    int? startMs,
    int? durationMs,
    String? audioPath,
    CharacterExpression? expression,
  }) {
    return MovieDialogueLine(
      characterId: characterId,
      characterName: characterName,
      text: text,
      expression: expression ?? this.expression,
      startMs: startMs ?? this.startMs,
      durationMs: durationMs ?? this.durationMs,
      audioPath: audioPath ?? this.audioPath,
    );
  }

  factory MovieDialogueLine.fromMap(Map<String, dynamic> map) {
    return MovieDialogueLine(
      characterId: (map['characterId'] ?? '').toString(),
      characterName: (map['name'] ?? '').toString(),
      text: (map['text'] ?? '').toString(),
      expression: CharacterExpression.fromIds(
        emotion: map['emotion'],
        action: map['action'],
        intensity: map['intensity'],
      ),
      startMs: _int(map['startMs']),
      durationMs: _int(map['durationMs']),
      audioPath: (map['audioPath'] ?? '').toString(),
    );
  }

  Map<String, dynamic> toMap() => {
        'characterId': characterId,
        'name': characterName,
        'text': text,
        'emotion': expression.emotion.id,
        'action': expression.gesture.id,
        'intensity': expression.intensity,
        'startMs': startMs,
        'durationMs': durationMs,
        if (audioPath.trim().isNotEmpty) 'audioPath': audioPath,
      };

  static int _int(Object? value) {
    if (value is int) return value;
    if (value is num) return value.round();
    return int.tryParse(value?.toString() ?? '') ?? 0;
  }
}

/// How far a scene image has got.
enum SceneImageStatus {
  pending('pending'),
  generating('generating'),
  ready('ready'),
  failed('failed');

  const SceneImageStatus(this.id);

  final String id;

  static SceneImageStatus fromId(Object? value) {
    final raw = value?.toString().trim().toLowerCase() ?? '';
    for (final status in values) {
      if (status.id == raw) return status;
    }
    return SceneImageStatus.pending;
  }
}

/// One scene of a movie: what it looks like, who is in it and what is said.
class MovieScene {
  const MovieScene({
    required this.index,
    required this.title,
    required this.description,
    required this.durationMs,
    this.characters = const [],
    this.dialogue = const [],
    this.camera = MovieCameraMove.still,
    this.transition = MovieTransition.fade,
    this.imageKey = '',
    this.imageUrl = '',
    this.imageStatus = SceneImageStatus.pending,
    this.imagePrompt = '',
    this.imageError = '',
  });

  /// Zero-based position in the movie. Stored so a resumed movie keeps its
  /// order without depending on list order in Firestore.
  final int index;
  final String title;
  final String description;

  /// Planned length before any audio is measured.
  final int durationMs;

  final List<SceneCharacter> characters;
  final List<MovieDialogueLine> dialogue;
  final MovieCameraMove camera;
  final MovieTransition transition;

  final String imageKey;
  final String imageUrl;
  final SceneImageStatus imageStatus;

  /// The prompt actually sent to FLUX, kept so a retry reproduces the attempt.
  final String imagePrompt;
  final String imageError;

  bool get hasImage => imageKey.trim().isNotEmpty || imageUrl.trim().isNotEmpty;

  /// Scene length after dialogue timing is applied.
  int get resolvedDurationMs {
    var longest = durationMs;
    for (final line in dialogue) {
      final end = line.startMs + line.durationMs;
      if (end > longest) longest = end;
    }
    return longest;
  }

  bool get hasSpeech => dialogue.any((line) => line.hasAudio);

  MovieScene copyWith({
    String? title,
    String? description,
    int? durationMs,
    List<SceneCharacter>? characters,
    List<MovieDialogueLine>? dialogue,
    MovieCameraMove? camera,
    MovieTransition? transition,
    String? imageKey,
    String? imageUrl,
    SceneImageStatus? imageStatus,
    String? imagePrompt,
    String? imageError,
  }) {
    return MovieScene(
      index: index,
      title: title ?? this.title,
      description: description ?? this.description,
      durationMs: durationMs ?? this.durationMs,
      characters: characters ?? this.characters,
      dialogue: dialogue ?? this.dialogue,
      camera: camera ?? this.camera,
      transition: transition ?? this.transition,
      imageKey: imageKey ?? this.imageKey,
      imageUrl: imageUrl ?? this.imageUrl,
      imageStatus: imageStatus ?? this.imageStatus,
      imagePrompt: imagePrompt ?? this.imagePrompt,
      imageError: imageError ?? this.imageError,
    );
  }

  /// Shortest scene the renderer will produce; below this a scene reads as a
  /// flicker rather than a beat.
  static const int minDurationMs = 2500;

  /// Longest single scene, so one scene cannot swallow a 60 second movie.
  static const int maxDurationMs = 12000;

  static int clampDuration(Object? value) {
    final parsed = value is num
        ? (value * (value < 100 ? 1000 : 1)).round()
        : int.tryParse(value?.toString() ?? '');
    if (parsed == null) return 5000;
    return parsed.clamp(minDurationMs, maxDurationMs).toInt();
  }

  factory MovieScene.fromMap(Object? raw, int fallbackIndex) {
    if (raw is! Map) {
      return MovieScene(
        index: fallbackIndex,
        title: 'Scene ${fallbackIndex + 1}',
        description: '',
        durationMs: 5000,
      );
    }

    final map = Map<String, dynamic>.from(raw);

    final rawCharacters = map['characters'];
    final characters = rawCharacters is List
        ? rawCharacters
            .whereType<Map>()
            .map((item) => SceneCharacter.fromMap(Map<String, dynamic>.from(item)))
            .where((character) => character.characterId.isNotEmpty)
            .toList()
        : <SceneCharacter>[];

    final rawDialogue = map['dialogue'];
    final dialogue = rawDialogue is List
        ? rawDialogue
            .whereType<Map>()
            .map((item) => MovieDialogueLine.fromMap(Map<String, dynamic>.from(item)))
            .where((line) => line.text.trim().isNotEmpty)
            .toList()
        : <MovieDialogueLine>[];

    final index = map['index'] is num
        ? (map['index'] as num).toInt()
        : fallbackIndex;

    return MovieScene(
      index: index,
      title: (map['title'] ?? 'Scene ${index + 1}').toString(),
      description: (map['description'] ?? '').toString(),
      durationMs: clampDuration(map['durationMs'] ?? map['duration']),
      characters: characters,
      dialogue: dialogue,
      camera: MovieCameraMove.fromId(map['camera']),
      transition: MovieTransition.fromId(map['transition']),
      imageKey: (map['imageKey'] ?? '').toString(),
      imageUrl: (map['imageUrl'] ?? '').toString(),
      imageStatus: SceneImageStatus.fromId(map['imageStatus']),
      imagePrompt: (map['imagePrompt'] ?? '').toString(),
      imageError: (map['imageError'] ?? '').toString(),
    );
  }

  Map<String, dynamic> toMap() => {
        'index': index,
        'title': title,
        'description': description,
        'durationMs': durationMs,
        'characters': characters.map((character) => character.toMap()).toList(),
        'dialogue': dialogue.map((line) => line.toMap()).toList(),
        'camera': camera.id,
        'transition': transition.id,
        'imageKey': imageKey,
        'imageUrl': imageUrl,
        'imageStatus': imageStatus.id,
        'imagePrompt': imagePrompt,
        'imageError': imageError,
      };
}
