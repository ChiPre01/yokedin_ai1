import 'package:flutter_test/flutter_test.dart';
import 'package:yoked_in/ai/characters/character_model.dart';
import 'package:yoked_in/ai/characters/expression/character_expression.dart';
import 'package:yoked_in/ai/movies/models/movie_model.dart';
import 'package:yoked_in/ai/movies/models/movie_scene.dart';
import 'package:yoked_in/ai/movies/services/movie_render_manifest.dart';

AiCharacter _character({
  required String id,
  required String name,
  String category = 'human',
  String imageUrl = 'https://media.example.com/portrait.png',
}) {
  return AiCharacter(
    id: id,
    ownerUid: 'owner-1',
    name: name,
    category: category,
    role: 'companion',
    description: '',
    appearance: '',
    personality: '',
    backstory: '',
    interests: const [],
    speakingStyle: '',
    language: 'English',
    imagePrompt: '',
    imageKey: '',
    imageUrl: imageUrl,
    visibility: 'private',
  );
}

MovieModel _movie() {
  return MovieModel(
    id: 'movie-1',
    ownerUid: 'owner-1',
    title: 'Rooftop',
    description: '',
    idea: '',
    characterIds: const ['mia', 'rex'],
    length: MovieLength.standard,
    status: MovieStatus.ready,
    scenes: [
      MovieScene(
        index: 0,
        title: 'Rooftop',
        description: '',
        durationMs: 5000,
        imageUrl: 'https://media.example.com/scene0.png',
        camera: MovieCameraMove.zoomIn,
        transition: MovieTransition.fade,
        characters: [
          const SceneCharacter(
            characterId: 'mia',
            name: 'Mia',
            slot: SceneSlot.left,
            scale: 1.0,
            expression: CharacterExpression(
              emotion: CharacterEmotion.happy,
              gesture: CharacterGesture.wave,
              intensity: 0.8,
            ),
          ),
        ],
        dialogue: const [
          MovieDialogueLine(
            characterId: 'mia',
            characterName: 'Mia',
            text: 'Every city looks softer from up here.',
            startMs: 320,
            durationMs: 3000,
          ),
        ],
      ),
      MovieScene(
        index: 1,
        title: 'Market',
        description: '',
        durationMs: 3000,
        imageUrl: 'https://media.example.com/scene1.png',
        camera: MovieCameraMove.panLeft,
        transition: MovieTransition.dissolve,
        characters: [
          const SceneCharacter(
            characterId: 'rex',
            name: 'Rex',
            slot: SceneSlot.backRight,
            scale: 0.9,
          ),
        ],
      ),
    ],
  );
}

void main() {
  final characters = {
    'mia': _character(id: 'mia', name: 'Mia'),
    'rex': _character(id: 'rex', name: 'Rex', category: 'animal'),
  };

  test('builds a schemaVersion 1 manifest from the movie timeline', () {
    final manifest = MovieRenderManifest.build(
      movie: _movie(),
      characters: characters,
      profile: MovieRenderProfile.high,
      dialogueMixAssetId: 'abc123def456',
    );

    expect(manifest['schemaVersion'], 1);
    expect(manifest['movieId'], 'movie-1');
    expect(manifest['title'], 'Rooftop');

    final output = manifest['output'] as Map<String, dynamic>;
    expect(output['width'], 1280);
    expect(output['height'], 720);
    expect(output['fps'], 24);

    final scenes = manifest['scenes'] as List;
    expect(scenes.length, 2);

    // Durations come from MovieTimeline, not from a second calculation.
    expect((scenes[0] as Map)['durationMs'], 5000);
    expect((scenes[1] as Map)['durationMs'], 3000);

    expect((scenes[0] as Map)['camera'], 'zoom_in');
    expect((scenes[1] as Map)['transition'], 'dissolve');
    expect(
        (scenes[0] as Map)['imageUrl'], 'https://media.example.com/scene0.png');

    final mirror = (scenes[0] as Map)['characters'] as List;
    expect(mirror.length, 1);
    expect((mirror[0] as Map)['characterId'], 'mia');
    expect((mirror[0] as Map)['portraitUrl'],
        'https://media.example.com/portrait.png');
    expect((mirror[0] as Map)['expression']['emotion'], 'happy');
    expect((mirror[0] as Map)['expression']['action'], 'wave');

    final lines = (scenes[0] as Map)['dialogue'] as List;
    expect((lines[0] as Map)['startMs'], 320);
    expect((lines[0] as Map)['durationMs'], 3000);
    expect((lines[0] as Map)['text'], 'Every city looks softer from up here.');

    final audio = manifest['audio'] as Map<String, dynamic>;
    expect(audio['dialogueAssetId'], 'abc123def456');
  });

  test('omits media that is not available instead of inventing a value', () {
    final movie = _movie();
    final manifest = MovieRenderManifest.build(
      movie: movie,
      characters: const {},
      profile: MovieRenderProfile.balanced,
    );

    final scenes = manifest['scenes'] as List;
    final mirror = ((scenes[0] as Map)['characters'] as List).first as Map;
    expect(mirror['portraitUrl'], '');
    expect(mirror['name'], 'Mia');
    expect((manifest['audio'] as Map)['dialogueAssetId'], '');
  });

  test('carries music and narration when the caller supplies them', () {
    final manifest = MovieRenderManifest.build(
      movie: _movie(),
      characters: characters,
      profile: MovieRenderProfile.batterySaver,
      musicAssetId: 'ffffff000000',
      musicVolume: 0.2,
      narration: [
        {
          'text': 'A small movie.',
          'startMs': 1500,
          'audioAssetId': 'narr00000001'
        },
      ],
    );

    final audio = manifest['audio'] as Map<String, dynamic>;
    expect(audio['musicAssetId'], 'ffffff000000');
    expect(audio['musicVolume'], 0.2);
    expect((audio['narration'] as List).length, 1);

    final output = manifest['output'] as Map<String, dynamic>;
    expect(output['width'], 640);
    expect(output['height'], 360);
  });
}
