import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:yoked_in/ai/movies/delivery/movie_delivery.dart';
import 'package:yoked_in/ai/movies/delivery/movie_files.dart';
import 'package:yoked_in/ai/movies/services/render_limits.dart';
import 'package:yoked_in/ai/movies/services/render_save_service.dart';
import 'package:yoked_in/ai/movies/services/render_service_client.dart';
import 'package:yoked_in/studio/encode/studio_encoder.dart';
import 'package:yoked_in/studio/engine/studio_audio_engine.dart';
import 'package:yoked_in/studio/media/studio_media_cache.dart';
import 'package:yoked_in/studio/model/studio_asset.dart';
import 'package:yoked_in/studio/model/studio_project.dart';
import 'package:yoked_in/studio/services/studio_export_service.dart';
import 'package:yoked_in/studio/services/studio_render_manifest.dart';

/// Renders a Studio project on the local Docker render service.
///
/// This is the same contract Movie Studio uses: the device only prepares what
/// it uniquely can (the audio mix, which is cheap) and uploads the source
/// media; the container draws every frame and encodes the MP4; the finished
/// file is downloaded and saved through the normal [MovieDelivery] path.
///
/// Nothing here paints a frame or runs an encoder, which is exactly why a
/// long timeline can no longer crash or overheat the phone.
class StudioServerExportService {
  StudioServerExportService({
    required this.client,
    required this.media,
    MovieDelivery? delivery,
    RenderSaveService? saveService,
  })  : _delivery = delivery ?? const MovieDelivery(),
        _saveService = saveService ??
            RenderSaveService(delivery: delivery ?? const MovieDelivery());

  final RenderServiceClient client;
  final StudioMediaCache media;
  final MovieDelivery _delivery;
  final RenderSaveService _saveService;

  bool _cancelled = false;

  bool get isCancelled => _cancelled;

  void cancel() {
    _cancelled = true;
  }

  /// Shared with Storyteller and aligned with the 30-minute render cap (plus
  /// five minutes for queueing, startup, upload and download).
  static const Duration maxWait = RenderLimits.maxRenderWait;

  Future<StudioExportOutcome> export({
    required StudioProject project,
    void Function(StudioExportProgress progress)? onProgress,
    bool Function()? isCancelled,
  }) async {
    _cancelled = false;

    bool cancelled() => _cancelled || (isCancelled?.call() ?? false);

    void report(
      StudioExportPhase phase,
      double fraction,
      String message, {
      int frame = 0,
      int totalFrames = 0,
    }) {
      onProgress?.call(
        StudioExportProgress(
          phase: phase,
          fraction: fraction.clamp(0.0, 1.0),
          frame: frame,
          totalFrames: totalFrames,
          message: message,
        ),
      );
    }

    if (project.isEmpty) {
      throw const StudioEncodeException(
        'This project is empty. Add a clip before exporting.',
      );
    }
    if (project.durationMs <= 0) {
      throw const StudioEncodeException('This project has no length yet.');
    }

    final settings = project.exportSettings;

    report(StudioExportPhase.preparing, 0.01, 'Checking the render service');
    try {
      await client.health();
    } on RenderServiceException {
      rethrow;
    }

    if (cancelled()) {
      throw const StudioEncodeException('The export was cancelled.');
    }

    // ---- 1. audio: mixed here, because only the device has the sources ----
    var audioAssetId = '';
    var hasAudio = false;

    if (settings.includeAudio && project.hasAudio) {
      report(StudioExportPhase.audio, 0.02, 'Mixing the audio tracks');

      final mix = await StudioAudioEngine(
        project: project,
        media: media,
        sampleRate: settings.audioKbps >= 192 ? 48000 : 44100,
      ).mix(
        onProgress: (value) => report(
          StudioExportPhase.audio,
          0.02 + value * 0.06,
          'Mixing audio',
        ),
      );

      if (cancelled()) {
        throw const StudioEncodeException('The export was cancelled.');
      }

      if (mix.hasAudio && mix.wav.isNotEmpty) {
        report(StudioExportPhase.audio, 0.08, 'Uploading the audio mix');
        try {
          audioAssetId = await client.uploadAsset(
            bytes: mix.wav,
            filename: 'studio_audio.wav',
            contentType: 'audio/wav',
          );
        } on RenderServiceException catch (error) {
          // Failing here keeps the manifest from referencing a missing audio
          // asset and tells the user which upload failed.
          throw StudioEncodeException(
            'The audio mix could not be uploaded: ${error.message}',
          );
        }
        hasAudio = true;
      }
    }

    // ---- 2. source media ------------------------------------------------
    final wanted = StudioRenderManifest.requiredAssetIds(project);
    final uploaded = <String, String>{};
    var index = 0;

    for (final assetId in wanted) {
      if (cancelled()) {
        throw const StudioEncodeException('The export was cancelled.');
      }
      index += 1;

      final asset = project.assetFor(assetId);
      if (asset == null) continue;

      report(
        StudioExportPhase.preparing,
        0.1 + 0.35 * (index / wanted.length),
        'Uploading ${asset.name.isEmpty ? assetId : asset.name} '
        '($index of ${wanted.length})',
      );

      final bytes = await _readAsset(asset);
      if (bytes == null || bytes.isEmpty) {
        throw StudioEncodeException(
          '${asset.name.isEmpty ? assetId : asset.name} could not be read. '
          'Relink the media and try again.',
        );
      }

      try {
        uploaded[assetId] = await _upload(asset, bytes);
      } on RenderServiceException catch (error) {
        throw StudioEncodeException(
          '${asset.name.isEmpty ? assetId : asset.name} could not be '
          'uploaded: ${error.message}',
        );
      }
    }

    if (cancelled()) {
      throw const StudioEncodeException('The export was cancelled.');
    }

    // ---- 3. submit --------------------------------------------------------
    final manifest = StudioRenderManifest.build(
      project: project,
      assetIds: uploaded,
      audioAssetId: audioAssetId,
      includeAudio: hasAudio,
    );

    report(StudioExportPhase.preparing, 0.47, 'Sending the project to render');
    var job = await client.submit(manifest);

    // ---- 4. poll ----------------------------------------------------------
    final deadline = DateTime.now().add(maxWait);
    var consecutiveErrors = 0;

    while (true) {
      if (cancelled()) {
        await _cancelQuietly(job.id);
        throw const StudioEncodeException('The export was cancelled.');
      }

      if (job.isCompleted) {
        if (job.isCloudVideoUnavailable) {
          throw StudioEncodeException(job.cloudUnavailableMessage);
        }
        break;
      }

      if (job.status == 'failed') {
        throw StudioEncodeException(
          job.error.trim().isEmpty
              ? 'The render service could not render this project.'
              : job.error,
        );
      }

      if (job.isCancelled) {
        throw const StudioEncodeException('The export was cancelled.');
      }

      if (DateTime.now().isAfter(deadline)) {
        await _cancelQuietly(job.id);
        throw const StudioEncodeException(
          'The render service took too long, so the job was cancelled.',
        );
      }

      final phase = switch (job.status) {
        'queued' => 'Waiting for a free render slot',
        'downloading' => 'Reading the uploaded media',
        'rendering' => job.totalFrames > 0
            ? 'Rendering frame ${job.framesDone} of ${job.totalFrames}'
            : 'Rendering on the render service',
        'finalizing' => 'Finishing the file',
        _ => job.phase.isEmpty ? 'Rendering' : job.phase,
      };

      report(
        StudioExportPhase.rendering,
        0.47 + (job.progress / 100) * 0.44,
        phase,
        frame: job.framesDone,
        totalFrames: job.totalFrames,
      );

      await Future<void>.delayed(const Duration(milliseconds: 1500));

      try {
        job = await client.job(job.id);
        consecutiveErrors = 0;
      } on RenderServiceException catch (error) {
        consecutiveErrors += 1;
        if (consecutiveErrors >= 4 || error.statusCode == 404) rethrow;
        report(
          StudioExportPhase.rendering,
          0.47 + (job.progress / 100) * 0.44,
          'Reconnecting to the render service',
        );
        await Future<void>.delayed(const Duration(seconds: 2));
      }
    }

    final width = job.width > 0 ? job.width : settings.width;
    final height = job.height > 0 ? job.height : settings.height;
    final durationMs = job.durationMs > 0 ? job.durationMs : project.durationMs;

    // ---- 5. cloud Web: signed browser download + explicit confirmation ----
    if (kIsWeb && client.isCloudBackend) {
      report(StudioExportPhase.encoding, 0.93, 'Starting the browser download');
      try {
        final web = await _saveService.startWebCloudDownload(
          client: client,
          jobId: job.id,
          title: project.name,
        );
        return StudioExportOutcome(
          result: StudioEncodeResult(
            path: '',
            bytes: null,
            width: width,
            height: height,
            durationMs: durationMs,
            sizeBytes: job.sizeBytes,
            hasAudio: job.hasAudio || hasAudio,
          ),
          saved: false,
          savedTo: '',
          awaitingWebConfirmation: true,
          confirmationJobId: job.id,
          confirmationMessage: web.confirmationMessage,
          warning: '',
        );
      } on RenderSaveException catch (error) {
        throw StudioEncodeException(error.message);
      }
    }

    // ---- 6. mobile: stream to temp file, save, then confirm cloud save ----
    if (!kIsWeb) {
      report(StudioExportPhase.encoding, 0.92, 'Downloading the finished MP4');
      final workDirectory = await MovieFiles.workDirectory();
      try {
        final saved = await _saveService.saveToDevice(
          client: client,
          jobId: job.id,
          title: project.name,
          workDirectory: workDirectory,
          filenamePrefix: 'studio_server',
          hasAudio: hasAudio || job.hasAudio,
          isCancelled: cancelled,
          onDownloadProgress: (received, total) {
            final expected = total ?? 0;
            if (expected > 0) {
              final fraction = (received / expected).clamp(0.0, 1.0);
              report(
                StudioExportPhase.encoding,
                0.92 + fraction * 0.04,
                'Downloading the finished MP4 (${(fraction * 100).round()}%)',
              );
            } else {
              report(
                StudioExportPhase.encoding,
                0.93,
                'Downloading the finished MP4 '
                '(${(received / (1024 * 1024)).toStringAsFixed(1)} MB)',
              );
            }
          },
        );
        if (saved.saved) {
          report(StudioExportPhase.saving, 0.97, 'Saved to ${saved.savedTo}');
        }
        report(StudioExportPhase.done, 1, 'Done');
        return StudioExportOutcome(
          result: StudioEncodeResult(
            path: saved.path,
            bytes: null,
            width: width,
            height: height,
            durationMs: durationMs,
            sizeBytes: saved.sizeBytes > 0 ? saved.sizeBytes : job.sizeBytes,
            hasAudio: job.hasAudio || hasAudio,
          ),
          saved: saved.saved,
          savedTo: saved.savedTo,
          deliveryError: saved.deliveryError,
          warning: saved.confirmationWarning,
          confirmationJobId: saved.confirmationJobId,
          cloudDeleted: saved.cloudDeleted,
        );
      } on RenderSaveException catch (error) {
        throw StudioEncodeException(error.message);
      }
    }

    // ---- 7. local Docker Web fallback: existing in-memory browser save -----
    report(StudioExportPhase.encoding, 0.93, 'Downloading the finished MP4');
    final Uint8List bytes;
    try {
      bytes = await client.download(job.id);
    } on RenderServiceException catch (error) {
      throw StudioEncodeException(
        '${error.message} The video is still on the render service.',
      );
    }

    if (cancelled()) {
      throw const StudioEncodeException('The export was cancelled.');
    }

    report(StudioExportPhase.saving, 0.97, 'Saving to your device');
    final delivery = await _delivery.save(
      title: project.name,
      path: '',
      bytes: bytes,
      hasAudio: hasAudio,
    );

    report(StudioExportPhase.done, 1, 'Done');

    return StudioExportOutcome(
      result: StudioEncodeResult(
        path: '',
        bytes: bytes,
        width: width,
        height: height,
        durationMs: durationMs,
        sizeBytes: bytes.length,
        hasAudio: job.hasAudio || hasAudio,
      ),
      saved: delivery.saved,
      savedTo: delivery.label,
      deliveryError: delivery.error,
    );
  }

  Future<Uint8List?> _readAsset(StudioAsset asset) async {
    try {
      return await media.bytes(asset.path);
    } catch (error) {
      debugPrint('Studio asset ${asset.id} could not be read: $error');
      return null;
    }
  }

  Future<String> _upload(StudioAsset asset, Uint8List bytes) {
    return client.uploadAsset(
      bytes: bytes,
      filename: _filename(asset),
      contentType: _contentType(asset),
    );
  }

  static String _filename(StudioAsset asset) {
    final name = asset.name.trim();
    final extension = asset.kind == StudioAssetKind.video
        ? 'mp4'
        : asset.kind == StudioAssetKind.audio
            ? 'wav'
            : 'jpg';
    if (name.isEmpty) return '${asset.id}.$extension';
    if (name.contains('.')) return name;
    return '$name.$extension';
  }

  static String _contentType(StudioAsset asset) {
    switch (asset.kind) {
      case StudioAssetKind.video:
        return 'video/mp4';
      case StudioAssetKind.audio:
        return 'audio/wav';
      case StudioAssetKind.image:
        return 'image/jpeg';
    }
  }

  Future<void> _cancelQuietly(String jobId) async {
    try {
      await client.cancel(jobId);
    } catch (error) {
      debugPrint('Studio render cancel could not reach the service: $error');
    }
  }
}
