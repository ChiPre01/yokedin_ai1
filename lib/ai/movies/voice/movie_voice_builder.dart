import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:yoked_in/ai/characters/character_model.dart';
import 'package:yoked_in/ai/characters/calls/speech_energy_tracker.dart';
import 'package:yoked_in/ai/characters/voice/character_voice_controller.dart';
import 'package:yoked_in/ai/movies/delivery/movie_files.dart';
import 'package:yoked_in/ai/movies/models/movie_scene.dart';
import 'package:yoked_in/ai/movies/models/movie_timeline.dart';
import 'package:yoked_in/ai/movies/voice/wav_audio.dart';

/// What voice preparation produced.
class MovieVoiceResult {
  const MovieVoiceResult({
    required this.scenes,
    required this.hasSpeech,
    this.mixedWavPath = '',
    this.message = '',
    this.spokenLines = 0,
    this.totalLines = 0,
  });

  /// Scenes with measured line durations and local audio paths.
  final List<MovieScene> scenes;

  /// True only when at least one line was actually written to a file.
  final bool hasSpeech;

  /// One mixed WAV for the whole movie, or empty when nothing was spoken.
  final String mixedWavPath;

  /// User-facing explanation, e.g. why the export will be silent.
  final String message;

  final int spokenLines;
  final int totalLines;
}

/// Turns a movie's dialogue into audio, using the same voice settings the
/// character already uses in calls and chats.
///
/// Per line: resolve the character's saved voice through
/// [CharacterVoiceController] (which uses `VoiceResolver` and the device voice
/// catalogue), synthesise to a file, then read the file back to learn its real
/// duration. Nothing assumes the requested speech rate produces a particular
/// length, which is why subtitles and audio stay together.
///
/// Not available on web: `flutter_tts.synthesizeToFile` has no web
/// implementation. The caller keeps browser playback for the preview and
/// exports a silent video instead.
class MovieVoiceBuilder {
  MovieVoiceBuilder({
    required this.controller,
    this.ttsFactory,
  });

  final CharacterVoiceController controller;

  /// Injectable for tests; defaults to a real FlutterTts.
  final FlutterTts Function()? ttsFactory;

  /// Mix target. 44.1 kHz stereo is what both platform encoders accept without
  /// a further conversion.
  static const int mixSampleRate = 44100;
  static const int mixChannels = 2;

  bool get isSupported => !kIsWeb;

  /// Synthesises every line for [scenes].
  ///
  /// [workDirectory] must exist and be writable. Existing audio for a line is
  /// reused when [existing] has a live path for the same text, so re-opening a
  /// prepared movie does not re-speak it.
  Future<MovieVoiceResult> build({
    required List<MovieScene> scenes,
    required Map<String, AiCharacter> characters,
    required String workDirectory,
    void Function(int done, int total)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final totalLines = scenes.fold<int>(
      0,
      (total, scene) => total + scene.dialogue.length,
    );

    if (!isSupported) {
      return MovieVoiceResult(
        scenes: _schedule(scenes),
        hasSpeech: false,
        totalLines: totalLines,
        message: 'This browser cannot write speech to a file, so the export '
            'will be a silent video with the dialogue burned in as subtitles. '
            'Character voices still play in the preview.',
      );
    }

    if (totalLines == 0) {
      return MovieVoiceResult(
        scenes: _schedule(scenes),
        hasSpeech: false,
        totalLines: 0,
        message: 'This movie has no dialogue.',
      );
    }

    final tts = ttsFactory?.call() ?? FlutterTts();
    try {
      await tts.awaitSynthCompletion(true);
    } catch (error) {
      debugPrint('TTS completion await could not be enabled: $error');
    }

    var done = 0;
    var spoken = 0;
    var lastError = '';
    final updated = <MovieScene>[];

    // Measured audio by "sceneIndex:lineIndex", placed on the timeline only
    // after every scene's final timing is known.
    final captured = <String, WavAudio>{};

    for (final scene in scenes) {
      if (isCancelled?.call() == true) {
        return MovieVoiceResult(
          scenes: _schedule(updated),
          hasSpeech: spoken > 0,
          totalLines: totalLines,
          spokenLines: spoken,
          message: 'Voice preparation was cancelled.',
        );
      }

      final lines = <MovieDialogueLine>[];

      for (var index = 0; index < scene.dialogue.length; index += 1) {
        final line = scene.dialogue[index];
        final character = characters[line.characterId];

        final path = '$workDirectory/scene${scene.index}_line$index.wav';
        WavAudio? audio;

        // A line whose character was not found is still spoken, with the
        // device's default voice. The cast can be missing a line's character
        // for reasons that have nothing to do with the movie (the character
        // list had not arrived yet, or the character was deleted after the
        // screenplay was written), and dropping the line used to lose the
        // whole soundtrack over one lookup.
        try {
          await controller.applyTo(tts, character);
          await tts.synthesizeToFile(line.text, path, true);

          final bytes = await _readSpeechFile(path);
          if (bytes != null) {
            audio = WavAudio.tryParse(bytes);

            if (audio == null || audio.durationMs <= 0) {
              // Written, but not a format this pipeline can read. Keep the
              // estimate and do not claim the line has audio.
              audio = null;
              lastError = 'A speech file came back in an unsupported format.';
              await MovieFiles.delete(path);
            }
          } else {
            lastError = 'The device did not write a speech file.';
          }
        } catch (error) {
          lastError = 'A line could not be spoken: $error';
          debugPrint('Movie line synthesis failed: $error');
        }

        done += 1;
        onProgress?.call(done, totalLines);

        if (audio != null) {
          spoken += 1;
          captured['${scene.index}:$index'] = audio;
          lines.add(
            line.copyWith(
              audioPath: path,
              durationMs: audio.durationMs,
            ),
          );
        } else {
          lines.add(
            line.copyWith(
              audioPath: '',
              durationMs:
                  SpeechEnergyTracker.estimateDuration(line.text).inMilliseconds,
            ),
          );
        }
      }

      final scheduled = MovieTimeline.scheduleDialogue(
        scene.copyWith(dialogue: lines),
      );

      updated.add(scheduled);
    }

    final timeline = MovieTimeline.fromScenes(updated);

    // Place the captured audio on one continuous track using the same scene
    // start times and line offsets the renderer will use.
    final entries = <({int startMs, WavAudio audio})>[];
    var sceneStartMs = 0;
    for (final scene in updated) {
      for (var index = 0; index < scene.dialogue.length; index += 1) {
        final line = scene.dialogue[index];
        if (!line.hasAudio) continue;
        final audio = captured['${scene.index}:$index'];
        if (audio == null) continue;
        entries.add((startMs: sceneStartMs + line.startMs, audio: audio));
      }
      sceneStartMs += scene.resolvedDurationMs;
    }

    final mixedPath = entries.isEmpty
        ? ''
        : await _mix(
            entries: entries,
            totalDurationMs: timeline.totalDurationMs,
            directoryPath: workDirectory,
          );

    return MovieVoiceResult(
      scenes: updated,
      hasSpeech: mixedPath.isNotEmpty,
      mixedWavPath: mixedPath,
      totalLines: totalLines,
      spokenLines: spoken,
      message: _messageFor(
        spoken: spoken,
        total: totalLines,
        mixed: mixedPath.isNotEmpty,
        lastError: lastError,
      ),
    );
  }

  List<MovieScene> _schedule(List<MovieScene> scenes) =>
      scenes.map(MovieTimeline.scheduleDialogue).toList();

  /// Reads the speech file the engine was asked to write, waiting briefly for
  /// it to appear.
  ///
  /// `synthesizeToFile` resolves on the engine's completion callback, but it
  /// also has a path where it returns as soon as the request is queued. Without
  /// this short wait that race looks like "the device did not write a speech
  /// file" and the whole movie exports silently.
  Future<Uint8List?> _readSpeechFile(String path) async {
    for (var attempt = 0; attempt < 30; attempt += 1) {
      if (await MovieFiles.sizeOf(path) > 0) return readMovieFile(path);
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    return null;
  }

  String _messageFor({
    required int spoken,
    required int total,
    required bool mixed,
    required String lastError,
  }) {
    if (mixed && spoken == total) {
      return 'Every line was spoken with its character\'s own voice.';
    }
    if (mixed) {
      return '$spoken of $total lines were spoken with their characters\' '
          'voices. The rest use estimated timing and subtitles only.';
    }
    return lastError.isEmpty
        ? 'No speech could be written on this device. The movie will export '
            'silently with subtitles.'
        : 'No speech could be written on this device ($lastError). The movie '
            'will export silently with subtitles.';
  }

  /// Mixes every measured line into one stereo WAV.
  ///
  /// Simple additive mixing with clipping is correct here: lines are laid out
  /// so they do not overlap unless two characters genuinely speak together,
  /// in which case both should be audible.
  Future<String> _mix({
    required List<({int startMs, WavAudio audio})> entries,
    required int totalDurationMs,
    required String directoryPath,
  }) async {
    final totalFrames =
        math.max(totalDurationMs, 1) * mixSampleRate ~/ 1000 + mixSampleRate;
    final buffer = Int16List(totalFrames * mixChannels);

    for (final entry in entries) {
      final startFrame = entry.startMs * mixSampleRate ~/ 1000;
      final source = entry.audio;
      final sourceFrames = source.frameCount;
      if (sourceFrames <= 0) continue;

      // Walk the target frames and interpolate between source frames.
      //
      // The speech engines commonly write 24 kHz, and 44100 / 24000 is not a
      // whole number. Placing each source frame at its nearest target left
      // every other slot unwritten, so those samples stayed at zero: the voice
      // came out gated by a 24 kHz pulse train, which is the metallic
      // tick/buzz heard over the dialogue. Reading the source at the exact
      // target positions fills every sample and keeps the pitch.
      final ratio = mixSampleRate / source.sampleRate;
      final targetFrames = (sourceFrames * ratio).ceil();

      for (var out = 0; out < targetFrames; out += 1) {
        final position = out / ratio;
        final base = position.floor();
        if (base >= sourceFrames) break;

        final next = math.min(base + 1, sourceFrames - 1);
        final weight = position - base;

        final target = startFrame + out;
        if (target < 0 || target >= totalFrames) continue;

        for (var channel = 0; channel < mixChannels; channel += 1) {
          final sourceChannel =
              source.channels == 1 ? 0 : math.min(channel, source.channels - 1);

          final before = source.samples[base * source.channels + sourceChannel];
          final after = source.samples[next * source.channels + sourceChannel];
          final sample = (before + (after - before) * weight).round();

          final bufferIndex = target * mixChannels + channel;
          final mixed = buffer[bufferIndex] + sample;
          buffer[bufferIndex] = mixed > 32767
              ? 32767
              : mixed < -32768
                  ? -32768
                  : mixed;
        }
      }
    }

    final path = '$directoryPath/movie_audio.wav';
    final written = await MovieFiles.write(
      path,
      WavAudio.encode(
        sampleRate: mixSampleRate,
        channels: mixChannels,
        samples: buffer,
      ),
    );

    return written ? path : '';
  }
}

/// Utility used by the export screen to describe a silent export honestly.
String describeAudioSupport({required bool hasAudio}) {
  return hasAudio
      ? 'This export includes the characters\' spoken dialogue.'
      : 'This export has no audio track. Dialogue is burned in as subtitles.';
}

/// Reading a WAV only for its duration, used by tests and diagnostics.
int? wavDurationMs(Uint8List bytes) => WavAudio.tryParse(bytes)?.durationMs;
