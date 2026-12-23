import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:yoked_in/ai/characters/character_model.dart';
import 'package:yoked_in/ai/movies/delivery/movie_delivery.dart';
import 'package:yoked_in/ai/movies/delivery/movie_files.dart';
import 'package:yoked_in/ai/movies/encode/movie_encoder.dart';
import 'package:yoked_in/ai/movies/models/movie_model.dart';
import 'package:yoked_in/ai/movies/services/movie_export_service.dart';
import 'package:yoked_in/ai/movies/services/movie_render_manifest.dart';
import 'package:yoked_in/ai/movies/services/render_limits.dart';
import 'package:yoked_in/ai/movies/services/render_save_service.dart';
import 'package:yoked_in/ai/movies/services/render_service_client.dart';
import 'package:yoked_in/services/cloudflare_media_service.dart';

/// Renders a movie on the local Docker render service.
///
/// The sequence is: build the voices (the same [MovieVoiceBuilder] the device
/// export uses), upload the mixed dialogue, submit the manifest, poll, download
/// and then hand the file to the existing [MovieDelivery]. The device renderer
/// is untouched and stays available as the fallback.
class MovieServerExportService {
  MovieServerExportService({
    required this.client,
    MovieDelivery? delivery,
    RenderSaveService? saveService,
    Future<Uint8List?> Function(String url)? mediaDownloader,
  })  : _delivery = delivery ?? const MovieDelivery(),
        _saveService = saveService ??
            RenderSaveService(delivery: delivery ?? const MovieDelivery()),
        _mediaDownloader = mediaDownloader;

  final RenderServiceClient client;
  final MovieDelivery _delivery;
  final RenderSaveService _saveService;
  final Future<Uint8List?> Function(String url)? _mediaDownloader;

  bool _cancelled = false;

  bool get isCancelled => _cancelled;

  void cancel() {
    _cancelled = true;
  }

  /// How long to wait for a server render before giving up. Shared with
  /// Creator Editor and aligned with the 30-minute maximum render duration.
  static const Duration maxWait = RenderLimits.maxRenderWait;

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

    bool cancelled() => _cancelled || (isCancelled?.call() ?? false);

    void report(
      MovieExportPhase phase,
      double fraction,
      String message,
    ) {
      onProgress?.call(
        MovieExportProgress(
          phase: phase,
          fraction: fraction.clamp(0.0, 1.0),
          message: message,
        ),
      );
    }

    report(MovieExportPhase.preparing, 0.01, 'Checking the render service');

    // Fail fast with a useful message when Docker is not running.
    final health = await client.health();
    final ffmpeg = (health['ffmpeg'] ?? '').toString();
    debugPrint('Render service ready: $ffmpeg');

    if (cancelled()) {
      throw const MovieEncodeException('The export was cancelled.');
    }

    // ---- 1. pictures ------------------------------------------------
    // The media Worker only answers the signed-in owner's Firebase token, and
    // the render service can never present one, so every R2 URL it fetched
    // came back 401 and the scenes were drawn without their backgrounds. The
    // pictures are downloaded here, where the token exists, and uploaded as
    // job assets; the manifest then references asset ids instead of URLs.
    final sceneImageAssetIds = <int, String>{};
    final portraitAssetIds = <String, String>{};
    final pictures = _pictures(
      movie,
      characters,
      sceneImageAssetIds,
      portraitAssetIds,
    );

    if (pictures.isNotEmpty) {
      report(MovieExportPhase.uploading, 0.03, 'Uploading the pictures');

      for (var index = 0; index < pictures.length; index += 1) {
        if (cancelled()) {
          throw const MovieEncodeException('The export was cancelled.');
        }

        final picture = pictures[index];
        final bytes = await _fetchPicture(picture.url);

        if (bytes != null && bytes.isNotEmpty) {
          try {
            final assetId = await client.uploadAsset(
              bytes: bytes,
              filename: picture.filename,
              contentType: 'image/jpeg',
            );
            picture.keep(assetId);
          } on RenderServiceException catch (error) {
            // A missing scene image would produce a render that references an
            // inaccessible/missing asset. Fail clearly so the user can retry.
            throw MovieEncodeException(
              'Scene picture ${picture.filename} could not be uploaded: ${error.message}',
            );
          }
        } else {
          // No bytes means we cannot upload a cloud-safe asset reference.
          // Failing here avoids silently submitting a manifest that points at
          // an image the render service cannot access.
          throw MovieEncodeException(
            'Scene picture ${picture.filename} could not be read for upload. '
            'Check the image is available and try again.',
          );
        }

        report(
          MovieExportPhase.uploading,
          0.03 + ((index + 1) / pictures.length) * 0.07,
          'Uploading pictures ${index + 1} of ${pictures.length}',
        );
      }
    }

    // ---- 2. dialogue ------------------------------------------------
    var dialogueAssetId = '';
    if (hasSpeech && audioWavPath.trim().isNotEmpty) {
      report(MovieExportPhase.uploading, 0.11, 'Uploading the dialogue audio');

      final bytes = await readMovieFile(audioWavPath);
      if (bytes == null || bytes.isEmpty) {
        throw const MovieEncodeException(
          'The mixed dialogue audio could not be read. Render with this device '
          'instead.',
        );
      }

      try {
        dialogueAssetId = await client.uploadAsset(
          bytes: bytes,
          filename: 'dialogue.wav',
          contentType: 'audio/wav',
        );
      } on RenderServiceException catch (error) {
        throw MovieEncodeException(
          'The mixed dialogue audio could not be uploaded: ${error.message}',
        );
      }
      report(MovieExportPhase.uploading, 0.14, 'Dialogue uploaded');
    }

    if (cancelled()) {
      throw const MovieEncodeException('The export was cancelled.');
    }

    // ---- 3. submit ---------------------------------------------------
    final manifest = MovieRenderManifest.build(
      movie: movie,
      characters: characters,
      profile: profile,
      dialogueMixAssetId: dialogueAssetId,
      sceneImageAssetIds: sceneImageAssetIds,
      portraitAssetIds: portraitAssetIds,
    );

    report(MovieExportPhase.preparing, 0.15, 'Submitting the movie');
    var job = await client.submit(manifest);

    // ---- 4. poll -----------------------------------------------------
    final deadline = DateTime.now().add(maxWait);
    var consecutiveErrors = 0;

    while (true) {
      if (cancelled()) {
        await _cancelQuietly(job.id);
        throw const MovieEncodeException('The export was cancelled.');
      }

      if (job.isCompleted) {
        if (job.isCloudVideoUnavailable) {
          throw MovieEncodeException(job.cloudUnavailableMessage);
        }
        break;
      }

      if (job.status == 'failed') {
        throw MovieEncodeException(
          job.error.trim().isEmpty
              ? 'The render service could not render this movie.'
              : job.error,
        );
      }

      if (job.isCancelled) {
        throw const MovieEncodeException('The export was cancelled.');
      }

      if (DateTime.now().isAfter(deadline)) {
        await _cancelQuietly(job.id);
        throw const MovieEncodeException(
          'The render service took too long, so the job was cancelled. Try a '
          'lower quality or render with this device.',
        );
      }

      final phase = switch (job.status) {
        'queued' => 'Waiting for a free render slot',
        'downloading' => 'Downloading the pictures',
        'rendering' => job.totalFrames > 0
            ? 'Rendering frame ${job.framesDone} of ${job.totalFrames}'
            : 'Rendering on the server',
        'finalizing' => 'Finishing the file',
        _ => job.phase.isEmpty ? 'Rendering' : job.phase,
      };

      report(
        MovieExportPhase.rendering,
        0.16 + (job.progress / 100) * 0.76,
        phase,
      );

      await Future<void>.delayed(const Duration(milliseconds: 1500));

      try {
        job = await client.job(job.id);
        consecutiveErrors = 0;
      } on RenderServiceException catch (error) {
        // A brief network blip should not lose a render that is nearly done.
        consecutiveErrors += 1;
        if (consecutiveErrors >= 4 || error.statusCode == 404) rethrow;
        report(
          MovieExportPhase.rendering,
          0.16 + (job.progress / 100) * 0.76,
          'Reconnecting to the render service',
        );
        await Future<void>.delayed(const Duration(seconds: 2));
      }
    }

    final width = job.width > 0 ? job.width : profile.width;
    final height = job.height > 0 ? job.height : profile.height;
    final durationMs = job.durationMs > 0 ? job.durationMs : 0;

    // ---- 5. cloud Web: signed browser download + explicit confirmation ---
    if (kIsWeb && client.isCloudBackend) {
      report(
          MovieExportPhase.downloading, 0.94, 'Starting the browser download');
      try {
        final web = await _saveService.startWebCloudDownload(
          client: client,
          jobId: job.id,
          title: movie.title,
        );
        return MovieExportOutcome(
          result: MovieEncodeResult(
            path: '',
            bytes: null,
            width: width,
            height: height,
            durationMs: durationMs,
            sizeBytes: job.sizeBytes,
            hasAudio: job.hasAudio,
          ),
          saved: false,
          savedTo: '',
          awaitingWebConfirmation: true,
          confirmationJobId: job.id,
          confirmationMessage: web.confirmationMessage,
        );
      } on RenderSaveException catch (error) {
        throw MovieEncodeException(error.message);
      }
    }

    // ---- 6. mobile: stream to a temp file, save, then confirm cloud save --
    if (!kIsWeb) {
      report(
          MovieExportPhase.downloading, 0.92, 'Downloading the finished MP4');
      final workDirectory = await MovieFiles.workDirectory();
      try {
        final saved = await _saveService.saveToDevice(
          client: client,
          jobId: job.id,
          title: movie.title,
          workDirectory: workDirectory,
          filenamePrefix: 'movie_server',
          hasAudio: job.hasAudio,
          isCancelled: cancelled,
          onDownloadProgress: (received, total) {
            final expected = total ?? 0;
            if (expected > 0) {
              final fraction = (received / expected).clamp(0.0, 1.0);
              report(
                MovieExportPhase.downloading,
                0.92 + fraction * 0.05,
                'Downloading the finished MP4 (${(fraction * 100).round()}%)',
              );
            } else {
              report(
                MovieExportPhase.downloading,
                0.93,
                'Downloading the finished MP4 '
                '(${(received / (1024 * 1024)).toStringAsFixed(1)} MB)',
              );
            }
          },
        );
        if (saved.saved) {
          report(MovieExportPhase.saving, 0.98, 'Saved to ${saved.savedTo}');
        }
        return MovieExportOutcome(
          result: MovieEncodeResult(
            path: saved.path,
            bytes: null,
            width: width,
            height: height,
            durationMs: durationMs,
            sizeBytes: saved.sizeBytes > 0 ? saved.sizeBytes : job.sizeBytes,
            hasAudio: job.hasAudio,
          ),
          saved: saved.saved,
          savedTo: saved.savedTo,
          deliveryError: saved.deliveryError,
          confirmationJobId: saved.confirmationJobId,
          confirmationWarning: saved.confirmationWarning,
          cloudDeleted: saved.cloudDeleted,
        );
      } on RenderSaveException catch (error) {
        throw MovieEncodeException(error.message);
      }
    }

    // ---- 7. local Docker Web fallback: existing in-memory browser save ----
    report(MovieExportPhase.downloading, 0.94, 'Downloading the finished MP4');
    final Uint8List bytes;
    try {
      bytes = await client.download(job.id);
    } on RenderServiceException catch (error) {
      throw MovieEncodeException(
        '${error.message} The video is still on the render service; try '
        'downloading it again by rendering with the service.',
      );
    }

    if (cancelled()) {
      throw const MovieEncodeException('The export was cancelled.');
    }

    report(MovieExportPhase.saving, 0.98, 'Saving the movie');
    final delivery = await _delivery.save(
      title: movie.title,
      path: '',
      bytes: bytes,
      hasAudio: job.hasAudio,
    );

    return MovieExportOutcome(
      result: MovieEncodeResult(
        path: '',
        bytes: bytes,
        width: width,
        height: height,
        durationMs: durationMs,
        sizeBytes: bytes.length,
        hasAudio: job.hasAudio,
      ),
      saved: delivery.saved,
      savedTo: delivery.label,
      deliveryError: delivery.error,
    );
  }

  /// Every picture the manifest needs, with the slot it fills.
  ///
  /// A picture that cannot be downloaded keeps its URL, so a missing upload
  /// degrades to the previous behaviour instead of losing the scene layout.
  static List<({String filename, String url, void Function(String) keep})>
      _pictures(
    MovieModel movie,
    Map<String, AiCharacter> characters,
    Map<int, String> sceneAssets,
    Map<String, String> portraitAssets,
  ) {
    final pictures =
        <({String filename, String url, void Function(String) keep})>[];

    for (final scene in movie.scenes) {
      final url = scene.imageUrl.trim();
      if (url.isEmpty) continue;
      pictures.add((
        filename: 'scene${scene.index}.jpg',
        url: url,
        keep: (assetId) => sceneAssets[scene.index] = assetId,
      ));
    }

    for (final entry in characters.entries) {
      final url = entry.value.imageUrl.trim();
      if (url.isEmpty) continue;
      pictures.add((
        filename: 'portrait_${entry.key}.jpg',
        url: url,
        keep: (assetId) => portraitAssets[entry.key] = assetId,
      ));
    }

    return pictures;
  }

  Future<Uint8List?> _fetchPicture(String url) async {
    try {
      final downloader = _mediaDownloader;
      if (downloader != null) return await downloader(url);
      return await CloudflareMediaService.instance.downloadMedia(url);
    } catch (error) {
      debugPrint('Movie picture could not be downloaded: $error');
      return null;
    }
  }

  Future<void> _cancelQuietly(String jobId) async {
    try {
      await client.cancel(jobId);
    } catch (error) {
      debugPrint('Render cancel could not reach the service: $error');
    }
  }
}
