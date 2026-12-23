import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yoked_in/ai/characters/character_model.dart';
import 'package:yoked_in/ai/characters/characters_service.dart';
import 'package:yoked_in/ai/characters/voice/character_voice_controller.dart';
import 'package:yoked_in/ai/movies/delivery/movie_delivery.dart';
import 'package:yoked_in/ai/movies/delivery/movie_files.dart';
import 'package:yoked_in/ai/movies/encode/movie_encoder.dart';
import 'package:yoked_in/ai/movies/models/movie_model.dart';
import 'package:yoked_in/ai/movies/screens/movie_player_screen.dart';
import 'package:yoked_in/ai/movies/services/movie_export_cache.dart';
import 'package:yoked_in/ai/movies/services/movie_export_service.dart';
import 'package:yoked_in/ai/movies/services/movie_server_export_service.dart';
import 'package:yoked_in/ai/movies/services/movies_service.dart';
import 'package:yoked_in/ai/movies/services/render_service_client.dart';
import 'package:yoked_in/ai/movies/services/render_service_config.dart';
import 'package:yoked_in/ai/movies/voice/movie_voice_builder.dart';
import 'package:yoked_in/ai/movies/widgets/movie_ui.dart';
import 'package:yoked_in/helper/navigation_helper.dart';
import 'package:yoked_in/theme/app_theme.dart';

/// Profile choice, honest estimates, and the render itself.
class MovieExportScreen extends ConsumerStatefulWidget {
  const MovieExportScreen({super.key, required this.movieId});

  final String movieId;

  @override
  ConsumerState<MovieExportScreen> createState() => _MovieExportScreenState();
}

class _MovieExportScreenState extends ConsumerState<MovieExportScreen> {
  MovieRenderProfile _profile = MovieProfileAdvisor.recommend();
  final MovieExportService _export = MovieExportService();
  final MovieDelivery _delivery = const MovieDelivery();

  /// Server rendering, when the user chose it.
  MovieServerExportService? _serverExport;
  final TextEditingController _serviceUrl = TextEditingController(
    text: RenderServiceConfig.defaultBaseUrl,
  );
  bool _checkingService = false;
  String _serviceStatus = '';
  bool _confirmingWeb = false;
  final bool _cloudBackend = RenderServiceConfig.isCloudBuild;

  int? _freeBytes;
  bool _busy = false;
  bool _cancelled = false;
  double _fraction = 0;
  String _phase = '';
  String _detail = '';
  String _error = '';
  MovieExportOutcome? _outcome;

  /// Why the last export had no audio, in the voice builder's own words. Kept
  /// so the screen can explain a silent movie instead of only saying it is
  /// silent.
  String _voiceNote = '';

  /// True when this platform can put speech into the file at all.
  bool get _canVoiceExport => kIsWeb == false;

  @override
  void initState() {
    super.initState();
    _loadFreeSpace();
    _loadServiceConfig();
  }

  @override
  void dispose() {
    _serviceUrl.dispose();
    super.dispose();
  }

  Future<void> _loadFreeSpace() async {
    final free = await _delivery.freeBytes();
    if (mounted) setState(() => _freeBytes = free);
  }

  /// The address remembered on this device, or the compile-time default.
  Future<void> _loadServiceConfig() async {
    final config = await RenderServiceConfig.load();
    if (!mounted) return;
    setState(() {
      _serviceUrl.text = config.baseUrl;
    });
  }

  /// True when the address points at the phone itself, which can never work
  /// from a phone: loopback is the device the app is running on.
  bool get _pointsAtThisDevice {
    final url = RenderServiceConfig.normaliseUrl(_serviceUrl.text);
    final uri = url.isEmpty ? null : Uri.tryParse(url);
    final host = uri?.host ?? '';
    return host == '127.0.0.1' || host == 'localhost' || host == '::1';
  }

  RenderServiceConfig get _currentConfig {
    final local = RenderServiceConfig.normaliseUrl(_serviceUrl.text);
    return RenderServiceConfig(
      baseUrl: local.isEmpty ? RenderServiceConfig.defaultBaseUrl : local,
      apiToken: RenderServiceConfig.compileTimeToken,
      backend: _cloudBackend ? RenderBackend.cloud : RenderBackend.local,
    );
  }

  RenderServiceClient _serviceClient() => RenderServiceClient.fromConfig(
        config: _currentConfig,
        ownerUid: FirebaseAuth.instance.currentUser?.uid ?? '',
      );

  Future<void> _saveServiceUrl(String value) async {
    final normalised = RenderServiceConfig.normaliseUrl(value);
    if (normalised.isEmpty) {
      if (!mounted) return;
      setState(() {
        _serviceStatus = 'Enter an address like http://192.168.0.5:8080';
      });
      return;
    }
    if (mounted) {
      setState(() {
        _serviceUrl.text = normalised;
        _serviceStatus = '';
      });
    }
    await RenderServiceConfig.saveBaseUrl(normalised);
  }

  Future<void> _testService() async {
    if (!_cloudBackend) await _saveServiceUrl(_serviceUrl.text);
    if (!mounted) return;
    setState(() {
      _checkingService = true;
      _serviceStatus = 'Checking...';
    });

    final client = _serviceClient();
    try {
      final health = await client.health();
      if (!mounted) return;
      final ffmpeg = (health['ffmpeg'] ?? '').toString();
      setState(() {
        _serviceStatus = ffmpeg.isEmpty
            ? 'Connected to the render service'
            : 'Connected. $ffmpeg';
      });
    } on RenderServiceException catch (error) {
      if (!mounted) return;
      setState(() => _serviceStatus = error.message);
    } finally {
      client.close();
      if (mounted) setState(() => _checkingService = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final movieAsync = ref.watch(movieStreamProvider(widget.movieId));

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: AppColors.background,
        elevation: 0,
        title: Text(
          'Export',
          style: TextStyle(fontWeight: FontWeight.w600, color: AppColors.text),
        ),
        iconTheme: IconThemeData(color: AppColors.text),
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
    final durationMs = movie.durationMs;
    final estimate = MovieDelivery.estimatedBytes(_profile, durationMs);
    final warning = MovieDelivery.storageWarning(
      freeBytes: _freeBytes,
      requiredBytes: estimate,
    );

    return ListView(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 28),
      children: [
        MovieSectionHeading(
          title: movie.title,
          subtitle: '${movie.scenes.length} scenes · '
              '${formatMovieDuration(durationMs)} · '
              '${movie.allScenesReady ? 'all scenes illustrated' : '${movie.readySceneCount} of ${movie.scenes.length} illustrated'}',
        ),
        const SizedBox(height: 16),
        const MovieSectionHeading(
          title: 'Rendering quality',
          subtitle: 'Higher quality means a larger file and a longer render. '
              'All profiles keep 24 fps.',
        ),
        const SizedBox(height: 10),
        for (final profile in MovieRenderProfile.values)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: MovieChoiceTile(
              title: profile.label,
              subtitle: '${profile.resolutionLabel} · '
                  '${formatMovieSize(profile.estimatedBytes(durationMs))} '
                  'estimated',
              selected: _profile == profile,
              onTap: _busy ? () {} : () => setState(() => _profile = profile),
              trailing: profile == MovieProfileAdvisor.recommend()
                  ? Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: AppColors.primary.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Text(
                        'Suggested',
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          color: AppColors.primary,
                        ),
                      ),
                    )
                  : null,
            ),
          ),
        const SizedBox(height: 14),
        MovieSectionHeading(
          title: 'Where to render',
          subtitle: _cloudBackend
              ? 'Cloudflare Container renders your story in the cloud. '
                  'Sign-in is required; the finished MP4 is kept privately for '
                  'two hours.'
              : 'Every story is rendered by the render service running on your '
                  'computer. Rendering on the phone is no longer offered: it '
                  'crashed or overheated most devices.',
        ),
        const SizedBox(height: 8),
        if (_cloudBackend) ...[
          MovieChoiceTile(
            title: 'Cloud render service',
            subtitle: 'Cloudflare Container + FFmpeg',
            selected: true,
            onTap: () {},
          ),
          const SizedBox(height: 8),
          Text(
            'Your Firebase account signs every request. On Android and iOS the '
            'video downloads to a temporary file and is saved to your gallery '
            'before the cloud copy is removed. On the web, wait for the browser '
            'download to finish and confirm it in this screen.',
            style: TextStyle(
              fontSize: 11.5,
              height: 1.4,
              color: AppColors.muted,
            ),
          ),
        ] else ...[
          MovieChoiceTile(
            title: 'Render service',
            subtitle: 'Docker + FFmpeg on your computer',
            selected: true,
            onTap: () {},
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _serviceUrl,
            enabled: !_busy,
            keyboardType: TextInputType.url,
            autocorrect: false,
            style: const TextStyle(fontSize: 13),
            decoration: InputDecoration(
              labelText: 'Render service address',
              hintText: 'http://192.168.0.5:8080',
              isDense: true,
              filled: true,
              fillColor: AppColors.surfaceAlt,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            onSubmitted: _saveServiceUrl,
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              OutlinedButton.icon(
                onPressed: _busy || _checkingService ? null : _testService,
                icon: _checkingService
                    ? const SizedBox(
                        height: 14,
                        width: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.wifi_tethering, size: 16),
                label: const Text('Test connection'),
              ),
            ],
          ),
          if (_serviceStatus.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              _serviceStatus,
              style: TextStyle(fontSize: 11.5, color: AppColors.muted),
            ),
          ],
          const SizedBox(height: 6),
          Text(
            'On a phone, 127.0.0.1 means the phone itself. Enter the computer\'s '
            'LAN address instead: run ipconfig in PowerShell and read the IPv4 '
            'Address (for example 192.168.0.5), then use '
            'http://192.168.0.5:8080. Allow port 8080 through Windows Firewall '
            'and keep the container running with docker compose up -d.',
            style: TextStyle(
              fontSize: 11,
              height: 1.4,
              color: AppColors.muted,
            ),
          ),
          if (!kIsWeb && _pointsAtThisDevice) ...[
            const SizedBox(height: 10),
            MovieNotice(
              icon: Icons.wifi_off,
              title: 'That address is the phone itself',
              message: '127.0.0.1 can never reach your computer from a phone. '
                  'Run ipconfig on the computer, enter its IPv4 address instead '
                  '(for example http://192.168.0.5:8080), and allow port 8080 '
                  'through Windows Firewall.',
              color: Colors.orange,
            ),
          ],
        ],
        const SizedBox(height: 8),
        _InfoRow(
          icon: Icons.sd_storage_outlined,
          label: 'Estimated file size',
          value: formatMovieSize(estimate),
        ),
        _InfoRow(
          icon: Icons.memory_outlined,
          label: 'Frames',
          value: '${(durationMs * MovieRenderProfile.fps / 1000).ceil()} at '
              '${MovieRenderProfile.fps} fps',
        ),
        _InfoRow(
          icon: _canVoiceExport ? Icons.record_voice_over : Icons.volume_off,
          label: 'Audio',
          value: _canVoiceExport
              ? 'Character voices are written and mixed into the file'
              : 'Silent export on web · dialogue burned in as subtitles',
        ),
        if (warning != null) ...[
          const SizedBox(height: 12),
          MovieNotice(
            icon: Icons.warning_amber_rounded,
            title: 'Storage looks tight',
            message: warning,
            color: Colors.orange,
          ),
        ],
        if (_error.isNotEmpty) ...[
          const SizedBox(height: 12),
          MovieNotice(
            icon: Icons.error_outline,
            title: 'The export did not finish',
            message: _error,
            color: Colors.red,
          ),
        ],
        if (_outcome != null) ...[
          const SizedBox(height: 12),
          _outcomeCard(movie, _outcome!),
        ],
        if (_outcome != null && _voiceNote.isNotEmpty) ...[
          const SizedBox(height: 12),
          MovieNotice(
            icon: Icons.volume_off,
            title: 'Why this story has no sound',
            message: _voiceNote,
            color: Colors.orange,
          ),
        ],
        const SizedBox(height: 18),
        if (_busy) ...[
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: LinearProgressIndicator(
              value: _fraction <= 0 ? null : _fraction.clamp(0.0, 1.0),
              minHeight: 8,
              backgroundColor: AppColors.primary.withValues(alpha: 0.10),
              color: AppColors.primary,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            _phase,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: AppColors.text,
            ),
          ),
          if (_detail.isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(
              _detail,
              style: TextStyle(fontSize: 11.5, color: AppColors.muted),
            ),
          ],
          const SizedBox(height: 12),
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              minimumSize: const Size.fromHeight(46),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
            ),
            onPressed: () {
              _cancelled = true;
              _export.cancel();
              _serverExport?.cancel();
            },
            icon: const Icon(Icons.close, size: 18),
            label: const Text('Cancel export'),
          ),
        ] else
          MoviePrimaryButton(
            label: _outcome == null ? 'Render and save story' : 'Render again',
            icon: Icons.movie_creation_outlined,
            onPressed: () => _start(movie),
          ),
        const SizedBox(height: 12),
        Text(
          _cloudBackend
              ? 'Rendering happens in the cloud. The finished MP4 is stored '
                  'privately for two hours after completion. Android and iOS '
                  'confirm after the video is saved; on the web you must tap '
                  '"I\'ve saved my video" after the browser download '
                  'finishes. Without confirmation the cloud copy is deleted '
                  'after two hours.'
              : 'Rendering happens on the render service on your computer: the '
                  'dialogue audio is uploaded to it, and the finished MP4 is '
                  'downloaded back and saved normally. Keep the container '
                  'running while a movie renders; nothing is stored in the '
                  'cloud.',
          style: TextStyle(
            fontSize: 11.5,
            height: 1.4,
            color: AppColors.muted,
          ),
        ),
      ],
    );
  }

  Widget _outcomeCard(MovieModel movie, MovieExportOutcome outcome) {
    final result = outcome.result;
    final awaiting = outcome.awaitingWebConfirmation;
    final title = outcome.saved
        ? (outcome.savedTo.isEmpty ? 'Saved' : 'Saved to ${outcome.savedTo}')
        : awaiting
            ? 'Download started in your browser'
            : 'The movie was made but not saved';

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
              Icon(
                outcome.saved
                    ? Icons.check_circle
                    : awaiting
                        ? Icons.download_rounded
                        : Icons.info_outline,
                color: outcome.saved ? Colors.green : Colors.orange,
                size: 20,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            '${result.width}×${result.height} · '
            '${formatMovieDuration(result.durationMs)} · '
            '${formatMovieSize(result.sizeBytes)}',
            style: TextStyle(fontSize: 12, color: AppColors.muted),
          ),
          const SizedBox(height: 4),
          Text(
            describeAudioSupport(hasAudio: result.hasAudio),
            style: TextStyle(
              fontSize: 12,
              color: result.hasAudio ? AppColors.muted : Colors.orange.shade800,
            ),
          ),
          if (outcome.saved && outcome.savedTo.isNotEmpty && !kIsWeb) ...[
            const SizedBox(height: 6),
            Text(
              defaultTargetPlatform == TargetPlatform.android
                  ? 'Find it in Files → Movies → $MovieDelivery.album, or in '
                      'Google Photos under Library → On this device → Movies. '
                      'The main Photos tab only shows the camera roll.'
                  : 'Find it in Photos → Albums → $MovieDelivery.album.',
              style: TextStyle(
                fontSize: 11.5,
                height: 1.4,
                color: AppColors.muted,
              ),
            ),
          ],
          if (outcome.cloudDeleted) ...[
            const SizedBox(height: 6),
            Text(
              'The cloud copy was removed.',
              style: TextStyle(fontSize: 11.5, color: AppColors.muted),
            ),
          ],
          if (awaiting) ...[
            const SizedBox(height: 8),
            Text(
              outcome.confirmationMessage,
              style: TextStyle(
                fontSize: 12,
                height: 1.4,
                color: AppColors.muted,
              ),
            ),
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                onPressed:
                    _confirmingWeb ? null : () => _confirmWebSaved(movie),
                icon: _confirmingWeb
                    ? const SizedBox(
                        height: 16,
                        width: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.check_rounded, size: 18),
                label: const Text("I've saved my video"),
              ),
            ),
          ],
          if (outcome.confirmationWarning.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              outcome.confirmationWarning,
              style: TextStyle(
                fontSize: 11.5,
                height: 1.4,
                color: Colors.orange.shade800,
              ),
            ),
          ],
          if (!outcome.saved && outcome.deliveryError.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              outcome.deliveryError,
              style: TextStyle(fontSize: 12, color: Colors.red.shade400),
            ),
            const SizedBox(height: 8),
            OutlinedButton(
              onPressed: () => _retrySave(movie),
              child: const Text('Try saving again'),
            ),
          ],
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: AppColors.primary,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  onPressed: () => NavigationHelper.push(
                    context,
                    MoviePlayerScreen(movieId: movie.id),
                  ),
                  icon: const Icon(Icons.play_arrow, size: 20),
                  label: const Text('Play story'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// Renders on the render service. The on-device renderer was removed: too
  /// many phones crashed or overheated trying to encode a full movie.
  Future<void> _start(MovieModel movie) => _startServer(movie);

  String _describeError(Object error) {
    if (error is MovieEncodeException) return error.message;
    if (error is RenderServiceException) {
      return error.message;
    }
    if (error is StateError) return error.message;
    return 'The export stopped unexpectedly: $error';
  }

  /// Renders on the Docker render service, then saves through the same
  /// delivery path as a device render.
  Future<void> _startServer(MovieModel movie) async {
    final config = _currentConfig;
    final baseUrl = config.normalisedBaseUrl;
    if (baseUrl.isEmpty) {
      setState(() {
        _error = _cloudBackend
            ? 'Cloud rendering is not configured in this build. Set '
                'RENDER_CLOUD_URL, or build with the local renderer.'
            : 'Enter the render service address first, for example '
                'http://192.168.0.5:8080.';
      });
      return;
    }
    if (!_cloudBackend) await RenderServiceConfig.saveBaseUrl(baseUrl);

    setState(() {
      _busy = true;
      _cancelled = false;
      _error = '';
      _outcome = null;
      _fraction = 0;
      _phase = 'Preparing';
      _detail = '';
      _voiceNote = '';
    });

    final movies = ref.read(moviesServiceProvider);
    final characters = await _charactersForVoices();
    final cast = {
      for (final character in characters) character.id: character,
    };

    await movies.update(movie.id, {
      'status': MovieStatus.rendering.id,
      'profile': _profile.id,
      'error': '',
    });

    var audioPath = '';
    var hasSpeech = false;
    var renderMovie = movie;

    final client = _serviceClient();
    final server = MovieServerExportService(client: client);
    _serverExport = server;

    try {
      // Voices are produced on the device either way: the phone has the TTS
      // voices, and the mixed track is what the server mixes music under.
      if (_canVoiceExport) {
        final workDirectory = await MovieFiles.workDirectory();
        final builder = MovieVoiceBuilder(
          controller: ref.read(characterVoiceControllerProvider),
        );

        final voices = await builder.build(
          scenes: movie.scenes,
          characters: _castFor(movie, cast),
          workDirectory: workDirectory,
          isCancelled: () => _cancelled,
          onProgress: (done, total) {
            if (!mounted) return;
            setState(() {
              _phase = 'Preparing voices';
              _detail = 'Line $done of $total';
              _fraction = total == 0 ? 0 : done / total * 0.05;
            });
          },
        );

        audioPath = voices.mixedWavPath;
        hasSpeech = voices.hasSpeech;
        _voiceNote = voices.hasSpeech ? '' : voices.message;
        renderMovie = movie.copyWith(scenes: voices.scenes);

        await movies.update(movie.id, {
          'scenes': voices.scenes.map((scene) => scene.toMap()).toList(),
        });

        if (_cancelled) {
          await movies.update(movie.id, {
            'status': MovieStatus.ready.id,
          });
          if (mounted) setState(() => _busy = false);
          return;
        }
      }

      final outcome = await server.export(
        movie: renderMovie,
        characters: _castFor(movie, cast),
        profile: _profile,
        audioWavPath: audioPath,
        hasSpeech: hasSpeech,
        isCancelled: () => _cancelled,
        onProgress: (progress) {
          if (!mounted) return;
          setState(() {
            _phase = progress.phase.label;
            _detail = progress.message;
            _fraction = 0.05 + progress.fraction * 0.95;
          });
        },
      );

      if (kIsWeb && outcome.result.bytes != null) {
        MovieExportCache.put(movie.id, outcome.result.bytes!);
      }

      await movies.update(movie.id, {
        'status': MovieStatus.done.id,
        'profile': _profile.id,
        'export': MovieExport(
          path: outcome.result.path,
          hasAudio: outcome.result.hasAudio,
          width: outcome.result.width,
          height: outcome.result.height,
          durationMs: outcome.result.durationMs,
          sizeBytes: outcome.result.sizeBytes,
          savedTo: outcome.savedTo,
          finishedAt: DateTime.now(),
        ).toMap(),
        'error': '',
      });

      if (!mounted) return;
      setState(() {
        _outcome = outcome;
        _busy = false;
        _fraction = 1;
        _phase = 'Done';
        _detail = '';
      });
    } catch (error) {
      final message = _describeError(error);

      await movies.update(movie.id, {
        'status': MovieStatus.ready.id,
        'error': message,
      });

      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = message;
        _phase = '';
        _detail = '';
        _fraction = 0;
      });
    } finally {
      client.close();
      _serverExport = null;
    }
  }

  Future<void> _retrySave(MovieModel movie) async {
    final export = movie.export;
    if (!export.exists) {
      setState(() {
        _error = 'The rendered file is no longer on this device. Render it '
            'again to save a copy.';
      });
      return;
    }

    final saved = await _export.resave(
      title: movie.title,
      path: export.path,
      hasAudio: export.hasAudio,
      bytes: MovieExportCache.get(movie.id),
    );

    if (!mounted) return;

    // Captured before the next await so the snack bar does not need the
    // widget's context after an async gap.
    final messenger = ScaffoldMessenger.of(context);

    if (saved.saved) {
      // Written as a whole map: a dotted key in `set` would create a literal
      // field named "export.savedTo" instead of a nested one.
      await ref.read(moviesServiceProvider).update(movie.id, {
        'export': MovieExport(
          path: export.path,
          hasAudio: export.hasAudio,
          width: export.width,
          height: export.height,
          durationMs: export.durationMs,
          sizeBytes: export.sizeBytes,
          savedTo: saved.label,
          finishedAt: export.finishedAt,
        ).toMap(),
      });
      final old = _outcome;
      var updated = old == null
          ? null
          : MovieExportOutcome(
              result: old.result,
              saved: true,
              savedTo: saved.label,
              confirmationJobId: old.confirmationJobId,
              cloudDeleted: old.cloudDeleted,
              confirmationWarning: old.confirmationWarning,
            );
      if (old != null && _cloudBackend && old.confirmationJobId.isNotEmpty) {
        final client = _serviceClient();
        try {
          await client.confirmSaved(old.confirmationJobId);
          updated = MovieExportOutcome(
            result: old.result,
            saved: true,
            savedTo: saved.label,
            confirmationJobId: old.confirmationJobId,
            cloudDeleted: true,
          );
        } on RenderServiceException catch (error) {
          updated = MovieExportOutcome(
            result: old.result,
            saved: true,
            savedTo: saved.label,
            confirmationJobId: old.confirmationJobId,
            confirmationWarning:
                'Saved to ${saved.label}. The cloud copy could '
                'not be removed now (${error.message}) and will be deleted '
                'automatically within two hours.',
          );
        } finally {
          client.close();
        }
      }
      if (!mounted) return;
      setState(() {
        _error = '';
        _outcome = updated;
      });
      if (_outcome == null) {
        messenger.showSnackBar(
          SnackBar(content: Text('Saved to ${saved.label}')),
        );
      }
    } else {
      setState(() => _error = saved.error);
    }
  }

  /// Cloud Web: explicit user confirmation that the browser download finished.
  /// Only this action calls the Worker's confirm-save endpoint and deletes the
  /// R2 MP4. Not tapping it leaves the server-side two-hour cleanup in charge.
  Future<void> _confirmWebSaved(MovieModel movie) async {
    final outcome = _outcome;
    if (outcome == null ||
        !outcome.awaitingWebConfirmation ||
        outcome.confirmationJobId.isEmpty ||
        _confirmingWeb) {
      return;
    }
    setState(() {
      _confirmingWeb = true;
      _error = '';
    });
    final client = _serviceClient();
    try {
      await client.confirmSaved(outcome.confirmationJobId);
      if (!mounted) return;
      setState(() {
        _outcome = MovieExportOutcome(
          result: outcome.result,
          saved: true,
          savedTo: 'Downloads (confirmed by you)',
          confirmationJobId: outcome.confirmationJobId,
          confirmationMessage:
              'Thank you. The cloud copy has been removed. This app did not '
              'independently verify the browser download.',
          cloudDeleted: true,
        );
        _confirmingWeb = false;
      });
    } on RenderServiceException catch (error) {
      if (!mounted) return;
      setState(() {
        _confirmingWeb = false;
        _error = '${error.message} The cloud copy has not been deleted.';
      });
    } finally {
      client.close();
    }
  }

  /// The cast, waiting for the character stream when it has not arrived yet.
  ///
  /// The voice step looks up every dialogue line by character id, so a still
  /// loading stream used to mean an empty map, no speech at all and a silent
  /// movie that only explained itself after the render had finished.
  Future<List<AiCharacter>> _charactersForVoices() async {
    final loaded = ref.read(charactersStreamProvider).value;
    if (loaded != null) return loaded;

    try {
      return await ref
          .read(charactersStreamProvider.future)
          .timeout(const Duration(seconds: 30));
    } catch (error) {
      debugPrint('Characters could not be loaded for the voices: $error');
      return const [];
    }
  }

  /// Every character the movie actually uses.
  ///
  /// `characterIds` alone is not enough: a movie written before that list was
  /// saved, or edited afterwards, can have scenes and dialogue for a character
  /// the list omits. The voices are looked up per line by character id, so a
  /// missing entry used to mean a silent export.
  Map<String, AiCharacter> _castFor(
    MovieModel movie,
    Map<String, AiCharacter> characters,
  ) {
    final ids = movie.characterIds.toSet();
    for (final scene in movie.scenes) {
      for (final member in scene.characters) {
        ids.add(member.characterId);
      }
      for (final line in scene.dialogue) {
        ids.add(line.characterId);
      }
    }
    ids.remove('');

    return {
      for (final entry in characters.entries)
        if (ids.contains(entry.key)) entry.key: entry.value,
    };
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({
    required this.icon,
    required this.label,
    required this.value,
  });

  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 16, color: AppColors.muted),
          const SizedBox(width: 8),
          SizedBox(
            width: 120,
            child: Text(
              label,
              style: TextStyle(fontSize: 12, color: AppColors.muted),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: AppColors.text,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
