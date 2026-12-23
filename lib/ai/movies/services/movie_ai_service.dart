import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
import 'package:yoked_in/ai/characters/character_model.dart';
import 'package:yoked_in/ai/config/ai_config.dart';
import 'package:yoked_in/ai/movies/models/movie_model.dart';
import 'package:yoked_in/ai/movies/models/movie_scene.dart';
import 'package:yoked_in/ai/movies/models/movie_screenplay.dart';
import 'package:yoked_in/services/cloudflare_media_service.dart';
import 'package:yoked_in/services/network_http_client.dart';

final movieAiServiceProvider = Provider<MovieAiService>((ref) {
  return MovieAiService();
});

/// A movie-generation failure with a message the UI can show as-is.
class MovieAiException implements Exception {
  const MovieAiException(
    this.message, {
    this.isDailyLimit = false,
    this.isNotConfigured = false,
  });

  final String message;
  final bool isDailyLimit;
  final bool isNotConfigured;

  @override
  String toString() => message;
}

/// One scene image the Worker produced.
class SceneImageResult {
  const SceneImageResult({required this.key, required this.url});

  final String key;
  final String url;
}

/// Progress for a multi-scene generation run.
class SceneGenerationProgress {
  const SceneGenerationProgress({
    required this.done,
    required this.total,
    this.currentScene,
  });

  final int done;
  final int total;
  final int? currentScene;

  double get fraction => total <= 0 ? 0 : done / total;
}

/// Talks to the Worker's movie endpoints.
///
/// Same contract as the character endpoints: the Firebase ID token is verified
/// server-side, provider keys never reach the app, and quotas are reserved by the
/// Worker rather than trusted from here.
class MovieAiService {
  MovieAiService({http.Client? client, String? baseUrl})
      : _client = client ?? workerHttpClient,
        _baseUrl = baseUrl ?? AIConfig.workerBaseUrl;

  final http.Client _client;
  final String _baseUrl;

  /// Reference pictures are sent to the image model, which rejects anything at
  /// or above 512 px on either side, so portraits are scaled down to fit inside
  /// this box first. Fitting the long side (not just the width) is what keeps a
  /// tall portrait from arriving as something like 384x514 and being rejected.
  static const int sceneReferenceMaxDimension = 448;

  /// The Worker accepts at most this many reference pictures per scene.
  static const int maxSceneReferences = 3;

  // -------------------------------------------------------------------
  // Screenplay
  // -------------------------------------------------------------------

  /// Asks the Worker for a structured screenplay.
  ///
  /// Only the selected characters are described here, and the Worker passes the
  /// same restriction to the model, so the result cannot quietly invent a cast.
  Future<MovieScreenplay> generateScreenplay({
    required String idea,
    required MovieLength length,
    required List<AiCharacter> characters,
    String? manualScript,
  }) async {
    if (idea.trim().length < 8) {
      throw const MovieAiException(
        'Describe the movie in a little more detail first.',
      );
    }
    if (characters.isEmpty) {
      throw const MovieAiException(
        'Choose at least one character for this movie.',
      );
    }

    final response = await _invoke(
      AIConfig.movieScriptPath,
      {
        'idea': idea.trim(),
        'length': length.id,
        'maxScenes': length.maxScenes,
        if (manualScript != null && manualScript.trim().isNotEmpty)
          'manualScript': manualScript.trim(),
        'characters': [
          for (final character in characters.take(4))
            {
              'id': character.id,
              'name': character.name,
              'category': character.category,
              'role': character.role,
              'appearance': character.appearance,
              'personality': character.personality,
              'speakingStyle': character.speakingStyle,
              'language': character.language,
            },
        ],
        'allowedCharacterIds': characters.map((c) => c.id).toList(),
      },
      AIConfig.movieScriptTimeout,
    );

    return MovieScreenplay.fromJson(
      response['screenplay'],
      allowedCharacterIds: characters.map((c) => c.id).toList(),
      length: length,
      characterNames: {
        for (final character in characters) character.id: character.name,
      },
    );
  }

  // -------------------------------------------------------------------
  // Scene images
  // -------------------------------------------------------------------

  /// Uploads one downscaled reference portrait per selected character.
  ///
  /// This is the safe improvement the validation report asked for: the portrait
  /// model's 512 px reference limit is real, so instead of lowering character
  /// identity or changing portrait generation, a movie keeps its own small
  /// copies under `{uid}/movies/{movieId}/`. Scene images then use the existing
  /// reference-aware FLUX path and keep the same face across scenes.
  ///
  /// Returns keys by character id. A character whose portrait cannot be
  /// prepared is simply absent, and the scene prompt still describes them.
  Future<Map<String, String>> prepareCharacterReferences({
    required String movieId,
    required List<AiCharacter> characters,
  }) async {
    final media = CloudflareMediaService.instance;
    final keys = <String, String>{};

    for (final character in characters.take(maxSceneReferences)) {
      if (character.imageUrl.trim().isEmpty) continue;

      try {
        final bytes = await media.downloadMedia(character.imageUrl);
        final small = await _downscaleToPng(
          bytes,
          sceneReferenceMaxDimension,
        );
        if (small == null) continue;

        final name = 'ref-${character.id}.png';
        final upload = await media.uploadFile(
          XFile.fromData(
            small,
            name: name,
            mimeType: 'image/png',
          ),
          purpose: 'movie',
          movieId: movieId,
        );

        final key = (upload['key'] ?? '').toString();
        if (key.isNotEmpty) keys[character.id] = key;
      } catch (error) {
        debugPrint(
          'Movie reference for ${character.id} could not be prepared: $error',
        );
      }
    }

    return keys;
  }

  /// Generates one scene image.
  Future<SceneImageResult> generateSceneImage({
    required String movieId,
    required int sceneIndex,
    required String prompt,
    List<String> referenceKeys = const [],
  }) async {
    final response = await _invoke(
      AIConfig.movieScenePath,
      {
        'movieId': movieId,
        'sceneIndex': sceneIndex,
        'prompt': prompt,
        if (referenceKeys.isNotEmpty)
          'referenceKeys': referenceKeys.take(maxSceneReferences).toList(),
      },
      AIConfig.movieSceneTimeout,
    );

    final key = (response['key'] ?? '').toString();
    final url = (response['url'] ?? '').toString();

    if (key.isEmpty || url.isEmpty) {
      throw const MovieAiException(
        'The scene picture came back without a file. Please try again.',
      );
    }

    return SceneImageResult(key: key, url: url);
  }

  /// Generates every scene that does not have a picture yet.
  ///
  /// Successful scenes are saved as they arrive through [onSceneReady], so a
  /// failure halfway through never costs the scenes that already worked and a
  /// retry only asks for the missing ones.
  Future<List<MovieScene>> generateScenes({
    required String movieId,
    required MovieModel movie,
    required Map<String, AiCharacter> characters,
    Map<String, String> referenceKeys = const {},
    void Function(MovieScene scene)? onSceneReady,
    void Function(SceneGenerationProgress progress)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final scenes = [...movie.scenes]
      ..sort((a, b) => a.index.compareTo(b.index));

    final pending = scenes
        .where((scene) => scene.imageStatus != SceneImageStatus.ready)
        .toList();

    var done = 0;

    for (final scene in pending) {
      if (isCancelled?.call() == true) break;

      onProgress?.call(
        SceneGenerationProgress(
          done: done,
          total: pending.length,
          currentScene: scene.index,
        ),
      );

      final prompt = buildScenePrompt(
        movie: movie,
        scene: scene,
        characters: characters,
      );

      final keys = <String>[
        for (final character in scene.characters)
          if (referenceKeys[character.characterId] != null)
            referenceKeys[character.characterId]!,
      ];

      try {
        final image = await generateSceneImage(
          movieId: movieId,
          sceneIndex: scene.index,
          prompt: prompt,
          referenceKeys: keys,
        );

        final ready = scene.copyWith(
          imageKey: image.key,
          imageUrl: image.url,
          imageStatus: SceneImageStatus.ready,
          imagePrompt: prompt,
          imageError: '',
        );

        _replace(scenes, ready);
        onSceneReady?.call(ready);
      } catch (error) {
        final message = error is MovieAiException
            ? error.message
            : 'This scene could not be generated. Please try again.';

        final failed = scene.copyWith(
          imageStatus: SceneImageStatus.failed,
          imagePrompt: prompt,
          imageError: message,
        );

        _replace(scenes, failed);
        onSceneReady?.call(failed);

        // A daily limit or a missing configuration will hit every remaining
        // scene too, so the run stops and the user keeps the successes.
        if (error is MovieAiException &&
            (error.isDailyLimit || error.isNotConfigured)) {
          rethrow;
        }
      }

      done += 1;
      onProgress?.call(
        SceneGenerationProgress(done: done, total: pending.length),
      );
    }

    return scenes;
  }

  void _replace(List<MovieScene> scenes, MovieScene updated) {
    for (var index = 0; index < scenes.length; index += 1) {
      if (scenes[index].index == updated.index) {
        scenes[index] = updated;
        return;
      }
    }
    scenes.add(updated);
  }

  // -------------------------------------------------------------------
  // Prompts
  // -------------------------------------------------------------------

  /// Builds the image prompt for one scene.
  ///
  /// Identity is carried two ways: the reference portraits sent with the
  /// request, and the same appearance text in every prompt. Neither alone is
  /// reliable, together they keep a character recognisable from scene to scene.
  static String buildScenePrompt({
    required MovieModel movie,
    required MovieScene scene,
    required Map<String, AiCharacter> characters,
  }) {
    final design = <String>[];

    for (final member in scene.characters) {
      final character = characters[member.characterId];
      if (character == null) continue;

      final appearance = character.appearance.trim().replaceAll('\n', ' ');
      design.add(
        '${character.name}: ${appearance.isEmpty ? character.description.trim() : appearance}',
      );
    }

    // The scene description carries the action and the body movement the
    // screenplay planned, so the picture shows the story and not a pose.
    final movement = <String>[
      for (final member in scene.characters)
        if (!member.expression.gesture.isNone)
          '${member.name} ${member.expression.gesture.label.toLowerCase()}',
    ];

    final spoken = <String>[
      for (final line in scene.dialogue)
        '${line.characterName}: "${line.text}"',
    ];

    final parts = <String>[
      'Cinematic film still from the short story "${movie.title}".',
      'Scene ${scene.index + 1}: ${scene.description.trim()}',
      if (movement.isNotEmpty) 'Body movement: ${movement.join(', ')}.',
      if (spoken.isNotEmpty) 'They are saying: ${spoken.join(' / ')}.',
      if (design.isNotEmpty)
        'Same people as the reference pictures (same face and identity), '
            'but their clothes and styling fit this scene: ${design.join(' | ')}.',
      'Wide 16:9 composition, eye-level camera, soft cinematic lighting, '
          'shallow depth of field, consistent colour grade.',
      'No text, no subtitles, no letterboxing, no watermark.',
    ];

    // Single write of the full prompt so the Worker's own limit applies to a
    // real value rather than a value assembled in two places.
    return parts.where((part) => part.trim().isNotEmpty).join(' ');
  }

  // -------------------------------------------------------------------
  // Transport
  // -------------------------------------------------------------------

  Future<Map<String, dynamic>> _invoke(
    String path,
    Map<String, dynamic> payload,
    Duration timeout,
  ) async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) {
      throw const MovieAiException(
        'Please sign in again to make a movie.',
      );
    }

    var token = await user.getIdToken();
    if (token == null || token.isEmpty) {
      throw const MovieAiException('Please sign in again to make a movie.');
    }

    var response = await _post(path, payload, token, timeout);

    if (response.statusCode == 401) {
      token = await user.getIdToken(true);
      if (token == null || token.isEmpty) {
        throw const MovieAiException('Please sign in again to make a movie.');
      }
      response = await _post(path, payload, token, timeout);
    }

    return _decode(response);
  }

  Future<http.Response> _post(
    String path,
    Map<String, dynamic> payload,
    String token,
    Duration timeout,
  ) async {
    try {
      return await _client
          .post(
            Uri.parse('$_baseUrl$path'),
            headers: {
              'Authorization': 'Bearer $token',
              'Content-Type': 'application/json',
            },
            body: jsonEncode(payload),
          )
          .timeout(timeout + AIConfig.callTimeoutGrace);
    } on TimeoutException {
      throw MovieAiException(
        'That took longer than ${timeout.inSeconds} seconds and was '
        'cancelled. Please try again.',
      );
    } catch (error) {
      debugPrint('Movie request to $path failed: $error');
      throw const MovieAiException(
        'Could not reach the AI service. Check your connection and try again.',
      );
    }
  }

  Map<String, dynamic> _decode(http.Response response) {
    Map<String, dynamic> body = const <String, dynamic>{};
    if (response.body.isNotEmpty) {
      try {
        final decoded = jsonDecode(response.body);
        if (decoded is Map) body = Map<String, dynamic>.from(decoded);
      } catch (_) {
        // Handled by the status checks below.
      }
    }

    final status = response.statusCode;
    if (status >= 200 && status < 300) {
      if (body.isEmpty) {
        throw const MovieAiException(
          'The AI service returned an unexpected response. Please try again.',
        );
      }
      return body;
    }

    final error = body['error'];
    String? code;
    String? message;

    if (error is Map) {
      code = (error['code'] ?? '').toString();
      message = (error['message'] ?? '').toString().trim();
    } else if (error is String) {
      message = error.trim();
    }

    debugPrint(
      'Movie request failed (HTTP $status, code ${code ?? "unknown"})',
    );

    throw MovieAiException(
      message == null || message.isEmpty
          ? _defaultMessage(status)
          : message,
      isDailyLimit: code == 'DAILY_LIMIT' || code == 'DAILY_SCENE_LIMIT',
      isNotConfigured: code == 'AI_NOT_CONFIGURED',
    );
  }

  String _defaultMessage(int status) {
    switch (status) {
      case 400:
      case 422:
        return 'The movie request was rejected. Please change the idea and try '
            'again.';
      case 401:
        return 'Please sign in again to make a movie.';
      case 429:
        return 'That is a lot of movie requests in a short time. Please wait a '
            'moment and try again.';
      case 503:
        return 'Movie generation is not available right now. Please try again '
            'later.';
      default:
        return 'The movie request failed. Please try again.';
    }
  }

  /// Scales [bytes] so neither side exceeds [maxDimension] and re-encodes it
  /// as PNG, keeping the aspect ratio.
  ///
  /// Returns null when the picture cannot be read, so a reference is skipped
  /// rather than sent at a size the image model will reject.
  Future<Uint8List?> _downscaleToPng(Uint8List bytes, int maxDimension) async {
    ui.Image? image;
    try {
      image = await _decodeScaled(bytes);

      // Scale the long side, not just the width: a 3:4 portrait bounded only by
      // its width comes out taller than [maxDimension] and the model rejects
      // it. Small pictures are re-encoded as they are rather than upscaled.
      final longSide = math.max(image.width, image.height);
      if (longSide > maxDimension) {
        final scale = maxDimension / longSide;
        final width = math.max(1, (image.width * scale).round());
        final height = math.max(1, (image.height * scale).round());
        image.dispose();
        image = await _decodeScaled(bytes, width, height);
      }

      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      return data?.buffer.asUint8List(
        data.offsetInBytes,
        data.lengthInBytes,
      );
    } catch (error) {
      debugPrint('Reference portrait could not be downscaled: $error');
      return null;
    } finally {
      image?.dispose();
    }
  }

  /// Decodes [bytes], optionally resized to [width] by [height].
  Future<ui.Image> _decodeScaled(
    Uint8List bytes, [
    int? width,
    int? height,
  ]) async {
    final codec = await ui.instantiateImageCodec(
      bytes,
      targetWidth: width,
      targetHeight: height,
    );
    try {
      final frame = await codec.getNextFrame();
      return frame.image;
    } finally {
      codec.dispose();
    }
  }
}
