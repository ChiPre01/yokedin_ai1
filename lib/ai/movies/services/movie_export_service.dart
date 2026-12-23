import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:yoked_in/ai/characters/character_model.dart';
import 'package:yoked_in/ai/characters/expression/character_motion_profile.dart';
import 'package:yoked_in/ai/movies/delivery/movie_delivery.dart';
import 'package:yoked_in/ai/movies/delivery/movie_files.dart';
import 'package:yoked_in/ai/movies/encode/movie_encoder.dart';
import 'package:yoked_in/ai/movies/models/movie_model.dart';
import 'package:yoked_in/ai/movies/models/movie_timeline.dart';
import 'package:yoked_in/ai/movies/render/movie_frame_renderer.dart';
import 'package:yoked_in/services/cloudflare_media_service.dart';

/// Which step an export is on.
enum MovieExportPhase {
  preparing('Preparing'),
  uploading('Uploading audio'),
  rendering('Rendering frames'),
  encoding('Finishing the file'),
  downloading('Downloading the movie'),
  saving('Saving'),
  done('Done');

  const MovieExportPhase(this.label);

  final String label;
}

/// Progress reported to the export screen.
class MovieExportProgress {
  const MovieExportProgress({
    required this.phase,
    required this.fraction,
    this.frame = 0,
    this.totalFrames = 0,
    this.message = '',
  });

  final MovieExportPhase phase;
  final double fraction;
  final int frame;
  final int totalFrames;
  final String message;
}

/// What an export produced.
class MovieExportOutcome {
  const MovieExportOutcome({
    required this.result,
    required this.saved,
    required this.savedTo,
    this.deliveryError = '',
    this.awaitingWebConfirmation = false,
    this.confirmationJobId = '',
    this.confirmationMessage = '',
    this.confirmationWarning = '',
    this.cloudDeleted = false,
  });

  final MovieEncodeResult result;
  final bool saved;
  final String savedTo;
  final String deliveryError;

  /// Cloud Web: the browser download started, but the user must explicitly
  /// confirm that it finished before the cloud copy is deleted.
  final bool awaitingWebConfirmation;
  final String confirmationJobId;
  final String confirmationMessage;
  final String confirmationWarning;
  final bool cloudDeleted;
}

/// Renders and encodes one movie.
///
/// The sequence is deliberately linear and resumable by the caller: decode the
/// pictures once, render frames in small batches, hand each frame to the
/// platform encoder, then save. Nothing keeps a frame list, so memory is the
/// size of a frame or two regardless of how long the movie is.
class MovieExportService {
  MovieExportService({MovieDelivery? delivery})
      : _delivery = delivery ?? const MovieDelivery();

  final MovieDelivery _delivery;

  bool _cancelled = false;

  bool get isCancelled => _cancelled;

  void cancel() {
    _cancelled = true;
  }

  /// Renders and saves [movie].
  ///
  /// [audioWavPath] is the mixed dialogue track, or empty for a silent export.
  /// [saveToDevice] is false when the caller only wants the file made (for
  /// example to re-save an existing movie later).
  Future<MovieExportOutcome> export({
    required MovieModel movie,
    required Map<String, AiCharacter> characters,
    required MovieRenderProfile profile,
    required String audioWavPath,
    required bool hasSpeech,
    void Function(MovieExportProgress progress)? onProgress,
    bool Function()? isCancelled,
  }) async {
    _cancelled = false;

    final encoder = encoderForCurrentPlatform();
    if (encoder == null) {
      throw const MovieEncodeException(
        'Video export is not available on this device.',
      );
    }

    final timeline = MovieTimeline.fromScenes(movie.scenes);
    if (timeline.isEmpty) {
      throw const MovieEncodeException(
        'This movie has no scenes to render yet.',
      );
    }

    final charactersToRender = _charactersInMovie(movie, characters);

    onProgress?.call(
      const MovieExportProgress(
        phase: MovieExportPhase.preparing,
        fraction: 0,
        message: 'Loading scene pictures',
      ),
    );

    final backgrounds = <int, ui.Image>{};
    final portraits = <String, ui.Image>{};
    final profiles = <String, CharacterMotionProfile>{};

    MovieFrameRenderer? renderer;
    String? outputPath;
    var keptFileForRetry = false;

    try {
      // ---- 1. decode every picture once ----
      for (final timing in timeline.scenes) {
        if (isCancelled?.call() == true || _cancelled) {
          throw const MovieEncodeException('The export was cancelled.');
        }

        final scene = timing.scene;
        if (scene.imageUrl.trim().isEmpty) continue;

        final bytes = await _download(scene.imageUrl);
        if (bytes == null) continue;

        final image = await decodeMovieImage(bytes, targetWidth: profile.width);
        if (image != null) backgrounds[scene.index] = image;
      }

      for (final character in charactersToRender) {
        if (character.imageUrl.trim().isEmpty) continue;

        final bytes = await _download(character.imageUrl);
        if (bytes == null) continue;

        final image = await decodeMovieImage(
          bytes,
          targetWidth: profile.characterTextureWidth,
        );
        if (image != null) portraits[character.id] = image;

        profiles[character.id] =
            CharacterMotionProfile.forCategory(character.category);
      }

      // ---- 2. renderer ----
      renderer = MovieFrameRenderer(
        timeline: timeline,
        width: profile.width,
        height: profile.height,
        characters: portraits,
        backgrounds: backgrounds,
        profiles: profiles,
        poseSamplesPerSecond: profile.poseSamplesPerSecond,
      );

      final totalFrames = renderer.frameCount;
      if (totalFrames <= 0) {
        throw const MovieEncodeException(
          'This movie is too short to render.',
        );
      }

      // ---- 3. encoder ----
      final workDirectory = await MovieFiles.workDirectory();
      outputPath =
          '${workDirectory.isEmpty ? '' : '$workDirectory/'}movie_${DateTime.now().millisecondsSinceEpoch}.mp4';

      await encoder.start(
        MovieEncodeRequest(
          profile: profile,
          durationMs: timeline.totalDurationMs,
          outputPath: outputPath,
          audioWavPath: hasSpeech ? audioWavPath : '',
          message: movie.title,
        ),
      );

      onProgress?.call(
        MovieExportProgress(
          phase: MovieExportPhase.rendering,
          fraction: 0,
          totalFrames: totalFrames,
          message: 'Rendering ${profile.width}×${profile.height} at '
              '${MovieRenderProfile.fps} fps',
        ),
      );

      // ---- 4. frames ----
      for (var index = 0; index < totalFrames; index += 1) {
        if (isCancelled?.call() == true || _cancelled) {
          await encoder.cancel();
          throw const MovieEncodeException('The export was cancelled.');
        }

        final timeMs = renderer.frameTimeMs(index);
        final rgba = await renderer.renderFrameRgba(timeMs);

        await encoder.addFrame(
          rgba: rgba,
          timestampMs: timeMs,
          // A key frame every second keeps the file seekable without inflating
          // it the way every-frame key frames would.
          keyFrame: index % MovieRenderProfile.fps == 0,
        );

        onProgress?.call(
          MovieExportProgress(
            phase: MovieExportPhase.rendering,
            fraction: (index + 1) / totalFrames,
            frame: index + 1,
            totalFrames: totalFrames,
            message: 'Frame ${index + 1} of $totalFrames',
          ),
        );

        // Yield between batches so the UI thread paints and the platform
        // encoder drains its queue.
        if ((index + 1) % profile.framesPerBatch == 0) {
          await Future<void>.delayed(Duration.zero);
        }
      }

      onProgress?.call(
        MovieExportProgress(
          phase: MovieExportPhase.encoding,
          fraction: 1,
          totalFrames: totalFrames,
          message: 'Finishing the MP4',
        ),
      );

      final result = await encoder.finish();

      if (!result.isUsable) {
        throw const MovieEncodeException(
          'The encoder did not produce a playable file.',
        );
      }

      // ---- 5. save ----
      onProgress?.call(
        const MovieExportProgress(
          phase: MovieExportPhase.saving,
          fraction: 1,
          message: 'Saving the movie',
        ),
      );

      final delivery = await _delivery.save(
        title: movie.title,
        path: result.path,
        bytes: result.bytes,
        hasAudio: result.hasAudio,
      );

      // The temporary file is kept when saving failed, so the user can retry
      // without rendering again.
      keptFileForRetry = !delivery.saved;

      return MovieExportOutcome(
        result: result,
        saved: delivery.saved,
        savedTo: delivery.label,
        deliveryError: delivery.error,
      );
    } catch (error) {
      if (!keptFileForRetry && outputPath != null && outputPath.isNotEmpty) {
        await MovieFiles.delete(outputPath);
      }
      rethrow;
    } finally {
      renderer?.dispose();
      for (final image in backgrounds.values) {
        image.dispose();
      }
      for (final image in portraits.values) {
        image.dispose();
      }
      encoder.dispose();
    }
  }

  /// Saves an already-rendered movie again, without encoding it twice.
  Future<MovieDeliveryResult> resave({
    required String title,
    required String path,
    required bool hasAudio,
    Uint8List? bytes,
  }) async {
    return _delivery.save(
      title: title,
      path: path,
      bytes: bytes,
      hasAudio: hasAudio,
    );
  }

  List<AiCharacter> _charactersInMovie(
    MovieModel movie,
    Map<String, AiCharacter> characters,
  ) {
    final ids = <String>{
      for (final scene in movie.scenes)
        for (final member in scene.characters) member.characterId,
    };

    return [
      for (final id in ids)
        if (characters[id] != null) characters[id]!,
    ];
  }

  Future<Uint8List?> _download(String url) async {
    try {
      return await CloudflareMediaService.instance.downloadMedia(url);
    } catch (error) {
      debugPrint('Movie picture could not be downloaded: $error');
      return null;
    }
  }
}

/// Chooses a starting export profile.
///
/// This is a default, not a measurement: the app has no reliable per-device
/// render benchmark, so it opens on the profile that is most likely to finish,
/// and the user can pick any of the three.
class MovieProfileAdvisor {
  const MovieProfileAdvisor._();

  static MovieRenderProfile recommend({bool isWeb = kIsWeb}) {
    // Web runs through a software rasteriser and a shared tab budget, where the
    // measured encode cost at 720p was far above real time. Mobile starts at
    // Balanced, which fits a mid-range phone without being the lowest setting.
    return isWeb
        ? MovieRenderProfile.batterySaver
        : MovieRenderProfile.balanced;
  }

  /// The profile to suggest after a failed or very slow export.
  static MovieRenderProfile stepDown(MovieRenderProfile profile) {
    switch (profile) {
      case MovieRenderProfile.high:
        return MovieRenderProfile.balanced;
      case MovieRenderProfile.balanced:
        return MovieRenderProfile.batterySaver;
      case MovieRenderProfile.batterySaver:
        return MovieRenderProfile.batterySaver;
    }
  }
}
