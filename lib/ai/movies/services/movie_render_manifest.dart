import 'package:yoked_in/ai/characters/character_model.dart';
import 'package:yoked_in/ai/movies/models/movie_model.dart';
import 'package:yoked_in/ai/movies/models/movie_scene.dart';
import 'package:yoked_in/ai/movies/models/movie_timeline.dart';

/// Builds the versioned rendering manifest (`schemaVersion: 1`).
///
/// This is a projection of the movie the editor already holds - not a second
/// movie format. Scene lengths come from [MovieTimeline], which is the same
/// schedule the on-device renderer and the preview use, so switching between
/// "This device" and "Render service" cannot change a single frame's timing.
///
/// The manifest carries only media *references*: R2 URLs for pictures and
/// portraits, and uploaded asset ids for audio. Nothing secret and nothing
/// private is embedded in it.
class MovieRenderManifest {
  const MovieRenderManifest._();

  static const int schemaVersion = 1;

  /// Builds the manifest for [movie].
  ///
  /// [dialogueMixAssetId] is the id returned after uploading the already-mixed
  /// dialogue WAV. Using one pre-mixed track keeps speech, subtitles and scene
  /// changes on one clock, because the mix is built from the same timeline.
  static Map<String, dynamic> build({
    required MovieModel movie,
    required Map<String, AiCharacter> characters,
    required MovieRenderProfile profile,
    String dialogueMixAssetId = '',
    Map<int, String> sceneImageAssetIds = const {},
    Map<String, String> portraitAssetIds = const {},
    String musicAssetId = '',
    double musicVolume = 0.28,
    List<Map<String, dynamic>> narration = const [],
  }) {
    final timeline = MovieTimeline.fromScenes(movie.scenes);

    final scenes = <Map<String, dynamic>>[];
    for (final timing in timeline.scenes) {
      final scene = timing.scene;
      // A picture the app already uploaded is referenced by asset id; the
      // schema allows only one of the two, so the URL is left out then.
      final imageAssetId = sceneImageAssetIds[scene.index] ?? '';
      scenes.add({
        'index': scene.index,
        'title': scene.title,
        'description': scene.description,
        'durationMs': timing.durationMs,
        'imageUrl': imageAssetId.isEmpty ? scene.imageUrl : '',
        'imageAssetId': imageAssetId,
        'camera': scene.camera.id,
        'transition': scene.transition.id,
        'characters': [
          for (final member in scene.characters)
            _character(
              member,
              characters[member.characterId],
              portraitAssetIds[member.characterId] ?? '',
            ),
        ],
        'dialogue': [
          for (final line in scene.dialogue)
            {
              'characterId': line.characterId,
              'characterName': line.characterName,
              'text': line.text,
              'startMs': line.startMs,
              'durationMs': line.durationMs,
              'expression': _expression(line.expression),
            },
        ],
      });
    }

    return {
      'schemaVersion': schemaVersion,
      'movieId': movie.id,
      'title': movie.title,
      'output': {
        'width': profile.width,
        'height': profile.height,
        'fps': MovieRenderProfile.fps,
        'videoBitrateKbps': profile.videoKbps,
      },
      'scenes': scenes,
      'subtitles': {
        'enabled': true,
        'fontScale': 1.0,
        'safeArea': 0.085,
        'speakerNames': true,
      },
      'audio': {
        'dialogueAssetId': dialogueMixAssetId,
        'dialogueVolume': 1.0,
        'musicAssetId': musicAssetId,
        'musicVolume': musicVolume,
        'duckMusicUnderDialogue': true,
        'narration': narration,
      },
    };
  }

  static Map<String, dynamic> _character(
    SceneCharacter member,
    AiCharacter? character,
    String portraitAssetId,
  ) {
    return {
      'characterId': member.characterId,
      'name': member.name.isEmpty ? (character?.name ?? '') : member.name,
      'category': character?.category ?? 'human',
      'portraitUrl': portraitAssetId.isEmpty ? (character?.imageUrl ?? '') : '',
      'portraitAssetId': portraitAssetId,
      'slot': member.slot.id,
      'scale': member.scale,
      'expression': _expression(member.expression),
    };
  }

  static Map<String, dynamic> _expression(dynamic expression) {
    return {
      'emotion': expression.emotion.id as String,
      'action': expression.gesture.id as String,
      'intensity': expression.intensity as double,
    };
  }
}
