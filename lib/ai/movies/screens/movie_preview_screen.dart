import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:yoked_in/ai/characters/character_model.dart';
import 'package:yoked_in/ai/characters/characters_service.dart';
import 'package:yoked_in/ai/characters/expression/character_motion_profile.dart';
import 'package:yoked_in/ai/characters/voice/character_voice_controller.dart';
import 'package:yoked_in/ai/movies/models/movie_model.dart';
import 'package:yoked_in/ai/movies/models/movie_timeline.dart';
import 'package:yoked_in/ai/movies/render/movie_frame_renderer.dart';
import 'package:yoked_in/ai/movies/render/movie_scene_painter.dart';
import 'package:yoked_in/ai/movies/screens/movie_export_screen.dart';
import 'package:yoked_in/ai/movies/services/movies_service.dart';
import 'package:yoked_in/ai/movies/widgets/movie_ui.dart';
import 'package:yoked_in/helper/navigation_helper.dart';
import 'package:yoked_in/services/cloudflare_media_service.dart';

/// Plays the animated movie inside the app, using the same painter as the
/// export, so what is previewed is what is rendered.
///
/// Speech here is live device TTS: no audio files exist yet at this stage. The
/// export step is what writes files and mixes them.
class MoviePreviewScreen extends ConsumerStatefulWidget {
  const MoviePreviewScreen({super.key, required this.movieId});

  final String movieId;

  @override
  ConsumerState<MoviePreviewScreen> createState() =>
      _MoviePreviewScreenState();
}

class _MoviePreviewScreenState extends ConsumerState<MoviePreviewScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _clock;
  final FlutterTts _tts = FlutterTts();

  MovieTimeline? _timeline;
  MovieScenePainter? _painter;
  final Map<String, ui.Image> _portraits = {};
  final Map<int, ui.Image> _backgrounds = {};

  bool _loading = true;
  String _error = '';
  bool _speaking = false;
  String _spokenLineKey = '';
  int _loadedMovieSignature = 0;

  @override
  void initState() {
    super.initState();
    _clock = AnimationController(vsync: this)
      ..addListener(_onTick)
      ..addStatusListener((status) {
        if (status == AnimationStatus.completed) {
          _stopSpeaking();
        }
      });
  }

  @override
  void dispose() {
    _clock.dispose();
    _stopSpeaking();
    _tts.stop();
    _painter?.dispose();
    for (final image in _portraits.values) {
      image.dispose();
    }
    for (final image in _backgrounds.values) {
      image.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final movieAsync = ref.watch(movieStreamProvider(widget.movieId));
    final characters = ref.watch(charactersStreamProvider).value ?? const [];

    return Scaffold(
      backgroundColor: const Color(0xFF12121A),
      appBar: AppBar(
        backgroundColor: const Color(0xFF12121A),
        elevation: 0,
        foregroundColor: Colors.white,
        title: Text(
          movieAsync.value?.title ?? 'Preview',
          style: const TextStyle(
            fontWeight: FontWeight.w600,
            color: Colors.white,
            fontSize: 16,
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
              title: 'This movie could not be loaded',
              message: '$error',
              color: Colors.red,
            ),
          ),
        ),
        data: (movie) {
          if (movie == null) {
            return const Center(
              child: Text(
                'This movie no longer exists.',
                style: TextStyle(color: Colors.white70),
              ),
            );
          }
          _ensureLoaded(movie, characters);
          return _body(movie);
        },
      ),
    );
  }

  Widget _body(MovieModel movie) {
    final timeline = _timeline;

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 26),
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(18),
          child: AspectRatio(
            aspectRatio: 16 / 9,
            child: _loading || timeline == null
                ? Container(
                    color: Colors.black,
                    alignment: Alignment.center,
                    child: const CircularProgressIndicator(
                      color: Colors.white70,
                    ),
                  )
                : AnimatedBuilder(
                    animation: _clock,
                    builder: (context, _) {
                      final timeMs =
                          (_clock.value * timeline.totalDurationMs).round();
                      return CustomPaint(
                        painter: _PreviewPainter(
                          painter: _painter!,
                          timeMs: timeMs,
                        ),
                        size: Size.infinite,
                      );
                    },
                  ),
          ),
        ),
        const SizedBox(height: 12),
        if (_error.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: MovieNotice(
              icon: Icons.error_outline,
              title: 'Some pictures are missing',
              message: _error,
              color: Colors.orange,
            ),
          ),
        _controls(movie, timeline),
        const SizedBox(height: 18),
        MoviePrimaryButton(
          label: 'Choose quality and export',
          icon: Icons.high_quality_outlined,
          onPressed: _loading || timeline == null
              ? null
              : () {
                  _stopSpeaking();
                  _clock.stop();
                  NavigationHelper.push(
                    context,
                    MovieExportScreen(movieId: movie.id),
                  );
                },
        ),
        const SizedBox(height: 10),
        Text(
          _speaking
              ? 'Previewing with device voices. The exported file writes the '
                  'dialogue to audio and mixes it into the video.'
              : 'Press play to preview with your characters\' device voices and '
                  'burned-in subtitles.',
          style: TextStyle(
            fontSize: 11.5,
            height: 1.35,
            color: Colors.grey.shade400,
          ),
        ),
      ],
    );
  }

  Widget _controls(MovieModel movie, MovieTimeline? timeline) {
    final totalMs = timeline?.totalDurationMs ?? 0;

    return Column(
      children: [
        AnimatedBuilder(
          animation: _clock,
          builder: (context, _) {
            final timeMs = (_clock.value * totalMs).round();
            return Row(
              children: [
                Text(
                  formatMovieDuration(timeMs),
                  style: const TextStyle(
                    color: Colors.white70,
                    fontSize: 11.5,
                  ),
                ),
                Expanded(
                  child: Slider(
                    value: _clock.value.clamp(0.0, 1.0),
                    activeColor: Colors.deepPurple.shade200,
                    inactiveColor: Colors.white24,
                    onChanged: _loading
                        ? null
                        : (value) {
                            _stopSpeaking();
                            _clock.value = value;
                          },
                  ),
                ),
                Text(
                  formatMovieDuration(totalMs),
                  style: const TextStyle(
                    color: Colors.white70,
                    fontSize: 11.5,
                  ),
                ),
              ],
            );
          },
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            IconButton(
              onPressed: _loading
                  ? null
                  : () {
                      _stopSpeaking();
                      _clock.value = 0;
                    },
              icon: const Icon(Icons.replay, color: Colors.white70),
            ),
            const SizedBox(width: 12),
            Container(
              decoration: const BoxDecoration(
                color: Colors.white,
                shape: BoxShape.circle,
              ),
              child: IconButton(
                iconSize: 30,
                color: Colors.deepPurple,
                onPressed: _loading ? null : _togglePlay,
                icon: Icon(
                  _clock.isAnimating ? Icons.pause : Icons.play_arrow,
                ),
              ),
            ),
          ],
        ),
        if (timeline != null && timeline.scenes.length > 1)
          Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.center,
            children: [
              for (var index = 0; index < timeline.scenes.length; index += 1)
                TextButton(
                  onPressed: _loading
                      ? null
                      : () {
                          _stopSpeaking();
                          _clock.stop();
                          final scene = timeline.scenes[index];
                          _clock.value = totalMs == 0
                              ? 0
                              : scene.startMs / totalMs;
                        },
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    foregroundColor: Colors.white70,
                  ),
                  child: Text(
                    'Scene ${index + 1}',
                    style: const TextStyle(fontSize: 11.5),
                  ),
                ),
            ],
          ),
      ],
    );
  }

  void _togglePlay() {
    final timeline = _timeline;
    if (timeline == null) return;

    if (_clock.isAnimating) {
      _clock.stop();
      _stopSpeaking();
      return;
    }

    if (_clock.value >= 1) _clock.value = 0;

    _clock.duration = Duration(milliseconds: timeline.totalDurationMs);
    _clock.forward();
    _speakCurrentLine();
  }

  void _onTick() {
    if (!_clock.isAnimating) return;
    _speakCurrentLine();
  }

  /// Speaks the line that is now on screen, once per line.
  ///
  /// Tapping play repeatedly never queues the same line twice: the key is the
  /// line's position in the movie, not its text.
  Future<void> _speakCurrentLine() async {
    final timeline = _timeline;
    if (timeline == null) return;

    final timeMs = (_clock.value * timeline.totalDurationMs).round();
    final line = timeline.lineAt(timeMs);
    if (line == null) {
      if (_speaking) _stopSpeaking();
      return;
    }

    final key = '${timeline.sceneIndexAt(timeMs)}:${line.startMs}:'
        '${line.characterId}';
    if (key == _spokenLineKey) return;
    _spokenLineKey = key;

    final characters = ref.read(charactersStreamProvider).value ?? const [];
    AiCharacter? character;
    for (final item in characters) {
      if (item.id == line.characterId) {
        character = item;
        break;
      }
    }

    try {
      final controller = ref.read(characterVoiceControllerProvider);
      await controller.applyTo(_tts, character);
      _speaking = true;
      await _tts.speak(line.text);
    } catch (_) {
      // A device with no TTS still previews silently; the exporter reports the
      // same limitation separately.
    }
  }

  void _stopSpeaking() {
    _speaking = false;
    _spokenLineKey = '';
    _tts.stop();
  }

  /// Loads the pictures once per movie revision.
  Future<void> _ensureLoaded(
    MovieModel movie,
    List<AiCharacter> characters,
  ) async {
    final signature = Object.hash(
      movie.id,
      movie.updatedAt?.millisecondsSinceEpoch ?? 0,
      movie.scenes.length,
    );
    if (signature == _loadedMovieSignature) return;
    _loadedMovieSignature = signature;

    final timeline = MovieTimeline.fromScenes(movie.scenes);
    final backgrounds = <int, ui.Image>{};
    final portraits = <String, ui.Image>{};
    final profiles = <String, CharacterMotionProfile>{};
    final failures = <String>[];

    for (final timing in timeline.scenes) {
      final url = timing.scene.imageUrl;
      if (url.isEmpty) {
        failures.add('Scene ${timing.scene.index + 1} has no picture yet.');
        continue;
      }

      try {
        final bytes =
            await CloudflareMediaService.instance.downloadMedia(url);
        final image = await decodeMovieImage(bytes, targetWidth: 960);
        if (image != null) backgrounds[timing.scene.index] = image;
      } catch (_) {
        failures.add('Scene ${timing.scene.index + 1} could not be loaded.');
      }
    }

    final ids = <String>{
      for (final scene in movie.scenes)
        for (final member in scene.characters) member.characterId,
    };

    for (final id in ids) {
      AiCharacter? character;
      for (final item in characters) {
        if (item.id == id) {
          character = item;
          break;
        }
      }
      if (character == null || character.imageUrl.isEmpty) continue;

      try {
        final bytes = await CloudflareMediaService.instance
            .downloadMedia(character.imageUrl);
        final image = await decodeMovieImage(bytes, targetWidth: 700);
        if (image != null) portraits[id] = image;
        profiles[id] =
            CharacterMotionProfile.forCategory(character.category);
      } catch (_) {
        // A missing portrait skips the character rather than failing the whole
        // preview.
      }
    }

    if (!mounted) {
      for (final image in backgrounds.values) {
        image.dispose();
      }
      for (final image in portraits.values) {
        image.dispose();
      }
      return;
    }

    // Replace any pictures from a previous revision.
    _painter?.dispose();
    for (final image in _portraits.values) {
      image.dispose();
    }
    for (final image in _backgrounds.values) {
      image.dispose();
    }

    _portraits
      ..clear()
      ..addAll(portraits);
    _backgrounds
      ..clear()
      ..addAll(backgrounds);

    setState(() {
      _timeline = timeline;
      _painter = MovieScenePainter(
        timeline: timeline,
        characters: _portraits,
        backgrounds: _backgrounds,
        profiles: profiles,
      );
      _loading = false;
      _error = failures.join(' ');
    });

    _clock.duration = Duration(milliseconds: timeline.totalDurationMs);
  }
}

/// Bridges the [MovieScenePainter] to a widget without letting the painter own
/// a ticker. The clock lives in the screen, the frame is a pure function of it.
class _PreviewPainter extends CustomPainter {
  const _PreviewPainter({required this.painter, required this.timeMs});

  final MovieScenePainter painter;
  final int timeMs;

  @override
  void paint(Canvas canvas, Size size) {
    painter.paint(canvas, size, timeMs);
  }

  @override
  bool shouldRepaint(covariant _PreviewPainter oldDelegate) {
    return oldDelegate.timeMs != timeMs || oldDelegate.painter != painter;
  }
}
