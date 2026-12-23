import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:yoked_in/studio/engine/studio_editing.dart';
import 'package:yoked_in/studio/media/studio_media_cache.dart';
import 'package:yoked_in/studio/model/studio_project.dart';

/// One editing suggestion the assistant can explain and apply.
class StudioSuggestion {
  const StudioSuggestion({
    required this.title,
    required this.detail,
    this.actionLabel = 'Apply',
    this.clipId = '',
    this.action,
  });

  final String title;
  final String detail;
  final String actionLabel;
  final String clipId;

  /// The edit this suggestion performs, or null for advice only.
  final StudioProject Function(StudioProject project)? action;
}

/// On-device analysis used by Studio's AI panel.
///
/// Everything here reads frames and samples the user already has and runs
/// inside the app. There is no inference service, no upload and no per-use
/// cost. Where a result is heuristic (scene cuts, tracking, highlights) the UI
/// says so and the user decides whether to apply it.
class StudioAiTools {
  StudioAiTools({required this.media});

  final StudioMediaCache media;

  // -----------------------------------------------------------------------
  // Scene detection
  // -----------------------------------------------------------------------

  /// Finds likely cuts in a video clip.
  ///
  /// Works on luma histograms sampled across the clip: a large change between
  /// neighbouring samples means the picture changed, which is what a cut is.
  /// This handles hard cuts well and fades poorly, which is stated in the UI.
  Future<List<int>> detectScenes(
    StudioProject project,
    StudioClip clip, {
    int maxSamples = 240,
  }) async {
    final asset = project.assetFor(clip.assetId);
    if (asset == null || clip.kind != StudioClipKind.video) return const [];

    final sampleCount = math.min(maxSamples, math.max(8, clip.durationMs ~/ 500));
    final step = clip.durationMs / sampleCount;
    final times = <int>[];
    List<double>? previous;

    for (var index = 0; index <= sampleCount; index += 1) {
      final local = (index * step).round().clamp(0, clip.durationMs);
      final image = await media.videoFrame(
        asset,
        clip.sourceTimeAt(clip.startMs + local),
        width: 96,
        height: 54,
      );
      if (image == null) continue;

      final histogram = await _lumaHistogram(image);
      image.dispose();
      if (histogram == null) continue;

      if (previous != null) {
        var difference = 0.0;
        for (var bin = 0; bin < histogram.length; bin += 1) {
          difference += (histogram[bin] - previous[bin]).abs();
        }
        // Histograms are normalised, so the maximum possible difference is 2.
        final score = difference / 2;
        if (score > 0.34 && local > 400 && local < clip.durationMs - 200) {
          if (times.isEmpty || local - times.last > 500) {
            times.add(clip.startMs + local);
          }
        }
      }
      previous = histogram;
    }

    return times;
  }

  Future<List<double>?> _lumaHistogram(ui.Image image) async {
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (data == null) return null;

    final bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    final histogram = List<double>.filled(16, 0);
    final pixels = image.width * image.height;
    if (pixels == 0) return null;

    for (var index = 0; index < bytes.length; index += 4) {
      final luma =
          0.2126 * bytes[index] + 0.7152 * bytes[index + 1] + 0.0722 * bytes[index + 2];
      final bin = (luma / 16).floor().clamp(0, 15);
      histogram[bin] += 1;
    }
    for (var bin = 0; bin < histogram.length; bin += 1) {
      histogram[bin] /= pixels;
    }
    return histogram;
  }

  /// Splits a clip at every detected cut, leaving each shot editable.
  StudioProject applySceneCuts(
    StudioProject project,
    String clipId,
    List<int> cutTimes,
  ) {
    var next = project;
    final ordered = [...cutTimes]..sort((a, b) => b.compareTo(a));
    for (final time in ordered) {
      next = StudioEditing.splitClip(next, clipId, time);
      // The original id now belongs to the first piece; later cuts are earlier
      // in time, so they still target the same piece.
    }
    return next;
  }

  // -----------------------------------------------------------------------
  // Motion tracking
  // -----------------------------------------------------------------------

  /// Tracks a small region through a clip and returns the clip with position
  /// keyframes so the subject stays where the user put it.
  ///
  /// This is a bounded template search at preview resolution: it follows a
  /// visible object, not faces or body joints, and it stops giving useful
  /// results when the object leaves the frame.
  Future<StudioClip?> trackMotion(
    StudioProject project,
    StudioClip clip, {
    double objectX = 0.5,
    double objectY = 0.5,
    double objectSize = 0.26,
    int maxSamples = 220,
  }) async {
    final asset = project.assetFor(clip.assetId);
    if (asset == null || clip.kind != StudioClipKind.video) return null;

    const analysisWidth = 160;
    const analysisHeight = 90;
    final sampleCount =
        math.min(maxSamples, math.max(6, clip.durationMs ~/ 250));
    final step = clip.durationMs / sampleCount;

    Float32List? reference;
    var refWidth = 0;
    var refHeight = 0;
    var centerX = objectX;
    var centerY = objectY;
    var keyframes = clip.keyframes;

    for (var index = 0; index <= sampleCount; index += 1) {
      final local = (index * step).round();
      final image = await media.videoFrame(
        asset,
        clip.sourceTimeAt(clip.startMs + local),
        width: analysisWidth,
        height: analysisHeight,
      );
      if (image == null) continue;

      final gray = await _gray(image, analysisWidth, analysisHeight);
      final width = image.width;
      final height = image.height;
      image.dispose();
      if (gray == null) continue;

      if (reference == null) {
        reference = gray;
        refWidth = width;
        refHeight = height;
        continue;
      }

      final patch = (objectSize * math.min(refWidth, refHeight)).round().clamp(8, 60);
      final startX = (centerX * refWidth - patch / 2).round();
      final startY = (centerY * refHeight - patch / 2).round();

      var bestDx = 0;
      var bestDy = 0;
      var bestScore = double.infinity;
      final range = (refWidth * 0.16).round().clamp(4, 24);

      for (var dy = -range; dy <= range; dy += 2) {
        for (var dx = -range; dx <= range; dx += 2) {
          var score = 0.0;
          var samples = 0;
          for (var y = 0; y < patch; y += 3) {
            for (var x = 0; x < patch; x += 3) {
              final ax = startX + x;
              final ay = startY + y;
              final bx = ax + dx;
              final by = ay + dy;
              if (ax < 0 || ay < 0 || ax >= refWidth || ay >= refHeight) continue;
              if (bx < 0 || by < 0 || bx >= width || by >= height) continue;
              final difference =
                  (reference[ay * refWidth + ax] - gray[by * width + bx]).abs();
              score += difference;
              samples += 1;
            }
          }
          if (samples < 8) continue;
          final normalised = score / samples;
          if (normalised < bestScore) {
            bestScore = normalised;
            bestDx = dx;
            bestDy = dy;
          }
        }
      }

      if (bestScore < 0.35) {
        centerX = (centerX + bestDx / refWidth).clamp(0.05, 0.95);
        centerY = (centerY + bestDy / refHeight).clamp(0.05, 0.95);
      }

      reference = gray;
      refWidth = width;
      refHeight = height;

      // Move the picture the opposite way so the tracked point stays centred.
      keyframes = keyframes
          .withKeyframe(
            StudioKeyframes.x,
            local,
            (0.5 - (centerX - objectX) * 0.9).clamp(0.0, 1.0),
            easing: StudioEasing.easeInOut,
          )
          .withKeyframe(
            StudioKeyframes.y,
            local,
            (0.5 - (centerY - objectY) * 0.9).clamp(0.0, 1.0),
            easing: StudioEasing.easeInOut,
          );
    }

    if (keyframes == clip.keyframes) return null;
    return clip.copyWith(keyframes: keyframes);
  }

  /// A smoothed, counter-moved version of the clip's motion, used by the
  /// stabiliser. It reduces shake without attempting a full rolling-shutter
  /// correction.
  Future<StudioClip?> stabilise(StudioProject project, StudioClip clip) async {
    final tracked = await trackMotion(project, clip, objectSize: 0.4);
    if (tracked == null) return null;

    final frames = tracked.keyframes.framesFor(StudioKeyframes.x);
    if (frames.length < 3) return null;

    var keyframes = clip.keyframes;
    for (var index = 0; index < frames.length; index += 1) {
      final start = math.max(0, index - 2);
      final end = math.min(frames.length - 1, index + 2);
      var average = 0.0;
      for (var window = start; window <= end; window += 1) {
        average += frames[window].value;
      }
      average /= (end - start + 1);
      keyframes = keyframes.withKeyframe(
        StudioKeyframes.x,
        frames[index].timeMs,
        (frames[index].value * 0.35 + average * 0.65).clamp(0.0, 1.0),
      );
    }

    final vertical = tracked.keyframes.framesFor(StudioKeyframes.y);
    for (final frame in vertical) {
      keyframes = keyframes.withKeyframe(
        StudioKeyframes.y,
        frame.timeMs,
        frame.value,
      );
    }
    return clip.copyWith(keyframes: keyframes);
  }

  Future<Float32List?> _gray(ui.Image image, int width, int height) async {
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (data == null) return null;
    final bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    final gray = Float32List(width * height);
    final actualWidth = image.width;
    final actualHeight = image.height;
    if (actualWidth == 0 || actualHeight == 0) return null;

    for (var y = 0; y < height; y += 1) {
      final sourceY = (y * actualHeight / height).floor().clamp(0, actualHeight - 1);
      for (var x = 0; x < width; x += 1) {
        final sourceX = (x * actualWidth / width).floor().clamp(0, actualWidth - 1);
        final index = (sourceY * actualWidth + sourceX) * 4;
        gray[y * width + x] =
            (0.2126 * bytes[index] +
                    0.7152 * bytes[index + 1] +
                    0.0722 * bytes[index + 2]) /
                255;
      }
    }
    return gray;
  }

  // -----------------------------------------------------------------------
  // Highlights
  // -----------------------------------------------------------------------

  /// Scores windows of a clip by how much the picture changes and returns the
  /// busiest, non-overlapping windows.
  Future<List<(int, int)>> findHighlights(
    StudioProject project,
    StudioClip clip, {
    int count = 3,
    int windowMs = 3000,
  }) async {
    final asset = project.assetFor(clip.assetId);
    if (asset == null || clip.kind != StudioClipKind.video) return const [];

    final sampleStep = 700;
    final samples = <(int, double)>[];
    Float32List? previous;

    for (var local = 0; local < clip.durationMs; local += sampleStep) {
      final image = await media.videoFrame(
        asset,
        clip.sourceTimeAt(clip.startMs + local),
        width: 96,
        height: 54,
      );
      if (image == null) continue;
      final gray = await _gray(image, 96, 54);
      image.dispose();
      if (gray == null) continue;

      if (previous != null) {
        var difference = 0.0;
        for (var index = 0; index < gray.length; index += 1) {
          difference += (gray[index] - previous[index]).abs();
        }
        samples.add((clip.startMs + local, difference / gray.length));
      }
      previous = gray;
    }

    if (samples.isEmpty) return const [];

    final windowSamples = math.max(1, windowMs ~/ sampleStep);
    final candidates = <(int, int, double)>[];
    for (var index = 0; index + windowSamples <= samples.length; index += windowSamples) {
      var score = 0.0;
      for (var offset = 0; offset < windowSamples; offset += 1) {
        score += samples[index + offset].$2;
      }
      candidates.add((
        samples[index].$1,
        samples[index + windowSamples - 1].$1,
        score,
      ));
    }

    candidates.sort((a, b) => b.$3.compareTo(a.$3));
    final chosen = candidates.take(count).toList()
      ..sort((a, b) => a.$1.compareTo(b.$1));
    return [for (final item in chosen) (item.$1, item.$2)];
  }

  /// Keeps only the highlight windows of a clip, as separate editable clips.
  StudioProject applyHighlights(
    StudioProject project,
    StudioClip clip,
    List<(int, int)> windows,
  ) {
    if (windows.isEmpty) return project;

    var next = project;
    final track = project.trackOfClip(clip.id);
    if (track == null) return project;

    final pieces = <StudioClip>[];
    for (final window in windows) {
      final start = window.$1;
      final end = window.$2;
      if (end - start < 300) continue;
      pieces.add(
        clip.copyWith(
          id: StudioEditing.newId('clip'),
          startMs: 0,
          durationMs: end - start,
          trimStartMs:
              clip.trimStartMs + ((start - clip.startMs) * clip.speed).round(),
          keyframes: StudioEditing.sliceKeyframes(
            clip.keyframes,
            start - clip.startMs,
            end - clip.startMs,
          ),
          transitionIn: const StudioTransition(),
        ),
      );
    }
    if (pieces.isEmpty) return project;

    var cursor = 0;
    final arranged = <StudioClip>[];
    for (final piece in pieces) {
      arranged.add(piece.copyWith(startMs: cursor));
      cursor += piece.durationMs;
    }

    final others = track.clips.where((item) => item.id != clip.id).toList();
    next = project.withTrack(track.copyWith(clips: [...others, ...arranged]));
    return StudioEditing.closeGapsOnAllTracks(
      next.copyWith(version: project.version + 1),
    );
  }

  // -----------------------------------------------------------------------
  // Silence removal, captions, beat sync
  // -----------------------------------------------------------------------

  /// Removes silent stretches from an audio or video clip.
  ///
  /// Uses short-window RMS on the decoded PCM. It is a level gate, not speech
  /// recognition: music beds and noise floors can keep a pause alive, which the
  /// UI states before applying.
  Future<StudioProject> removeSilence(
    StudioProject project,
    StudioClip clip, {
    double thresholdDb = -42,
    int minSilenceMs = 700,
  }) async {
    final asset = project.assetFor(clip.assetId);
    final track = project.trackOfClip(clip.id);
    if (asset == null || track == null) return project;

    final wav = await media.pcm(asset);
    if (wav == null || wav.samples.isEmpty) return project;

    final channels = wav.channels.clamp(1, 2);
    final threshold = math.pow(10, thresholdDb / 20).toDouble();
    const windowMs = 60;
    final windowFrames = (wav.sampleRate * windowMs / 1000).round();
    final ranges = <(int, int)>[];

    var silentStart = -1;
    for (var frame = 0; frame + windowFrames <= wav.frameCount; frame += windowFrames) {
      var peak = 0.0;
      for (var index = 0; index < windowFrames; index += 2) {
        final sample = (wav.samples[(frame + index) * channels] / 32768.0).abs();
        if (sample > peak) peak = sample;
      }
      final timeMs = (frame * 1000 / wav.sampleRate).round();
      if (peak < threshold) {
        if (silentStart < 0) silentStart = timeMs;
      } else if (silentStart >= 0) {
        if (timeMs - silentStart >= minSilenceMs) {
          ranges.add((silentStart, timeMs));
        }
        silentStart = -1;
      }
    }
    if (silentStart >= 0) {
      final endMs = (wav.frameCount * 1000 / wav.sampleRate).round();
      if (endMs - silentStart >= minSilenceMs) ranges.add((silentStart, endMs));
    }
    if (ranges.isEmpty) return project;

    // Build the kept pieces as separate clips and lay them end to end.
    final sourceStart = clip.trimStartMs;
    final sourceEnd = clip.trimStartMs + (clip.durationMs * clip.speed).round();
    final kept = <(int, int)>[];
    var cursor = sourceStart;
    for (final range in ranges) {
      final gapStart = range.$1;
      final gapEnd = range.$2;
      if (gapStart > cursor) kept.add((cursor, math.min(gapStart, sourceEnd)));
      cursor = math.max(cursor, gapEnd);
      if (cursor >= sourceEnd) break;
    }
    if (cursor < sourceEnd) kept.add((cursor, sourceEnd));
    if (kept.isEmpty) return project;

    var timelineCursor = clip.startMs;
    final pieces = <StudioClip>[];
    for (final piece in kept) {
      final duration = ((piece.$2 - piece.$1) / clip.speed).round();
      if (duration < 120) continue;
      pieces.add(
        clip.copyWith(
          id: StudioEditing.newId('clip'),
          startMs: timelineCursor,
          durationMs: duration,
          trimStartMs: piece.$1,
          keyframes: const StudioKeyframes(),
          transitionIn: const StudioTransition(),
        ),
      );
      timelineCursor += duration;
    }
    if (pieces.isEmpty) return project;

    final others = track.clips.where((item) => item.id != clip.id).toList();
    return project
        .withTrack(track.copyWith(clips: [...others, ...pieces]))
        .copyWith(version: project.version + 1);
  }

  /// Turns a script into timed subtitle clips.
  ///
  /// Lines are spread across the project, or across the detected beats when the
  /// user asked for beat sync. No speech recognition is involved, so the timing
  /// follows the words the user supplied rather than guessing at audio.
  StudioProject captionsFromScript(
    StudioProject project,
    String script, {
    List<int> beats = const [],
    int maxLines = 60,
  }) {
    final lines = script
        .split(RegExp(r'[\n\.!?]+'))
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .take(maxLines)
        .toList();
    if (lines.isEmpty) return project;

    final track = project.tracks.firstWhere(
      (item) => item.kind == StudioTrackKind.subtitle,
      orElse: () => StudioEditing.addTrack(
        project,
        StudioTrackKind.subtitle,
        name: 'Subtitles',
      ).tracks.last,
    );
    final withTrack = project.trackById(track.id) == null
        ? project.addTrack(track)
        : project;

    final duration = project.durationMs <= 0 ? 5000 : project.durationMs;
    final starts = <int>[];
    if (beats.length >= 2) {
      for (var index = 0; index < beats.length && starts.length < lines.length; index += 1) {
        starts.add(beats[index]);
      }
    }
    final gap = duration ~/ lines.length;

    var next = withTrack;
    for (var index = 0; index < lines.length; index += 1) {
      final start = index < starts.length ? starts[index] : index * gap;
      final end = index + 1 < starts.length ? starts[index + 1] : start + gap;
      final length = math.max(500, math.min(6000, end - start - 80));
      next = StudioEditing.addClip(
        next,
        track.id,
        StudioClip(
          id: StudioEditing.newId('clip'),
          kind: StudioClipKind.text,
          name: lines[index],
          startMs: start,
          durationMs: length,
          transform: const StudioTransform(x: 0.5, y: 0.86),
          text: StudioTextSpec(
            text: lines[index],
            fontSize: 30,
            bold: true,
            background: 0xC9000000,
            animation: StudioTextAnimation.fadeIn,
          ),
        ),
      );
    }
    return next;
  }

  /// Keeps clips and markers on the beat.
  StudioProject syncToBeats(StudioProject project, List<int> beats) {
    if (beats.isEmpty) return project;
    var next = project;
    for (final beat in beats.take(40)) {
      next = StudioEditing.addMarker(next, beat, label: 'Beat');
    }

    for (final track in project.tracks) {
      if (track.isAudio) continue;
      for (final clip in track.clips) {
        var nearest = clip.startMs;
        var distance = 999999;
        for (final beat in beats) {
          final candidate = (beat - clip.startMs).abs();
          if (candidate < distance) {
            distance = candidate;
            nearest = beat;
          }
        }
        if (distance <= 220) {
          next = next.withClip(clip.copyWith(startMs: nearest));
        }
      }
    }
    return next;
  }

  // -----------------------------------------------------------------------
  // Assistive suggestions
  // -----------------------------------------------------------------------

  List<StudioSuggestion> suggestions(StudioProject project) {
    final list = <StudioSuggestion>[];
    if (project.isEmpty) return list;

    final duration = project.durationMs;
    if (duration < 1500) {
      list.add(
        const StudioSuggestion(
          title: 'This is very short',
          detail: 'Under 1.5 seconds, the export reads as a flash rather than '
              'a clip. Add another clip or lengthen this one.',
        ),
      );
    }

    final first = project.tracks
        .expand((track) => track.clips)
        .where((clip) => !clip.isAudio)
        .toList()
      ..sort((a, b) => a.startMs.compareTo(b.startMs));

    if (first.isNotEmpty && first.first.startMs > 300) {
      list.add(
        StudioSuggestion(
          title: 'The video does not start at zero',
          detail: 'The first clip starts ${first.first.startMs}ms in, which '
              'exports as black at the beginning.',
          actionLabel: 'Close the gap',
          action: (value) => StudioEditing.closeGapsOnAllTracks(value),
        ),
      );
    }

    final clipsWithoutTransition = project.tracks
        .where((track) => !track.isAudio)
        .expand((track) => track.ordered)
        .where((clip) => clip.transitionIn.type.isCut)
        .length;
    if (project.clipCount > 2 && clipsWithoutTransition >= 2) {
      list.add(
        StudioSuggestion(
          title: 'Add a transition',
          detail: '$clipsWithoutTransition clips are joined by hard cuts. A '
              '400ms dissolve at the first join softens the change.',
          actionLabel: 'Add dissolves',
          action: (value) {
            var next = value;
            for (final clip in value.allClips) {
              if (next.clipById(clip.id) == null) continue;
              if (clip.transitionIn.type.isCut &&
                  clip.kind != StudioClipKind.audio) {
                next = next.withClip(
                  clip.copyWith(
                    transitionIn: const StudioTransition(
                      type: StudioTransitionType.dissolve,
                      durationMs: 420,
                    ),
                  ),
                );
              }
            }
            return next;
          },
        ),
      );
    }

    final hasText = project.tracks
        .where((track) =>
            track.kind == StudioTrackKind.text ||
            track.kind == StudioTrackKind.subtitle)
        .any((track) => track.clips.isNotEmpty);
    if (!hasText && duration > 4000) {
      list.add(
        StudioSuggestion(
          title: 'No text or captions',
          detail: 'Add a title or subtitles from the Text panel so the video '
              'works with the sound off.',
        ),
      );
    }

    final audioClips = project.tracks
        .where((track) => track.isAudio)
        .expand((track) => track.clips)
        .length;
    if (audioClips == 0) {
      list.add(
        const StudioSuggestion(
          title: 'No audio yet',
          detail: 'Add music or a voiceover from the Audio panel. The library '
              'is generated on this device, so it is free to use.',
        ),
      );
    }

    final mutedTracks =
        project.tracks.where((track) => track.muted || !track.visible).length;
    if (mutedTracks > 0) {
      list.add(
        StudioSuggestion(
          title: '$mutedTracks track${mutedTracks == 1 ? ' is' : 's are'} off',
          detail: 'Hidden or muted tracks are left out of both the preview and '
              'the export.',
        ),
      );
    }

    if (list.isEmpty) {
      list.add(
        const StudioSuggestion(
          title: 'Everything checks out',
          detail: 'Clips start at zero, transitions are set, and there is text '
              'and audio. You can export whenever you are ready.',
        ),
      );
    }
    return list;
  }
}
