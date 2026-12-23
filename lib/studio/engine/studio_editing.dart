import 'dart:math' as math;

import 'package:uuid/uuid.dart';
import 'package:yoked_in/studio/model/studio_asset.dart';
import 'package:yoked_in/studio/model/studio_project.dart';

/// Structural edits on a [StudioProject].
///
/// Every operation returns a new project and never mutates the one it was given,
/// which is what makes undo, autosave and preview caches safe: the editor holds
/// one immutable snapshot at a time.
class StudioEditing {
  const StudioEditing._();

  static const Uuid _uuid = Uuid();

  static String newId(String prefix) => '$prefix-${_uuid.v4()}';

  // -----------------------------------------------------------------------
  // Projects and tracks
  // -----------------------------------------------------------------------

  static StudioProject newProject({
    required String name,
    int width = 1920,
    int height = 1080,
    int fps = 30,
    String sourceMovieId = '',
  }) {
    final now = DateTime.now();
    return StudioProject(
      id: newId('project'),
      name: name.trim().isEmpty ? 'Untitled project' : name.trim(),
      width: width,
      height: height,
      fps: fps,
      sourceMovieId: sourceMovieId,
      createdAt: now,
      updatedAt: now,
      exportSettings: defaultExportSettings(width, height, fps),
      tracks: [
        StudioTrack(
          id: newId('track'),
          kind: StudioTrackKind.video,
          name: 'Video 1',
        ),
        StudioTrack(
          id: newId('track'),
          kind: StudioTrackKind.overlay,
          name: 'Overlay',
        ),
        StudioTrack(
          id: newId('track'),
          kind: StudioTrackKind.text,
          name: 'Text',
        ),
        StudioTrack(
          id: newId('track'),
          kind: StudioTrackKind.audio,
          name: 'Audio 1',
        ),
      ],
    );
  }

  static StudioExportSettings defaultExportSettings(
    int width,
    int height,
    int fps,
  ) {
    final preset = width >= 3840
        ? '4K'
        : width >= 2560
            ? '2K'
            : width >= 1920
                ? '1080p'
                : width >= 1280
                    ? '720p'
                    : '${height}p';
    final bitrate = switch (width) {
      >= 3840 => 40000,
      >= 2560 => 20000,
      >= 1920 => 10000,
      >= 1280 => 5500,
      _ => 2600,
    };
    return StudioExportSettings(
      width: width,
      height: height,
      fps: fps,
      videoKbps: bitrate,
      qualityLabel: preset,
    );
  }

  static StudioProject rename(StudioProject project, String name) {
    return project.copyWith(
      name: name.trim().isEmpty ? project.name : name.trim(),
      updatedAt: DateTime.now(),
      version: project.version + 1,
    );
  }

  static StudioProject addTrack(
    StudioProject project,
    StudioTrackKind kind, {
    String? name,
  }) {
    final count = project.tracks.where((track) => track.kind == kind).length;
    final track = StudioTrack(
      id: newId('track'),
      kind: kind,
      name: name?.trim().isNotEmpty == true
          ? name!.trim()
          : '${kind.label} ${count + 1}',
      height: kind.isAudio ? 50 : 58,
    );
    return project.addTrack(track);
  }

  static StudioProject removeTrack(StudioProject project, String trackId) {
    return project.copyWith(
      tracks: project.tracks.where((track) => track.id != trackId).toList(),
    );
  }

  static StudioProject moveTrack(
    StudioProject project,
    String trackId,
    int delta,
  ) {
    final index = project.tracks.indexWhere((track) => track.id == trackId);
    if (index < 0) return project;
    final target = (index + delta).clamp(0, project.tracks.length - 1);
    if (target == index) return project;
    final tracks = [...project.tracks];
    final track = tracks.removeAt(index);
    tracks.insert(target, track);
    return project.copyWith(tracks: tracks);
  }

  static StudioProject updateTrack(
    StudioProject project,
    StudioTrack track,
  ) {
    return project.withTrack(track);
  }

  // -----------------------------------------------------------------------
  // Clips
  // -----------------------------------------------------------------------

  /// Adds [asset] to [trackId] at [startMs], or to the first track that fits
  /// its kind when the requested track is unsuitable.
  static StudioProject addAsset(
    StudioProject project,
    StudioAsset asset, {
    String? trackId,
    int? startMs,
    int durationMs = 0,
  }) {
    final track = _trackForAsset(project, asset, trackId);
    if (track == null) return project;

    final start = startMs ?? _nextStart(track);
    final length = durationMs > 0 ? durationMs : asset.defaultClipDurationMs;

    final clip = StudioClip(
      id: newId('clip'),
      kind: switch (asset.kind) {
        StudioAssetKind.video => StudioClipKind.video,
        StudioAssetKind.image => StudioClipKind.image,
        StudioAssetKind.audio => StudioClipKind.audio,
      },
      name: asset.name,
      assetId: asset.id,
      startMs: start,
      durationMs: length,
      transitionIn: const StudioTransition(),
    );

    return project.withTrack(
      track.copyWith(clips: [...track.clips, clip]),
    ).copyWith(
      assets: _withAsset(project, asset),
      version: project.version + 1,
      updatedAt: DateTime.now(),
    );
  }

  static StudioProject addClip(StudioProject project, String trackId, StudioClip clip) {
    final track = project.trackById(trackId);
    if (track == null) return project;
    return project.withTrack(
      track.copyWith(clips: [...track.clips, clip]),
    ).copyWith(version: project.version + 1, updatedAt: DateTime.now());
  }

  static StudioProject addTextClip(
    StudioProject project, {
    String text = 'Your text',
    int? startMs,
    int durationMs = 3500,
    String? trackId,
  }) {
    final track = project.trackById(trackId ?? '') ??
        project.tracks.firstWhere(
          (item) => item.kind == StudioTrackKind.text,
          orElse: () => project.tracks.firstWhere(
            (item) => !item.isAudio,
            orElse: () => project.tracks.first,
          ),
        );
    final start = startMs ?? _nextStart(track) + 0;
    final clip = StudioClip(
      id: newId('clip'),
      kind: StudioClipKind.text,
      name: text,
      startMs: start,
      durationMs: durationMs,
      transform: const StudioTransform(x: 0.5, y: 0.82),
      text: StudioTextSpec(text: text),
      transitionIn: const StudioTransition(type: StudioTransitionType.fade, durationMs: 300),
    );
    return addClip(project, track.id, clip);
  }

  static StudioProject addShapeClip(
    StudioProject project, {
    StudioShapeType type = StudioShapeType.rectangle,
    int? startMs,
    int durationMs = 3000,
    String? trackId,
    int color = 0xFFFFFFFF,
    String emoji = '⭐',
  }) {
    final track = project.trackById(trackId ?? '') ??
        project.tracks.firstWhere(
          (item) => item.kind == StudioTrackKind.overlay,
          orElse: () => project.tracks.firstWhere((item) => !item.isAudio),
        );
    final start = startMs ?? _nextStart(track);
    final clip = StudioClip(
      id: newId('clip'),
      kind: StudioClipKind.shape,
      name: type.label,
      startMs: start,
      durationMs: durationMs,
      transform: const StudioTransform(x: 0.5, y: 0.5, scale: 0.6),
      shape: StudioShapeSpec(type: type, color: color, emoji: emoji),
      transitionIn: const StudioTransition(),
    );
    return addClip(project, track.id, clip);
  }

  static StudioProject addGeneratedClip(
    StudioProject project,
    StudioAsset asset,
    StudioClipKind kind, {
    String? trackId,
    int? startMs,
    int durationMs = 4000,
  }) {
    final track = project.trackById(trackId ?? '') ??
        project.tracks.firstWhere(
          (item) => item.kind == StudioTrackKind.audio
              ? kind == StudioClipKind.audio
              : kind != StudioClipKind.audio,
          orElse: () => project.tracks.first,
        );
    final start = startMs ?? _nextStart(track);
    final clip = StudioClip(
      id: newId('clip'),
      kind: kind,
      name: asset.name,
      assetId: asset.id,
      startMs: start,
      durationMs: durationMs,
      transitionIn: const StudioTransition(),
    );
    return project
        .withTrack(track.copyWith(clips: [...track.clips, clip]))
        .copyWith(
          assets: _withAsset(project, asset),
          version: project.version + 1,
          updatedAt: DateTime.now(),
        );
  }

  static StudioProject replaceClip(StudioProject project, StudioClip clip) {
    return project.withClip(clip).copyWith(
          version: project.version + 1,
          updatedAt: DateTime.now(),
        );
  }

  static StudioProject updateClips(
    StudioProject project,
    Iterable<StudioClip> clips,
  ) {
    var next = project;
    for (final clip in clips) {
      next = next.withClip(clip);
    }
    return next.copyWith(version: project.version + 1, updatedAt: DateTime.now());
  }

  static StudioProject deleteClips(
    StudioProject project,
    Set<String> ids, {
    bool closeGaps = false,
  }) {
    var next = project.removeClips(ids);
    if (closeGaps) {
      next = closeGapsOnAllTracks(next);
    }
    return next.copyWith(
      version: project.version + 1,
      updatedAt: DateTime.now(),
    );
  }

  static StudioProject duplicateClips(
    StudioProject project,
    Set<String> ids, {
    int offsetMs = 0,
  }) {
    var next = project;
    for (final id in ids) {
      final track = project.trackOfClip(id);
      final clip = project.clipById(id);
      if (track == null || clip == null) continue;

      final groupId = clip.groupId.isEmpty
          ? ''
          : newId('group');

      final copy = clip.copyWith(
        id: newId('clip'),
        startMs: clip.startMs + (offsetMs > 0 ? offsetMs : clip.durationMs),
        groupId: groupId,
      );
      next = next.withTrack(
        next.trackById(track.id)?.copyWith(
              clips: [
                ...(next.trackById(track.id)?.clips ?? const <StudioClip>[]),
                copy,
              ],
            ) ??
            track,
      );
    }
    return next.copyWith(
      version: project.version + 1,
      updatedAt: DateTime.now(),
    );
  }

  /// Moves clips by a timeline delta, optionally to another track.
  static StudioProject moveClips(
    StudioProject project,
    Set<String> ids,
    int deltaMs, {
    String? targetTrackId,
  }) {
    if (ids.isEmpty) return project;

    final moving = <StudioClip>[];
    for (final id in ids) {
      final clip = project.clipById(id);
      if (clip != null && !clip.locked) moving.add(clip);
    }
    if (moving.isEmpty) return project;

    final minimum = moving.map((clip) => clip.startMs).reduce(math.min);
    final clampedDelta = math.max(deltaMs, -minimum);

    var next = project.removeClips(ids);

    for (final clip in moving) {
      final originalTrackId = project.trackOfClip(clip.id)?.id ?? '';
      var destination = targetTrackId == null
          ? null
          : next.trackById(targetTrackId);

      // Audio and picture never share a track: a drop onto an incompatible
      // track keeps the clip on its own instead of failing silently.
      if (destination == null || destination.isAudio != clip.isAudio) {
        destination = next.trackById(originalTrackId);
      }
      if (destination == null) continue;

      final updated = clip.copyWith(startMs: clip.startMs + clampedDelta);
      next = next.withTrack(
        destination.copyWith(clips: [...destination.clips, updated]),
      );
    }

    return next.copyWith(version: project.version + 1, updatedAt: DateTime.now());
  }

  /// Splits a clip at [timeMs] into two editable pieces.
  static StudioProject splitClip(
    StudioProject project,
    String clipId,
    int timeMs,
  ) {
    final clip = project.clipById(clipId);
    final track = project.trackOfClip(clipId);
    if (clip == null || track == null) return project;

    final localSplit = timeMs - clip.startMs;
    if (localSplit < StudioClipLimits.minDurationMs ||
        clip.durationMs - localSplit < StudioClipLimits.minDurationMs) {
      return project;
    }

    final left = clip.copyWith(
      durationMs: localSplit,
      keyframes: sliceKeyframes(clip.keyframes, 0, localSplit),
    );

    final right = clip.copyWith(
      id: newId('clip'),
      startMs: clip.startMs + localSplit,
      durationMs: clip.durationMs - localSplit,
      trimStartMs: clip.trimStartMs + (localSplit * clip.speed).round(),
      keyframes: sliceKeyframes(clip.keyframes, localSplit, clip.durationMs),
      transitionIn: const StudioTransition(),
    );

    final clips = <StudioClip>[];
    for (final existing in track.clips) {
      if (existing.id == clipId) {
        clips.add(left);
        clips.add(right);
      } else {
        clips.add(existing);
      }
    }

    return project
        .withTrack(track.copyWith(clips: clips))
        .copyWith(version: project.version + 1, updatedAt: DateTime.now());
  }

  /// Trims the left edge by [deltaMs] (positive trims inward).
  static StudioProject trimStart(
    StudioProject project,
    String clipId,
    int deltaMs,
  ) {
    final clip = project.clipById(clipId);
    if (clip == null) return project;

    final maxIn = clip.durationMs - StudioClipLimits.minDurationMs;
    final applied = deltaMs.clamp(-clip.trimStartMs ~/ math.max(clip.speed, 0.01), maxIn);
    if (applied == 0) return project;

    final updated = clip.copyWith(
      startMs: clip.startMs + applied,
      durationMs: clip.durationMs - applied,
      trimStartMs: clip.trimStartMs + (applied * clip.speed).round(),
      keyframes: sliceKeyframes(
        clip.keyframes,
        math.max(0, applied),
        math.max(0, applied) + clip.durationMs - applied,
      ),
    );
    return replaceClip(project, updated);
  }

  /// Trims the right edge by [deltaMs].
  static StudioProject trimEnd(
    StudioProject project,
    String clipId,
    int deltaMs,
    {int sourceDurationMs = 0}
  ) {
    final clip = project.clipById(clipId);
    if (clip == null) return project;

    var delta = deltaMs;
    if (sourceDurationMs > 0) {
      final available = ((sourceDurationMs - clip.trimStartMs) / clip.speed)
          .floor();
      final maxDuration = math.min(available, StudioClipLimits.maxDurationMs);
      final wanted = clip.durationMs + delta;
      delta = wanted.clamp(StudioClipLimits.minDurationMs, maxDuration) -
          clip.durationMs;
    }

    final nextDuration = (clip.durationMs + delta).clamp(
      StudioClipLimits.minDurationMs,
      StudioClipLimits.maxDurationMs,
    );
    if (nextDuration == clip.durationMs) return project;

    return replaceClip(
      project,
      clip.copyWith(
        durationMs: nextDuration,
        keyframes: sliceKeyframes(clip.keyframes, 0, nextDuration),
      ),
    );
  }

  static StudioProject setClipSpeed(
    StudioProject project,
    String clipId,
    double speed, {
    int sourceDurationMs = 0,
  }) {
    final clip = project.clipById(clipId);
    if (clip == null) return project;

    final clamped = speed.clamp(0.1, 8.0);
    var duration = (clip.durationMs * clip.speed / clamped).round();
    if (sourceDurationMs > 0) {
      final available = ((sourceDurationMs - clip.trimStartMs) / clamped).floor();
      if (available > 0) duration = math.min(duration, available);
    }
    duration = duration.clamp(
      StudioClipLimits.minDurationMs,
      StudioClipLimits.maxDurationMs,
    );

    return replaceClip(
      project,
      clip.copyWith(
        speed: clamped,
        durationMs: duration,
        keyframes: sliceKeyframes(clip.keyframes, 0, duration),
      ),
    );
  }

  /// Freeze frame: converts a video clip into a still of its current frame.
  static StudioProject freezeFrame(
    StudioProject project,
    String clipId,
    int atTimeMs,
    {int durationMs = 2000}
  ) {
    final clip = project.clipById(clipId);
    final track = project.trackOfClip(clipId);
    if (clip == null || track == null || clip.kind != StudioClipKind.video) {
      return project;
    }

    final frozen = clip.copyWith(
      id: newId('clip'),
      kind: StudioClipKind.image,
      name: '${clip.name} · freeze',
      startMs: atTimeMs,
      durationMs: durationMs,
      trimStartMs: clip.sourceTimeAt(atTimeMs),
      speed: 1,
      reversed: false,
      transitionIn: const StudioTransition(),
      keyframes: const StudioKeyframes(),
    );

    final clips = <StudioClip>[];
    for (final existing in track.clips) {
      clips.add(existing);
      if (existing.id == clipId) clips.add(frozen);
    }
    return project
        .withTrack(track.copyWith(clips: clips))
        .copyWith(version: project.version + 1, updatedAt: DateTime.now());
  }

  static StudioProject reverseClip(StudioProject project, String clipId) {
    final clip = project.clipById(clipId);
    if (clip == null) return project;
    return replaceClip(project, clip.copyWith(reversed: !clip.reversed));
  }

  static StudioProject setGroup(
    StudioProject project,
    Set<String> ids,
    {bool group = true}
  ) {
    final groupId = group ? newId('group') : '';
    var next = project;
    for (final id in ids) {
      final clip = next.clipById(id);
      if (clip == null) continue;
      next = next.withClip(clip.copyWith(groupId: groupId));
    }
    return next.copyWith(version: project.version + 1, updatedAt: DateTime.now());
  }

  static Set<String> expandGroups(StudioProject project, Set<String> ids) {
    final groups = <String>{
      for (final id in ids)
        if (project.clipById(id)?.groupId.trim().isNotEmpty == true)
          project.clipById(id)!.groupId,
    };
    if (groups.isEmpty) return ids;

    return {
      ...ids,
      for (final clip in project.allClips)
        if (groups.contains(clip.groupId)) clip.id,
    };
  }

  /// Closes gaps on every track from time zero.
  static StudioProject closeGapsOnAllTracks(StudioProject project) {
    return project.copyWith(
      tracks: [
        for (final track in project.tracks)
          if (track.isAudio)
            track
          else
            _closeGaps(track),
      ],
    );
  }

  static StudioProject closeGaps(StudioProject project, String trackId) {
    final track = project.trackById(trackId);
    if (track == null) return project;
    return project.withTrack(_closeGaps(track));
  }

  static StudioTrack _closeGaps(StudioTrack track) {
    var cursor = 0;
    final clips = <StudioClip>[];
    for (final clip in track.ordered) {
      clips.add(clip.copyWith(startMs: cursor));
      cursor += clip.durationMs;
    }
    return track.copyWith(clips: clips);
  }

  /// Arranges clips into a split-screen grid.
  static StudioProject applySplitScreen(
    StudioProject project,
    List<String> clipIds,
    int rows,
    int columns,
  ) {
    if (clipIds.isEmpty) return project;
    final r = rows.clamp(1, 3);
    final c = columns.clamp(1, 3);
    final cellWidth = 1 / c;
    final cellHeight = 1 / r;

    var next = project;
    for (var index = 0; index < clipIds.length; index += 1) {
      final clip = next.clipById(clipIds[index]);
      if (clip == null) continue;
      final row = index ~/ c;
      final column = index % c;
      next = next.withClip(
        clip.copyWith(
          transform: clip.transform.copyWith(
            x: 0.5,
            y: 0.5,
            scale: 1,
            frame: StudioFrameRect(
              left: cellWidth * column,
              top: cellHeight * row,
              width: cellWidth,
              height: cellHeight,
            ),
          ),
        ),
      );
    }
    return next.copyWith(version: project.version + 1, updatedAt: DateTime.now());
  }

  static StudioProject addMarker(
    StudioProject project,
    int timeMs, {
    String label = 'Marker',
  }) {
    final markers = [
      ...project.markers,
      StudioMarker(timeMs: math.max(0, timeMs), label: label),
    ]..sort((a, b) => a.timeMs.compareTo(b.timeMs));
    return project.copyWith(markers: markers);
  }

  static StudioProject removeMarker(StudioProject project, int timeMs) {
    return project.copyWith(
      markers: project.markers
          .where((marker) => (marker.timeMs - timeMs).abs() > 20)
          .toList(),
    );
  }

  // -----------------------------------------------------------------------
  // Snapping and timing helpers
  // -----------------------------------------------------------------------

  /// Snaps [timeMs] to a nearby clip edge, the playhead, zero or a marker.
  ///
  /// [thresholdMs] is derived from the zoom level by the caller, so snapping
  /// feels the same at every scale.
  static int snapTime(
    StudioProject project,
    int timeMs, {
    required int thresholdMs,
    Set<String> excludeClipIds = const {},
    int? playheadMs,
  }) {
    var best = timeMs;
    var bestDistance = thresholdMs + 1;

    void consider(int candidate) {
      final distance = (candidate - timeMs).abs();
      if (distance < bestDistance) {
        bestDistance = distance;
        best = candidate;
      }
    }

    consider(0);
    if (playheadMs != null) consider(playheadMs);
    for (final marker in project.markers) {
      consider(marker.timeMs);
    }
    for (final clip in project.allClips) {
      if (excludeClipIds.contains(clip.id)) continue;
      consider(clip.startMs);
      consider(clip.endMs);
    }

    return best.clamp(0, StudioClipLimits.maxDurationMs);
  }

  static int _nextStart(StudioTrack track) {
    if (track.clips.isEmpty) return 0;
    return track.clips.map((clip) => clip.endMs).reduce(math.max);
  }

  static StudioTrack? _trackForAsset(
    StudioProject project,
    StudioAsset asset,
    String? trackId,
  ) {
    if (trackId != null) {
      final requested = project.trackById(trackId);
      if (requested != null &&
          requested.isAudio == (asset.kind == StudioAssetKind.audio)) {
        return requested;
      }
    }
    if (asset.kind == StudioAssetKind.audio) {
      for (final track in project.tracks) {
        if (track.isAudio && !track.locked) return track;
      }
      final created = StudioTrack(
        id: newId('track'),
        kind: StudioTrackKind.audio,
        name: 'Audio 1',
        height: 50,
      );
      return created;
    }
    for (final track in project.tracks) {
      if (!track.isAudio && track.kind == StudioTrackKind.video) return track;
    }
    for (final track in project.tracks) {
      if (!track.isAudio) return track;
    }
    return null;
  }

  static List<StudioAsset> _withAsset(
    StudioProject project,
    StudioAsset asset,
  ) {
    if (asset.id.trim().isEmpty) return project.assets;
    final next = [
      for (final existing in project.assets)
        if (existing.id != asset.id) existing,
      asset,
    ];
    return next;
  }

  /// Keeps only the part of an animation between two times.
  static StudioKeyframes sliceKeyframes(
    StudioKeyframes keyframes,
    int startMs,
    int endMs,
  ) {
    if (keyframes.isEmpty) return keyframes;
    final span = math.max(1, endMs - startMs);
    final tracks = <String, List<StudioKeyframe>>{};

    for (final entry in keyframes.tracks.entries) {
      final frames = <StudioKeyframe>[];
      for (final frame in entry.value) {
        if (frame.timeMs >= startMs && frame.timeMs <= endMs) {
          frames.add(
            StudioKeyframe(
              timeMs: frame.timeMs - startMs,
              value: frame.value,
              easing: frame.easing,
            ),
          );
        }
      }

      if (frames.isEmpty) {
        final value = keyframes.valueAt(entry.key, 0, startMs);
        frames.add(StudioKeyframe(timeMs: 0, value: value));
        frames.add(
          StudioKeyframe(
            timeMs: span,
            value: keyframes.valueAt(entry.key, 0, endMs),
          ),
        );
      } else {
        if (frames.first.timeMs > 0) {
          frames.insert(
            0,
            StudioKeyframe(
              timeMs: 0,
              value: keyframes.valueAt(entry.key, frames.first.value, startMs),
            ),
          );
        }
        if (frames.last.timeMs < span) {
          frames.add(
            StudioKeyframe(
              timeMs: span,
              value: keyframes.valueAt(entry.key, frames.last.value, endMs),
            ),
          );
        }
      }

      tracks[entry.key] = frames;
    }

    return StudioKeyframes(tracks);
  }
}
