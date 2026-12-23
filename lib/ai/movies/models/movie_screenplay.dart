import 'package:yoked_in/ai/characters/expression/character_expression.dart';
import 'package:yoked_in/ai/movies/models/movie_model.dart';
import 'package:yoked_in/ai/movies/models/movie_scene.dart';

/// A validated screenplay returned by the Worker.
///
/// The Worker already constrains the model with a JSON schema, but this parser
/// is the second gate: the app refuses to save a screenplay whose characters,
/// scene count or dialogue do not make sense for the movie the user asked for.
/// Anything unusable degrades (unknown emotion becomes neutral, an unknown
/// character is dropped) rather than corrupting the saved movie.
class MovieScreenplay {
  const MovieScreenplay({
    required this.title,
    required this.description,
    required this.scenes,
  });

  final String title;
  final String description;
  final List<MovieScene> scenes;

  int get totalDurationMs =>
      scenes.fold<int>(0, (total, scene) => total + scene.durationMs);

  /// Parses `{title, description, scenes:[...]}`.
  ///
  /// Throws [MovieScreenplayException] when the result could not produce a
  /// playable movie at all: no scenes, or no dialogue in any scene, which would
  /// make the export a slideshow with no story.
  factory MovieScreenplay.fromJson(
    Object? raw, {
    required List<String> allowedCharacterIds,
    required MovieLength length,
    Map<String, String> characterNames = const {},
  }) {
    if (raw is! Map) {
      throw const MovieScreenplayException(
        'The screenplay could not be read. Please try again.',
      );
    }

    final map = Map<String, dynamic>.from(raw);
    final rawScenes = map['scenes'];

    if (rawScenes is! List || rawScenes.isEmpty) {
      throw const MovieScreenplayException(
        'The screenplay came back without any scenes. Please try again.',
      );
    }

    final allowed = allowedCharacterIds.map((id) => id.trim()).toSet();
    final scenes = <MovieScene>[];
    final limit = length.maxScenes;

    for (var index = 0; index < rawScenes.length && index < limit; index += 1) {
      final scene = MovieScene.fromMap(rawScenes[index], index);

      // Only characters the user picked may appear. A hallucinated id is
      // dropped rather than shown as a blank portrait.
      final characters = scene.characters
          .where((character) => allowed.contains(character.characterId))
          .toList();

      final dialogue = scene.dialogue
          .where((line) => allowed.contains(line.characterId))
          .map(
            (line) => line.copyWith(
              expression: line.expression,
            ),
          )
          .toList();

      if (characters.isEmpty && dialogue.isEmpty) {
        // A scene with nobody in it and nothing said is a hole in the story.
        continue;
      }

      final named = characters
          .map(
            (character) => character.copyWith(),
          )
          .toList();

      scenes.add(
        MovieScene(
          index: scenes.length,
          title: scene.title.trim().isEmpty
              ? 'Scene ${scenes.length + 1}'
              : scene.title.trim(),
          description: scene.description.trim(),
          durationMs: scene.durationMs,
          characters: named
              .map(
                (character) => SceneCharacter(
                  characterId: character.characterId,
                  name: characterNames[character.characterId] ?? character.name,
                  slot: character.slot,
                  scale: character.scale,
                  expression: character.expression,
                ),
              )
              .toList(),
          dialogue: dialogue
              .map(
                (line) => MovieDialogueLine(
                  characterId: line.characterId,
                  characterName:
                      characterNames[line.characterId] ?? line.characterName,
                  text: line.text,
                  expression: line.expression,
                ),
              )
              .toList(),
          camera: scene.camera,
          transition: scenes.isEmpty ? MovieTransition.fade : scene.transition,
        ),
      );
    }

    if (scenes.isEmpty) {
      throw const MovieScreenplayException(
        'The screenplay did not use any of the characters you selected. '
        'Please try again with a clearer idea.',
      );
    }

    final anyDialogue = scenes.any((scene) => scene.dialogue.isNotEmpty);
    if (!anyDialogue) {
      throw const MovieScreenplayException(
        'The screenplay has no dialogue. Please try again with a clearer idea.',
      );
    }

    final title = (map['title'] ?? '').toString().trim();
    final description = (map['description'] ?? '').toString().trim();

    return MovieScreenplay(
      title: title.isEmpty ? 'Untitled movie' : title,
      description: description,
      scenes: scenes,
    );
  }

  /// A cheap, dependency-free estimate used before audio exists, so the
  /// screenplay screen can show a length without rendering anything.
  String get lengthLabel {
    final seconds = (totalDurationMs / 1000).round();
    return seconds <= 0 ? 'Unknown length' : '~$seconds s';
  }

  /// Emotions used anywhere in the screenplay, for the renderer's expression
  /// lookup.
  Set<CharacterEmotion> get emotions => {
        for (final scene in scenes)
          for (final character in scene.characters) character.expression.emotion,
        for (final scene in scenes)
          for (final line in scene.dialogue) line.expression.emotion,
      };
}

class MovieScreenplayException implements Exception {
  const MovieScreenplayException(this.message);

  final String message;

  @override
  String toString() => message;
}
