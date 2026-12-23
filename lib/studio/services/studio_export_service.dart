import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:yoked_in/ai/movies/delivery/movie_delivery.dart';
import 'package:yoked_in/studio/encode/studio_encoder.dart';
import 'package:yoked_in/studio/engine/studio_audio_engine.dart';
import 'package:yoked_in/studio/engine/studio_frame_renderer.dart';
import 'package:yoked_in/studio/media/studio_media_cache.dart';
import 'package:yoked_in/studio/media/studio_media_source.dart';
import 'package:yoked_in/studio/model/studio_project.dart';

enum StudioExportPhase {
  preparing('Preparing'),
  audio('Mixing audio'),
  rendering('Rendering frames'),
  encoding('Finishing the file'),
  saving('Saving'),
  done('Done');

  const StudioExportPhase(this.label);

  final String label;
}

class StudioExportProgress {
  const StudioExportProgress({
    required this.phase,
    required this.fraction,
    this.frame = 0,
    this.totalFrames = 0,
    this.message = '',
  });

  final StudioExportPhase phase;
  final double fraction;
  final int frame;
  final int totalFrames;
  final String message;
}

class StudioExportOutcome {
  const StudioExportOutcome({
    required this.result,
    required this.saved,
    required this.savedTo,
    this.deliveryError = '',
    this.warning = '',
    this.awaitingWebConfirmation = false,
    this.confirmationJobId = '',
    this.confirmationMessage = '',
    this.cloudDeleted = false,
  });

  final StudioEncodeResult result;
  final bool saved;
  final String savedTo;
  final String deliveryError;
  final String warning;

  /// Cloud Web: browser download started, explicit confirmation is required.
  final bool awaitingWebConfirmation;
  final String confirmationJobId;
  final String confirmationMessage;
  final bool cloudDeleted;

  StudioExportOutcome copyWith({
    String? savedTo,
    String? deliveryError,
    String? warning,
    bool? saved,
    bool? awaitingWebConfirmation,
    String? confirmationMessage,
    bool? cloudDeleted,
  }) {
    return StudioExportOutcome(
      result: result,
      saved: saved ?? this.saved,
      savedTo: savedTo ?? this.savedTo,
      deliveryError: deliveryError ?? this.deliveryError,
      warning: warning ?? this.warning,
      awaitingWebConfirmation:
          awaitingWebConfirmation ?? this.awaitingWebConfirmation,
      confirmationJobId: confirmationJobId,
      confirmationMessage: confirmationMessage ?? this.confirmationMessage,
      cloudDeleted: cloudDeleted ?? this.cloudDeleted,
    );
  }

  StudioExportRecord toRecord() => StudioExportRecord(
        path: result.path,
        width: result.width,
        height: result.height,
        fps: 0,
        durationMs: result.durationMs,
        sizeBytes: result.sizeBytes,
        hasAudio: result.hasAudio,
        finishedAt: DateTime.now(),
        savedTo: savedTo,
      );
}

/// Renders and saves one Studio project.
///
/// Frames are rendered by the same [StudioFrameRenderer] the preview uses, in a
/// strictly linear loop, so memory stays flat and cancelling is immediate. All
/// of it runs on the device: the only outbound step in this class is none.
class StudioExportService {
  StudioExportService({
    required this.media,
    MovieDelivery? delivery,
  }) : _delivery = delivery ?? const MovieDelivery();

  final StudioMediaCache media;
  final MovieDelivery _delivery;

  bool _cancelled = false;

  bool get isCancelled => _cancelled;

  void cancel() {
    _cancelled = true;
  }

  /// Rough output size for the settings and project length.
  static int estimateBytes(StudioProject project) =>
      project.exportSettings.estimatedBytes(project.durationMs);

  Future<StudioExportOutcome> export({
    required StudioProject project,
    void Function(StudioExportProgress progress)? onProgress,
    bool Function()? isCancelled,
  }) async {
    _cancelled = false;

    if (project.isEmpty) {
      throw const StudioEncodeException(
        'This project is empty. Add a clip before exporting.',
      );
    }

    final settings = project.exportSettings;
    final duration = project.durationMs;
    if (duration <= 0) {
      throw const StudioEncodeException('This project has no length yet.');
    }

    final encoder = createStudioEncoder();
    if (encoder == null) {
      throw const StudioEncodeException(
        'Export is not available on this device/build.',
      );
    }

    final platform = createStudioMediaPlatform();
    final renderer = StudioFrameRenderer(
      project: project,
      media: media,
      width: settings.width,
      height: settings.height,
      // The encoder declares `settings.fps`, so the frame timestamps must be
      // counted at that rate too.
      fps: settings.fps,
    );

    String audioPath = '';
    Uint8List? audioBytes;
    String outputPath = '';
    var keepFile = false;

    try {
      onProgress?.call(
        const StudioExportProgress(
          phase: StudioExportPhase.preparing,
          fraction: 0,
          message: 'Preparing the project',
        ),
      );

      // ---- audio ----
      if (settings.includeAudio && project.hasAudio) {
        onProgress?.call(
          const StudioExportProgress(
            phase: StudioExportPhase.audio,
            fraction: 0,
            message: 'Mixing the audio tracks',
          ),
        );

        final mix = await StudioAudioEngine(
          project: project,
          media: media,
          sampleRate: settings.audioKbps >= 192 ? 48000 : 44100,
        ).mix(
          onProgress: (value) => onProgress?.call(
            StudioExportProgress(
              phase: StudioExportPhase.audio,
              fraction: value * 0.15,
              message: 'Mixing audio',
            ),
          ),
        );

        if (mix.hasAudio && mix.wav.isNotEmpty) {
          audioBytes = mix.wav;
          if (!platform.isWeb) {
            final directory = await platform.workDirectory();
            if (directory.isNotEmpty) {
              audioPath =
                  '$directory/studio_audio_${DateTime.now().millisecondsSinceEpoch}.wav';
              final written = await platform.writeBytes(audioPath, mix.wav);
              if (!written) audioPath = '';
            }
          }
        }
      }

      if (_isStopped(isCancelled)) {
        throw const StudioEncodeException('The export was cancelled.');
      }

      // ---- output destination ----
      if (!platform.isWeb) {
        final directory = await platform.workDirectory();
        if (directory.isNotEmpty) {
          outputPath =
              '$directory/studio_${DateTime.now().millisecondsSinceEpoch}.mp4';
        }
      }

      final totalFrames = renderer.frameCount;
      if (totalFrames <= 0) {
        throw const StudioEncodeException(
            'This project is too short to render.');
      }

      await encoder.start(
        StudioEncodeRequest(
          width: settings.width,
          height: settings.height,
          fps: settings.fps,
          durationMs: duration,
          bitrateKbps: settings.videoKbps,
          audioKbps: settings.audioKbps,
          audioWavPath: audioPath,
          audioWavBytes: platform.isWeb ? audioBytes : null,
          outputPath: outputPath,
          title: project.name,
        ),
      );

      onProgress?.call(
        StudioExportProgress(
          phase: StudioExportPhase.rendering,
          fraction: 0.15,
          totalFrames: totalFrames,
          message: 'Rendering ${settings.width}×${settings.height} at '
              '${settings.fps} fps',
        ),
      );

      for (var index = 0; index < totalFrames; index += 1) {
        if (_isStopped(isCancelled)) {
          await encoder.cancel();
          throw const StudioEncodeException('The export was cancelled.');
        }

        final timeMs = renderer.frameTimeMs(index);
        final rgba = await renderer.renderRgba(timeMs);

        await encoder.addFrame(
          rgba: rgba,
          timestampMs: timeMs,
          keyFrame: index % math.max(1, settings.fps) == 0,
        );

        onProgress?.call(
          StudioExportProgress(
            phase: StudioExportPhase.rendering,
            fraction: 0.15 + 0.75 * (index + 1) / totalFrames,
            frame: index + 1,
            totalFrames: totalFrames,
            message: 'Frame ${index + 1} of $totalFrames',
          ),
        );

        if ((index + 1) % 6 == 0) {
          await Future<void>.delayed(Duration.zero);
        }
      }

      onProgress?.call(
        StudioExportProgress(
          phase: StudioExportPhase.encoding,
          fraction: 0.92,
          totalFrames: totalFrames,
          message: 'Finishing the MP4',
        ),
      );

      final result = await encoder.finish();
      if (!result.isUsable) {
        throw const StudioEncodeException(
          'The encoder did not produce a playable file.',
        );
      }
      keepFile = true;

      onProgress?.call(
        const StudioExportProgress(
          phase: StudioExportPhase.saving,
          fraction: 0.97,
          message: 'Saving to your device',
        ),
      );

      final delivery = await _delivery.save(
        title: project.name,
        path: result.path,
        bytes: result.bytes,
        hasAudio: result.hasAudio,
      );

      onProgress?.call(
        const StudioExportProgress(
          phase: StudioExportPhase.done,
          fraction: 1,
          message: 'Done',
        ),
      );

      return StudioExportOutcome(
        result: result,
        saved: delivery.saved,
        savedTo: delivery.label,
        deliveryError: delivery.error,
        warning: encoder.warning,
      );
    } catch (error) {
      if (!keepFile && outputPath.isNotEmpty) {
        await platform.deleteFile(outputPath);
      }
      rethrow;
    } finally {
      if (audioPath.isNotEmpty) {
        await platform.deleteFile(audioPath);
      }
      renderer.dispose();
      encoder.dispose();
    }
  }

  bool _isStopped(bool Function()? isCancelled) =>
      _cancelled || (isCancelled?.call() ?? false);
}
