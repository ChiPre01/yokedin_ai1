import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yoked_in/ai/movies/delivery/movie_files.dart';
import 'package:yoked_in/ai/movies/models/movie_model.dart';
import 'package:yoked_in/ai/movies/screens/movie_creation_screen.dart';
import 'package:yoked_in/ai/movies/screens/movie_export_screen.dart';
import 'package:yoked_in/ai/movies/screens/movie_player_screen.dart';
import 'package:yoked_in/ai/movies/screens/movie_screenplay_screen.dart';
import 'package:yoked_in/ai/movies/screens/movie_storyboard_screen.dart';
import 'package:yoked_in/ai/movies/services/movies_service.dart';
import 'package:yoked_in/ai/movies/widgets/movie_ui.dart';
import 'package:yoked_in/helper/navigation_helper.dart';
import 'package:yoked_in/studio/project/studio_project_store.dart';
import 'package:yoked_in/studio/screens/studio_editor_screen.dart';
import 'package:yoked_in/studio/services/studio_import_service.dart';
import 'package:yoked_in/widgets/cloudflare_media_image.dart';
import 'package:yoked_in/theme/app_theme.dart';

/// Movie Studio home: start a movie, or continue one that is already saved.
class MovieStudioScreen extends ConsumerWidget {
  const MovieStudioScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final movies = ref.watch(moviesStreamProvider);

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: AppColors.background,
        elevation: 0,
        title:  Text(
          'Storyteller Studio',
          style: TextStyle(fontWeight: FontWeight.w600, color: AppColors.text),
        ),
        iconTheme:  IconThemeData(color: AppColors.text),
      ),
      body: RefreshIndicator(
        onRefresh: () async => ref.invalidate(moviesStreamProvider),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(18, 16, 18, 28),
          children: [
            _CreateCard(
              onTap: () => NavigationHelper.push(
                context,
                const MovieCreationScreen(),
              ),
            ),
            const SizedBox(height: 22),
             Text(
              'Your stories',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: AppColors.text,
              ),
            ),
            const SizedBox(height: 10),
            movies.when(
              loading: () => const Padding(
                padding: EdgeInsets.symmetric(vertical: 40),
                child: Center(child: CircularProgressIndicator()),
              ),
              error: (error, _) => MovieNotice(
                icon: Icons.error_outline,
                title: 'Your stories could not be loaded',
                message: '$error',
              ),
              data: (list) {
                if (list.isEmpty) {
                  return const MovieNotice(
                    icon: Icons.movie_filter_outlined,
                    title: 'No stories yet',
                    message: 'Describe an idea, pick your characters and '
                        'Storyteller Studio will write, illustrate and render '
                        'it on this device.',
                  );
                }

                return Column(
                  children: [
                    for (final movie in list)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: _MovieCard(
                          movie: movie,
                          onTap: () => _open(context, movie),
                          onDelete: () => _delete(context, ref, movie),
                          onEdit: () => _editInStudio(context, movie),
                        ),
                      ),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  void _open(BuildContext context, MovieModel movie) {
    // Each status opens the screen where the user left off, so a resumed movie
    // never restarts from the beginning.
    switch (movie.status) {
      case MovieStatus.draft:
        NavigationHelper.push(
          context,
          MovieCreationScreen(existing: movie),
        );
        return;
      case MovieStatus.script:
        NavigationHelper.push(
          context,
          MovieScreenplayScreen(movieId: movie.id),
        );
        return;
      case MovieStatus.scenes:
      case MovieStatus.voices:
        NavigationHelper.push(
          context,
          MovieStoryboardScreen(movieId: movie.id),
        );
        return;
      case MovieStatus.ready:
      case MovieStatus.rendering:
      case MovieStatus.failed:
        NavigationHelper.push(
          context,
          MovieExportScreen(movieId: movie.id),
        );
        return;
      case MovieStatus.done:
        NavigationHelper.push(
          context,
          MoviePlayerScreen(movieId: movie.id),
        );
        return;
    }
  }

  /// Opens the same scenes as an editable Studio project.
  ///
  /// The scene pictures are the ones this movie already produced; their local
  /// copies and the dialogue timing are handed to the editor, which then works
  /// entirely offline.
  Future<void> _editInStudio(BuildContext context, MovieModel movie) async {
    if (movie.readySceneCount == 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Illustrate at least one scene before editing this story in Studio.',
          ),
        ),
      );
      return;
    }

    final messenger = ScaffoldMessenger.of(context);
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const AlertDialog(
        content: Row(
          children: [
            SizedBox(
              height: 18,
              width: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            SizedBox(width: 14),
            Expanded(child: Text('Preparing the scenes for Studio…')),
          ],
        ),
      ),
    );

    try {
      final importer = StudioImportService();
      final project = await StudioMovieBridge.createProject(
        movie: movie,
        importer: importer,
      );
      await createStudioProjectStore().save(project);

      if (!context.mounted) return;
      Navigator.of(context).pop();
      NavigationHelper.push(context, StudioEditorScreen(project: project));
    } catch (error) {
      if (!context.mounted) return;
      Navigator.of(context).pop();
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            error is StateError
                ? error.message
                : 'The story could not be opened in Studio: $error',
          ),
        ),
      );
    }
  }

  Future<void> _delete(
    BuildContext context,
    WidgetRef ref,
    MovieModel movie,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete this story?'),
        content: Text(
          '“${movie.title}” and its screenplay will be removed from your '
          'account. Any saved video file on this device is deleted too.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Keep'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Delete', style: TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    if (movie.export.path.isNotEmpty) {
      await MovieFiles.delete(movie.export.path);
    }

    await ref.read(moviesServiceProvider).deleteMovie(movie.id);
  }
}

class _CreateCard extends StatelessWidget {
  const _CreateCard({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppColors.primary,
      borderRadius: BorderRadius.circular(22),
      child: InkWell(
        borderRadius: BorderRadius.circular(22),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Row(
            children: [
              Container(
                height: 52,
                width: 52,
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: const Icon(
                  Icons.movie_creation_outlined,
                  color: Colors.white,
                  size: 28,
                ),
              ),
              const SizedBox(width: 16),
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Create a story',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    SizedBox(height: 4),
                    Text(
                      'A short animated story with your AI characters, '
                      'rendered on your own device.',
                      style: TextStyle(
                        color: Colors.white70,
                        fontSize: 13,
                        height: 1.3,
                      ),
                    ),
                  ],
                ),
              ),
              const Icon(Icons.chevron_right, color: Colors.white70),
            ],
          ),
        ),
      ),
    );
  }
}

class _MovieCard extends StatelessWidget {
  const _MovieCard({
    required this.movie,
    required this.onTap,
    required this.onDelete,
    required this.onEdit,
  });

  final MovieModel movie;
  final VoidCallback onTap;
  final VoidCallback onDelete;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    final thumbnail = movie.thumbnailUrl;

    return Material(
      color: AppColors.surface,
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: SizedBox(
                  width: 86,
                  height: 58,
                  child: thumbnail.isEmpty
                      ? Container(
                          color: AppColors.primary.withValues(alpha: 0.10),
                          child: Icon(
                            Icons.movie_outlined,
                            color: AppColors.primary.withValues(alpha: 0.32),
                          ),
                        )
                      : CloudflareMediaImage(
                          imageUrl: thumbnail,
                          width: 86,
                          height: 58,
                          cacheWidth: 240,
                        ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            movie.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style:  TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              color: AppColors.text,
                            ),
                          ),
                        ),
                        if (movie.status == MovieStatus.done)
                          Icon(
                            Icons.play_circle_fill,
                            color: AppColors.primary,
                            size: 22,
                          ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      _subtitleFor(movie),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.3,
                        color: AppColors.muted,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        MovieStatusChip(status: movie.status),
                        const SizedBox(width: 8),
                        if (movie.scenes.isNotEmpty)
                          Expanded(
                            child: Text(
                              '${movie.readySceneCount}/${movie.scenes.length} '
                              'scenes',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11,
                                color: AppColors.muted,
                              ),
                            ),
                          )
                        else
                          const Spacer(),
                        if (movie.readySceneCount > 0)
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(),
                            tooltip: 'Edit in Creator Editor',
                            onPressed: onEdit,
                            icon: Icon(
                              Icons.content_cut,
                              size: 19,
                              color: AppColors.primary.withValues(alpha: 0.55),
                            ),
                          ),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(),
                          onPressed: onDelete,
                          icon: Icon(
                            Icons.delete_outline,
                            size: 19,
                            color: AppColors.muted,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  static String _subtitleFor(MovieModel movie) {
    switch (movie.status) {
      case MovieStatus.draft:
        return 'Draft — finish the screenplay';
      case MovieStatus.script:
        return 'Screenplay ready to review';
      case MovieStatus.scenes:
      case MovieStatus.voices:
        return '${movie.readySceneCount} of ${movie.scenes.length} scenes '
            'illustrated';
      case MovieStatus.ready:
        return 'Ready to render';
      case MovieStatus.rendering:
        return 'Rendering was interrupted — open to resume';
      case MovieStatus.failed:
        return movie.error.isEmpty ? 'Export failed' : movie.error;
      case MovieStatus.done:
        return movie.export.hasAudio
            ? 'Finished · with character voices'
            : 'Finished · silent with subtitles';
    }
  }
}
