import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:video_player/video_player.dart';
import 'package:yoked_in/ai/movies/delivery/movie_files.dart';
import 'package:yoked_in/ai/movies/models/movie_model.dart';
import 'package:yoked_in/ai/movies/screens/movie_export_screen.dart';
import 'package:yoked_in/ai/movies/screens/movie_video_source.dart';
import 'package:yoked_in/ai/movies/services/movie_export_cache.dart';
import 'package:yoked_in/ai/movies/services/movie_export_service.dart';
import 'package:yoked_in/ai/movies/services/movies_service.dart';
import 'package:yoked_in/ai/movies/voice/movie_voice_builder.dart';
import 'package:yoked_in/ai/movies/widgets/movie_ui.dart';
import 'package:yoked_in/helper/navigation_helper.dart';
import 'package:yoked_in/theme/app_theme.dart';

/// Plays the finished MP4 and manages the local copy.
class MoviePlayerScreen extends ConsumerStatefulWidget {
  const MoviePlayerScreen({super.key, required this.movieId});

  final String movieId;

  @override
  ConsumerState<MoviePlayerScreen> createState() => _MoviePlayerScreenState();
}

class _MoviePlayerScreenState extends ConsumerState<MoviePlayerScreen> {
  VideoPlayerController? _controller;
  bool _loading = true;
  String _error = '';
  String _source = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void dispose() {
    disposeMovieVideoController(_controller);
    super.dispose();
  }

  Future<void> _load() async {
    final movie = ref.read(movieStreamProvider(widget.movieId)).value;
    if (movie == null) {
      setState(() {
        _loading = false;
        _error = 'This story could not be loaded.';
      });
      return;
    }

    final bytes = MovieExportCache.get(movie.id);
    final path = movie.export.path;

    final controller = await createMovieVideoController(
      path: path,
      bytes: bytes,
    );

    if (!mounted) {
      if (controller != null) disposeMovieVideoController(controller);
      return;
    }

    setState(() {
      _controller = controller;
      _loading = false;
      _source = path.isNotEmpty
          ? path.split(RegExp(r'[\\/]')).last
          : bytes != null
              ? 'Browser session'
              : '';
      _error = controller == null
          ? 'The video file is not available. It may have been removed from '
              'this device, or the browser session was reloaded.'
          : '';
    });
  }

  @override
  Widget build(BuildContext context) {
    final movieAsync = ref.watch(movieStreamProvider(widget.movieId));

    return Scaffold(
      backgroundColor: const Color(0xFF12121A),
      appBar: AppBar(
        backgroundColor: const Color(0xFF12121A),
        elevation: 0,
        foregroundColor: Colors.white,
        title: Text(
          movieAsync.value?.title ?? 'Story',
          style: const TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w600,
            color: Colors.white,
          ),
        ),
      ),
      body: movieAsync.when(
        loading: () => const Center(
          child: CircularProgressIndicator(color: Colors.white),
        ),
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
            return const Center(
              child: Text(
                'This story no longer exists.',
                style: TextStyle(color: Colors.white70),
              ),
            );
          }
          return _body(movie);
        },
      ),
    );
  }

  Widget _body(MovieModel movie) {
    final controller = _controller;

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(18),
          child: AspectRatio(
            aspectRatio: controller != null && controller.value.isInitialized
                ? controller.value.aspectRatio
                : 16 / 9,
            child: _loading
                ? Container(
                    color: Colors.black,
                    alignment: Alignment.center,
                    child: const CircularProgressIndicator(
                      color: Colors.white70,
                    ),
                  )
                : controller == null
                    ? Container(
                        color: Colors.black,
                        padding: const EdgeInsets.all(20),
                        alignment: Alignment.center,
                        child: Text(
                          _error,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            color: Colors.white70,
                            fontSize: 13,
                            height: 1.4,
                          ),
                        ),
                      )
                    : VideoPlayer(controller),
          ),
        ),
        if (controller != null) ...[
          const SizedBox(height: 8),
          _PlayerControls(controller: controller),
        ],
        const SizedBox(height: 18),
        _details(movie),
        const SizedBox(height: 16),
        MoviePrimaryButton(
          label: 'Save a copy again',
          icon: Icons.download_outlined,
          onPressed: () => _saveAgain(movie),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size.fromHeight(46),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                onPressed: () => NavigationHelper.push(
                  context,
                  MovieExportScreen(movieId: movie.id),
                ),
                icon: const Icon(Icons.high_quality_outlined, size: 18),
                label: const Text('Render another profile'),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size.fromHeight(46),
                  foregroundColor: Colors.red.shade300,
                  side: BorderSide(color: Colors.red.shade200),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                onPressed: () => _deleteDownload(movie),
                icon: const Icon(Icons.delete_outline, size: 18),
                label: const Text('Remove file'),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _details(MovieModel movie) {
    final export = movie.export;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xFF1C1C26),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                export.hasAudio ? Icons.record_voice_over : Icons.volume_off,
                size: 18,
                color: export.hasAudio
                    ? Colors.green.shade300
                    : Colors.orange.shade300,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  describeAudioSupport(hasAudio: export.hasAudio),
                  style: const TextStyle(
                    color: Colors.white70,
                    fontSize: 12.5,
                    height: 1.35,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            '${export.width}×${export.height} · '
            '${formatMovieDuration(export.durationMs)} · '
            '${formatMovieSize(export.sizeBytes)}'
            '${export.savedTo.isEmpty ? '' : ' · saved to ${export.savedTo}'}'
            '${_source.isEmpty ? '' : '\n$_source'}',
            style: const TextStyle(
              color: Colors.white38,
              fontSize: 11.5,
              height: 1.5,
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _saveAgain(MovieModel movie) async {
    final export = movie.export;

    if (export.path.trim().isNotEmpty &&
        !await MovieFiles.exists(export.path)) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('The file is no longer on this device. Render again to '
              'create a new copy.'),
        ),
      );
      return;
    }

    final delivered = await MovieExportService().resave(
      title: movie.title,
      path: export.path,
      hasAudio: export.hasAudio,
      bytes: MovieExportCache.get(movie.id),
    );

    if (!mounted) return;

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          delivered.saved
              ? 'Saved to ${delivered.label}'
              : delivered.error,
        ),
      ),
    );
  }

  Future<void> _deleteDownload(MovieModel movie) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Remove the video file?'),
        content: const Text(
          'The movie and its screenplay stay in Movie Studio. Only the rendered '
          'file on this device is removed.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Keep'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Remove', style: TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    if (movie.export.path.isNotEmpty) {
      await MovieFiles.delete(movie.export.path);
    }
    MovieExportCache.remove(movie.id);

    await ref.read(moviesServiceProvider).update(movie.id, {
      'export': const MovieExport().toMap(),
      'status': MovieStatus.ready.id,
    });

    if (!mounted) return;
    disposeMovieVideoController(_controller);
    setState(() {
      _controller = null;
      _error = 'The video file was removed from this device.';
    });
  }
}

class _PlayerControls extends StatefulWidget {
  const _PlayerControls({required this.controller});

  final VideoPlayerController controller;

  @override
  State<_PlayerControls> createState() => _PlayerControlsState();
}

class _PlayerControlsState extends State<_PlayerControls> {
  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;

    return ValueListenableBuilder<VideoPlayerValue>(
      valueListenable: controller,
      builder: (context, value, _) {
        final duration = value.duration;
        final position = value.position;
        final progress = duration.inMilliseconds <= 0
            ? 0.0
            : (position.inMilliseconds / duration.inMilliseconds)
                .clamp(0.0, 1.0);

        return Row(
          children: [
            IconButton(
              color: Colors.white,
              iconSize: 32,
              onPressed: () {
                if (value.isPlaying) {
                  controller.pause();
                } else {
                  if (position >= duration && duration > Duration.zero) {
                    controller.seekTo(Duration.zero);
                  }
                  controller.play();
                }
              },
              icon: Icon(value.isPlaying ? Icons.pause : Icons.play_arrow),
            ),
            Expanded(
              child: Slider(
                value: progress,
                activeColor: AppColors.primary.withValues(alpha: 0.32),
                inactiveColor: Colors.white24,
                onChanged: (value) => controller.seekTo(
                  Duration(
                    milliseconds:
                        (value * duration.inMilliseconds).round(),
                  ),
                ),
              ),
            ),
            Text(
              formatMovieDuration(position.inMilliseconds),
              style: const TextStyle(color: Colors.white70, fontSize: 11),
            ),
          ],
        );
      },
    );
  }
}
