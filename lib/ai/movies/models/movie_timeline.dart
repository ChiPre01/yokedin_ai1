import 'package:yoked_in/ai/characters/calls/speech_energy_tracker.dart';
import 'package:yoked_in/ai/movies/models/movie_scene.dart';

/// Where one scene sits on the movie's timeline.
class SceneTiming {
  const SceneTiming({
    required this.scene,
    required this.startMs,
    required this.durationMs,
  });

  final MovieScene scene;
  final int startMs;
  final int durationMs;

  int get endMs => startMs + durationMs;

  /// 0..1 through this scene at [timeMs].
  double progressAt(int timeMs) {
    if (durationMs <= 0) return 0;
    return ((timeMs - startMs) / durationMs).clamp(0.0, 1.0);
  }

  bool contains(int timeMs) => timeMs >= startMs && timeMs < endMs;
}

/// A pre-computed, immutable schedule for one movie.
///
/// Built once per export or preview so the renderer never recalculates audio
/// durations per frame: requesting frame N at 24 fps is a pure lookup.
class MovieTimeline {
  MovieTimeline({
    required this.scenes,
    required this.totalDurationMs,
    required this.hasSpeech,
  });

  final List<SceneTiming> scenes;
  final int totalDurationMs;

  /// True when at least one line has a measured audio file.
  final bool hasSpeech;

  bool get isEmpty => scenes.isEmpty;

  /// Builds the schedule from scenes and, where known, measured line lengths.
  ///
  /// Rules that matter for sync:
  ///  * a line with audio uses its measured duration;
  ///  * a line without audio is estimated from its text, using the same
  ///    estimator the call animator uses for mouth movement;
  ///  * lines are laid end to end with a short breath between them, and a scene
  ///    is never shorter than its dialogue;
  ///  * a scene is never shorter than [MovieScene.minDurationMs].
  factory MovieTimeline.fromScenes(List<MovieScene> source) {
    final ordered = [...source]..sort((a, b) => a.index.compareTo(b.index));

    final timings = <SceneTiming>[];
    var cursor = 0;
    var hasSpeech = false;

    for (final scene in ordered) {
      final planned = scene.resolvedDurationMs;
      final duration = planned < MovieScene.minDurationMs
          ? MovieScene.minDurationMs
          : planned;

      timings.add(
        SceneTiming(scene: scene, startMs: cursor, durationMs: duration),
      );

      if (scene.dialogue.any((line) => line.hasAudio)) hasSpeech = true;
      cursor += duration;
    }

    return MovieTimeline(
      scenes: timings,
      totalDurationMs: cursor,
      hasSpeech: hasSpeech,
    );
  }

  /// Lays dialogue lines out inside a scene.
  ///
  /// Kept separate from [fromScenes] so it can be applied while preparing
  /// audio, before anything is rendered. Returns scenes with `startMs` and
  /// `durationMs` filled in on every line, plus a scene duration that fits.
  static const int lineGapMs = 260;
  static const int sceneLeadInMs = 320;
  static const int sceneTailMs = 480;

  static MovieScene scheduleDialogue(MovieScene scene) {
    if (scene.dialogue.isEmpty) return scene;

    var cursor = sceneLeadInMs;
    final lines = <MovieDialogueLine>[];

    for (final line in scene.dialogue) {
      final measured = line.durationMs > 0
          ? line.durationMs
          : SpeechEnergyTracker.estimateDuration(line.text).inMilliseconds;

      // A very short line still needs a readable beat on screen.
      final duration = measured.clamp(600, 12000).toInt();

      lines.add(line.copyWith(startMs: cursor, durationMs: duration));
      cursor += duration + lineGapMs;
    }

    final wanted = cursor - lineGapMs + sceneTailMs;
    final duration = wanted < scene.durationMs ? scene.durationMs : wanted;

    return scene.copyWith(
      dialogue: lines,
      durationMs: duration.clamp(MovieScene.minDurationMs, 20000).toInt(),
    );
  }

  /// Timeline position of a scene, or null when [timeMs] is past the end.
  SceneTiming? sceneAt(int timeMs) {
    if (scenes.isEmpty) return null;
    for (final timing in scenes) {
      if (timing.contains(timeMs)) return timing;
    }
    return scenes.last;
  }

  int sceneIndexAt(int timeMs) {
    if (scenes.isEmpty) return 0;
    for (var index = 0; index < scenes.length; index += 1) {
      if (scenes[index].contains(timeMs)) return index;
    }
    return scenes.length - 1;
  }

  /// The line being spoken at [timeMs], or null during a pause.
  MovieDialogueLine? lineAt(int timeMs) {
    final timing = sceneAt(timeMs);
    if (timing == null) return null;

    final local = timeMs - timing.startMs;
    for (final line in timing.scene.dialogue) {
      if (local >= line.startMs && local < line.startMs + line.durationMs) {
        return line;
      }
    }
    return null;
  }

  /// The line whose audio starts near [timeMs]; used by the preview player to
  /// keep speech and subtitles on the same clock.
  MovieDialogueLine? nextLineAfter(int timeMs) {
    final timing = sceneAt(timeMs);
    if (timing == null) return null;
    final local = timeMs - timing.startMs;
    for (final line in timing.scene.dialogue) {
      if (line.startMs > local) return line;
    }
    return null;
  }

  int get sceneCount => scenes.length;

  /// Frames at [fps], rounded up so the last partial frame is rendered.
  int frameCount(int fps) {
    if (fps <= 0) return 0;
    return (totalDurationMs * fps / 1000).ceil();
  }

  /// Milliseconds for frame [index] at [fps], clamped to the movie's length.
  int frameTimeMs(int index, int fps) {
    if (fps <= 0) return 0;
    final time = (index * 1000 / fps).round();
    return time.clamp(0, totalDurationMs);
  }
}
