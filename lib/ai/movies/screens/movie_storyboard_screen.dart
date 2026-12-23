import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yoked_in/ai/characters/character_model.dart';
import 'package:yoked_in/ai/characters/characters_service.dart';
import 'package:yoked_in/ai/movies/models/movie_model.dart';
import 'package:yoked_in/ai/movies/models/movie_scene.dart';
import 'package:yoked_in/ai/movies/screens/movie_preview_screen.dart';
import 'package:yoked_in/ai/movies/services/movie_ai_service.dart';
import 'package:yoked_in/ai/movies/services/movies_service.dart';
import 'package:yoked_in/ai/movies/widgets/movie_ui.dart';
import 'package:yoked_in/helper/navigation_helper.dart';
import 'package:yoked_in/widgets/cloudflare_media_image.dart';
import 'package:yoked_in/theme/app_theme.dart';

/// Illustrates the approved screenplay, one scene at a time, resumably.
class MovieStoryboardScreen extends ConsumerStatefulWidget {
  const MovieStoryboardScreen({super.key, required this.movieId});

  final String movieId;

  @override
  ConsumerState<MovieStoryboardScreen> createState() =>
      _MovieStoryboardScreenState();
}

class _MovieStoryboardScreenState extends ConsumerState<MovieStoryboardScreen> {
  bool _busy = false;
  bool _cancelled = false;
  String _error = '';
  String _status = '';
  double _fraction = 0;

  /// Reference portraits are uploaded once per visit: the key is derived from
  /// the movie and character ids, so a second run overwrites the same object.
  Map<String, String> _references = {};

  @override
  Widget build(BuildContext context) {
    final movieAsync = ref.watch(movieStreamProvider(widget.movieId));

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: AppColors.background,
        elevation: 0,
        title:  Text(
          'Storyboard',
          style: TextStyle(fontWeight: FontWeight.w600, color: AppColors.text),
        ),
        iconTheme:  IconThemeData(color: AppColors.text),
      ),
      body: movieAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) => Center(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: MovieNotice(
              icon: Icons.error_outline,
              title: 'This story could not be loaded',
              message: '$error',
              color: Colors.red,
            ),
          ),
        ),
        data: (movie) {
          if (movie == null) {
            return const Center(child: Text('This story no longer exists.'));
          }
          return _body(movie);
        },
      ),
    );
  }

  Widget _body(MovieModel movie) {
    final scenes = [...movie.scenes]..sort((a, b) => a.index.compareTo(b.index));
    final ready = movie.readySceneCount;
    final total = scenes.length;

    return ListView(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 28),
      children: [
        MovieSectionHeading(
          title: movie.title,
          subtitle: '$ready of $total scenes illustrated. Each picture is made '
              'with AI and keeps your characters\' faces from the reference '
              'portraits.',
        ),
        const SizedBox(height: 12),
        if (_busy || _fraction > 0) ...[
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: LinearProgressIndicator(
              value: _fraction <= 0 ? null : _fraction.clamp(0.0, 1.0),
              minHeight: 7,
              backgroundColor: AppColors.primary.withValues(alpha: 0.10),
              color: AppColors.primary,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            _status,
            style: TextStyle(fontSize: 11.5, color: AppColors.muted),
          ),
          const SizedBox(height: 12),
        ],
        if (_error.isNotEmpty) ...[
          MovieNotice(
            icon: Icons.error_outline,
            title: 'Scene generation stopped',
            message: _error,
            color: Colors.red,
          ),
          const SizedBox(height: 12),
        ],
        for (final scene in scenes)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: _SceneTile(
              scene: scene,
              busy: _busy,
              onRetry: () => _generate(movie, only: {scene.index}),
            ),
          ),
        const SizedBox(height: 8),
        if (ready < total)
          MoviePrimaryButton(
            label: _busy
                ? 'Illustrating…'
                : ready == 0
                    ? 'Illustrate all scenes'
                    : 'Illustrate remaining ${total - ready} scenes',
            icon: Icons.auto_awesome,
            busy: _busy,
            onPressed: () => _generate(movie),
          )
        else
          MoviePrimaryButton(
            label: 'Continue to preview',
            icon: Icons.play_circle_outline,
            busy: _busy,
            onPressed: () => _continue(movie),
          ),
        const SizedBox(height: 10),
        if (_busy)
          TextButton.icon(
            onPressed: () => setState(() => _cancelled = true),
            icon: const Icon(Icons.stop_circle_outlined, size: 18),
            label: const Text('Stop after this scene'),
          ),
        if (movie.failedSceneCount > 0 && !_busy)
          Text(
            '${movie.failedSceneCount} scene(s) failed. Retrying one reuses '
            'every picture that already worked.',
            style: TextStyle(fontSize: 11.5, color: AppColors.muted),
          ),
      ],
    );
  }

  Future<void> _generate(MovieModel movie, {Set<int>? only}) async {
    setState(() {
      _busy = true;
      _cancelled = false;
      _error = '';
      _fraction = 0;
      _status = 'Preparing character references…';
    });

    final characters = ref.read(charactersStreamProvider).value ?? const [];
    final cast = _castFor(movie, characters);

    if (cast.isEmpty) {
      setState(() {
        _busy = false;
        _error = 'The characters in this story are no longer available.';
      });
      return;
    }

    final ai = ref.read(movieAiServiceProvider);
    final movies = ref.read(moviesServiceProvider);

    // A retry of one scene only re-runs that scene.
    final working = only == null
        ? movie
        : movie.copyWith(
            scenes: [
              for (final scene in movie.scenes)
                if (only.contains(scene.index))
                  scene.copyWith(imageStatus: SceneImageStatus.pending)
                else
                  scene,
            ],
          );

    try {
      if (_references.isEmpty) {
        _references = await ai.prepareCharacterReferences(
          movieId: movie.id,
          characters: cast,
        );
      }

      final message = await _runGeneration(
        ai: ai,
        movies: movies,
        movie: working,
        cast: cast,
      );

      if (message.isNotEmpty && mounted) {
        setState(() => _error = message);
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = error is MovieAiException
              ? error.message
              : 'The scenes could not be generated. Please try again.';
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _status = '';
        });
      }
    }
  }

  /// Runs the loop and persists each scene as soon as it is done.
  Future<String> _runGeneration({
    required MovieAiService ai,
    required MoviesService movies,
    required MovieModel movie,
    required List<AiCharacter> cast,
  }) async {
    var latest = movie;
    var failure = '';

    await ai.generateScenes(
      movieId: movie.id,
      movie: movie,
      characters: {for (final character in cast) character.id: character},
      referenceKeys: _references,
      isCancelled: () => _cancelled,
      onProgress: (progress) {
        if (!mounted) return;
        setState(() {
          _fraction = progress.total == 0
              ? 0
              : progress.done / progress.total;
          _status = progress.currentScene == null
              ? 'Finishing…'
              : 'Scene ${(progress.currentScene ?? 0) + 1} · '
                  '${progress.done} of ${progress.total} done';
        });
      },
      onSceneReady: (scene) async {
        latest = latest.withScene(scene);
        if (scene.imageStatus == SceneImageStatus.failed) {
          failure = scene.imageError;
        }

        await movies.update(movie.id, {
          'scenes': latest.scenes.map((item) => item.toMap()).toList(),
        });
      },
    );

    // The final status follows what is actually ready, so an interrupted run
    // still resumes at the right place.
    final derived = latest.withDerivedStatus();
    await movies.update(movie.id, {
      'scenes': derived.scenes.map((item) => item.toMap()).toList(),
      'status': derived.status.id,
      'posterKey': derived.scenes.isNotEmpty
          ? derived.scenes.first.imageKey
          : '',
      'posterUrl': derived.scenes.isNotEmpty
          ? derived.scenes.first.imageUrl
          : '',
    });

    return failure;
  }

  Future<void> _continue(MovieModel movie) async {
    await ref.read(moviesServiceProvider).update(movie.id, {
      'status': MovieStatus.ready.id,
      'error': '',
    });

    if (!mounted) return;
    NavigationHelper.pushReplacement(
      context,
      MoviePreviewScreen(movieId: movie.id),
    );
  }

  List<AiCharacter> _castFor(MovieModel movie, List<AiCharacter> characters) {
    final ids = movie.characterIds.toSet();
    return characters.where((character) => ids.contains(character.id)).toList();
  }
}

class _SceneTile extends StatelessWidget {
  const _SceneTile({
    required this.scene,
    required this.busy,
    required this.onRetry,
  });

  final MovieScene scene;
  final bool busy;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final ready = scene.imageStatus == SceneImageStatus.ready;

    return Container(
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(16),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AspectRatio(
            aspectRatio: 16 / 9,
            child: ready && scene.imageUrl.isNotEmpty
                ? CloudflareMediaImage(
                    imageUrl: scene.imageUrl,
                    width: double.infinity,
                    height: double.infinity,
                    cacheWidth: 720,
                  )
                : Container(
                    color: AppColors.primary.withValues(alpha: 0.10),
                    alignment: Alignment.center,
                    child: switch (scene.imageStatus) {
                      SceneImageStatus.failed => Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.broken_image_outlined,
                              color: Colors.red.shade300,
                            ),
                            const SizedBox(height: 6),
                            Padding(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 20),
                              child: Text(
                                scene.imageError.isEmpty
                                    ? 'This scene failed.'
                                    : scene.imageError,
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: Colors.red.shade400,
                                ),
                              ),
                            ),
                          ],
                        ),
                      SceneImageStatus.generating => const CircularProgressIndicator(),
                      _ => Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.image_outlined,
                              color: AppColors.primary.withValues(alpha: 0.32),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              'Not illustrated yet',
                              style: TextStyle(
                                fontSize: 11.5,
                                color: AppColors.primary.withValues(alpha: 0.32),
                              ),
                            ),
                          ],
                        ),
                    },
                  ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      'SCENE ${scene.index + 1}',
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 1.2,
                        color: AppColors.primary.withValues(alpha: 0.55),
                      ),
                    ),
                    const Spacer(),
                    if (!ready)
                      TextButton(
                        onPressed: busy ? null : onRetry,
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                        ),
                        child: Text(
                          scene.imageStatus == SceneImageStatus.failed
                              ? 'Retry'
                              : 'Generate',
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                  ],
                ),
                Text(
                  scene.title,
                  style:  TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w700,
                    color: AppColors.text,
                  ),
                ),
                if (scene.description.trim().isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    scene.description,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.35,
                      color: AppColors.muted,
                    ),
                  ),
                ],
                if (scene.dialogue.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    '${scene.dialogue.length} line(s) · '
                    '${formatMovieDuration(scene.resolvedDurationMs)}',
                    style: TextStyle(
                      fontSize: 11,
                      color: AppColors.muted,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
