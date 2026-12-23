import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yoked_in/ai/characters/character_model.dart';
import 'package:yoked_in/ai/characters/characters_service.dart';
import 'package:yoked_in/ai/movies/models/movie_model.dart';
import 'package:yoked_in/ai/movies/models/movie_scene.dart';
import 'package:yoked_in/ai/movies/screens/movie_storyboard_screen.dart';
import 'package:yoked_in/ai/movies/services/movie_ai_service.dart';
import 'package:yoked_in/ai/movies/services/movies_service.dart';
import 'package:yoked_in/ai/movies/widgets/movie_ui.dart';
import 'package:yoked_in/helper/navigation_helper.dart';
import 'package:yoked_in/theme/app_theme.dart';

/// Review the generated screenplay before spending any image generation on it.
class MovieScreenplayScreen extends ConsumerStatefulWidget {
  const MovieScreenplayScreen({super.key, required this.movieId});

  final String movieId;

  @override
  ConsumerState<MovieScreenplayScreen> createState() =>
      _MovieScreenplayScreenState();
}

class _MovieScreenplayScreenState
    extends ConsumerState<MovieScreenplayScreen> {
  bool _busy = false;
  String _error = '';

  @override
  Widget build(BuildContext context) {
    final movieAsync = ref.watch(movieStreamProvider(widget.movieId));

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: AppColors.background,
        elevation: 0,
        title:  Text(
          'Screenplay',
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
    final totalMs = scenes.fold<int>(0, (sum, s) => sum + s.resolvedDurationMs);

    return ListView(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 28),
      children: [
        Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(18),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      movie.title,
                      style:  TextStyle(
                        fontSize: 19,
                        fontWeight: FontWeight.w700,
                        color: AppColors.text,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Rename',
                    onPressed: _busy ? null : () => _rename(movie),
                    icon: const Icon(Icons.edit_outlined, size: 19),
                  ),
                ],
              ),
              if (movie.description.trim().isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  movie.description,
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.4,
                    color: AppColors.muted,
                  ),
                ),
              ],
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  _Pill(label: '${scenes.length} scenes'),
                  _Pill(label: movie.length.label),
                  _Pill(label: formatMovieDuration(totalMs)),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 18),
        const MovieSectionHeading(
          title: 'Scene by scene',
          subtitle: 'Edit anything that does not sound right, then approve. '
              'Approving locks the dialogue that the subtitles and voices use.',
        ),
        const SizedBox(height: 10),
        for (final scene in scenes)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: _SceneCard(
              scene: scene,
              onEdit: _busy ? null : () => _editScene(movie, scene),
            ),
          ),
        if (_error.isNotEmpty) ...[
          const SizedBox(height: 8),
          MovieNotice(
            icon: Icons.error_outline,
            title: 'Could not regenerate',
            message: _error,
            color: Colors.red,
          ),
        ],
        const SizedBox(height: 14),
        MoviePrimaryButton(
          label: _busy ? 'Working…' : 'Approve and illustrate scenes',
          icon: Icons.image_outlined,
          busy: _busy,
          onPressed: () => _approve(movie),
        ),
        const SizedBox(height: 10),
        OutlinedButton.icon(
          style: OutlinedButton.styleFrom(
            minimumSize: const Size.fromHeight(46),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
            ),
          ),
          onPressed: _busy ? null : () => _regenerate(movie),
          icon: const Icon(Icons.refresh, size: 18),
          label: const Text('Rewrite the screenplay'),
        ),
      ],
    );
  }

  Future<void> _approve(MovieModel movie) async {
    if (movie.scenes.isEmpty) return;

    setState(() => _busy = true);
    try {
      await ref.read(moviesServiceProvider).update(movie.id, {
        'status': MovieStatus.scenes.id,
        'error': '',
      });
      if (!mounted) return;
      NavigationHelper.pushReplacement(
        context,
        MovieStoryboardScreen(movieId: movie.id),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _rename(MovieModel movie) async {
    final controller = TextEditingController(text: movie.title);
    final value = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Story title'),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: 80,
          decoration: const InputDecoration(hintText: 'Title'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () =>
                Navigator.pop(dialogContext, controller.text.trim()),
            child: const Text('Save'),
          ),
        ],
      ),
    );

    if (value == null || value.isEmpty) return;
    await ref.read(moviesServiceProvider).update(movie.id, {'title': value});
  }

  Future<void> _editScene(MovieModel movie, MovieScene scene) async {
    final result = await showDialog<MovieScene>(
      context: context,
      builder: (dialogContext) => _SceneEditDialog(scene: scene),
    );

    if (result == null) return;

    final scenes = [
      for (final existing in movie.scenes)
        if (existing.index == result.index) result else existing,
    ];

    await ref.read(moviesServiceProvider).update(movie.id, {
      'scenes': scenes.map((item) => item.toMap()).toList(),
    });
  }

  Future<void> _regenerate(MovieModel movie) async {
    final ideaController = TextEditingController(text: movie.idea);

    final idea = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Rewrite the screenplay'),
        content: TextField(
          controller: ideaController,
          minLines: 3,
          maxLines: 5,
          maxLength: 600,
          decoration: const InputDecoration(
            hintText: 'Change the idea and the AI will rewrite every scene.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () =>
                Navigator.pop(dialogContext, ideaController.text.trim()),
            child: const Text('Rewrite'),
          ),
        ],
      ),
    );

    if (idea == null || idea.length < 8) return;

    final characters = ref.read(charactersStreamProvider).value ?? const [];
    final cast = _castFor(movie, characters);

    if (cast.isEmpty) {
      setState(() => _error = 'The characters in this story are no longer '
          'available.');
      return;
    }

    setState(() {
      _busy = true;
      _error = '';
    });

    try {
      final screenplay = await ref.read(movieAiServiceProvider).generateScreenplay(
            idea: idea,
            length: movie.length,
            characters: cast,
          );

      await ref.read(moviesServiceProvider).update(movie.id, {
        'title': screenplay.title,
        'description': screenplay.description,
        'idea': idea,
        'scenes': screenplay.scenes.map((scene) => scene.toMap()).toList(),
        'status': MovieStatus.script.id,
        'error': '',
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = error is MovieAiException
              ? error.message
              : 'The screenplay could not be rewritten.';
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  List<AiCharacter> _castFor(
    MovieModel movie,
    List<AiCharacter> characters,
  ) {
    final ids = movie.characterIds.toSet();
    return characters.where((character) => ids.contains(character.id)).toList();
  }
}

class _Pill extends StatelessWidget {
  const _Pill({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: AppColors.primary.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w600,
          color: AppColors.primary,
        ),
      ),
    );
  }
}

class _SceneCard extends StatelessWidget {
  const _SceneCard({required this.scene, this.onEdit});

  final MovieScene scene;
  final VoidCallback? onEdit;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(16),
      ),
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
              Text(
                formatMovieDuration(scene.resolvedDurationMs),
                style: TextStyle(fontSize: 11, color: AppColors.muted),
              ),
              IconButton(
                onPressed: onEdit,
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.edit_outlined, size: 17),
              ),
            ],
          ),
          Text(
            scene.title,
            style:  TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: AppColors.text,
            ),
          ),
          if (scene.description.trim().isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              scene.description,
              style: TextStyle(
                fontSize: 12.5,
                height: 1.4,
                color: AppColors.muted,
              ),
            ),
          ],
          if (scene.characters.isNotEmpty) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final character in scene.characters)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.surfaceAlt,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      character.name,
                      style: TextStyle(
                        fontSize: 11,
                        color: AppColors.muted,
                      ),
                    ),
                  ),
              ],
            ),
          ],
          if (scene.dialogue.isNotEmpty) ...[
            const SizedBox(height: 12),
            for (final line in scene.dialogue)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: RichText(
                  text: TextSpan(
                    style:  TextStyle(
                      fontSize: 13,
                      height: 1.4,
                      color: AppColors.text,
                    ),
                    children: [
                      TextSpan(
                        text: '${line.characterName}: ',
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                      TextSpan(text: line.text),
                      TextSpan(
                        text: '  (${line.expression.emotion.label})',
                        style: TextStyle(
                          fontSize: 11,
                          color: AppColors.muted,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
          const SizedBox(height: 4),
          Row(
            children: [
              Icon(
                Icons.videocam_outlined,
                size: 14,
                color: AppColors.muted,
              ),
              const SizedBox(width: 4),
              Text(
                '${scene.camera.label} · ${scene.transition.label} in',
                style: TextStyle(fontSize: 11, color: AppColors.muted),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Edits one scene's words without touching its timing or camera.
class _SceneEditDialog extends StatefulWidget {
  const _SceneEditDialog({required this.scene});

  final MovieScene scene;

  @override
  State<_SceneEditDialog> createState() => _SceneEditDialogState();
}

class _SceneEditDialogState extends State<_SceneEditDialog> {
  late final TextEditingController _title;
  late final TextEditingController _description;
  late final List<TextEditingController> _lines;

  @override
  void initState() {
    super.initState();
    _title = TextEditingController(text: widget.scene.title);
    _description = TextEditingController(text: widget.scene.description);
    _lines = [
      for (final line in widget.scene.dialogue)
        TextEditingController(text: line.text),
    ];
  }

  @override
  void dispose() {
    _title.dispose();
    _description.dispose();
    for (final controller in _lines) {
      controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scene = widget.scene;

    return AlertDialog(
      title: Text('Scene ${scene.index + 1}'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _title,
              decoration: const InputDecoration(labelText: 'Title'),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _description,
              minLines: 2,
              maxLines: 4,
              decoration: const InputDecoration(labelText: 'Action / setting'),
            ),
            const SizedBox(height: 14),
            for (var index = 0; index < _lines.length; index += 1) ...[
              Text(
                scene.dialogue[index].characterName,
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
              TextField(
                controller: _lines[index],
                minLines: 1,
                maxLines: 3,
                decoration: const InputDecoration(hintText: 'Dialogue'),
              ),
              const SizedBox(height: 10),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        TextButton(
          onPressed: () {
            Navigator.pop(
              context,
              MovieScene(
                index: scene.index,
                title: _title.text.trim().isEmpty
                    ? scene.title
                    : _title.text.trim(),
                description: _description.text.trim(),
                durationMs: scene.durationMs,
                characters: scene.characters,
                dialogue: [
                  for (var index = 0; index < scene.dialogue.length; index += 1)
                    if (_lines[index].text.trim().isNotEmpty)
                      MovieDialogueLine(
                        characterId: scene.dialogue[index].characterId,
                        characterName: scene.dialogue[index].characterName,
                        text: _lines[index].text.trim(),
                        expression: scene.dialogue[index].expression,
                      ),
                ],
                camera: scene.camera,
                transition: scene.transition,
                imageKey: scene.imageKey,
                imageUrl: scene.imageUrl,
                imageStatus: scene.imageStatus,
                imagePrompt: scene.imagePrompt,
                imageError: scene.imageError,
              ),
            );
          },
          child: const Text('Save'),
        ),
      ],
    );
  }
}
