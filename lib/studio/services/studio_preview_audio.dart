import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';
import 'package:yoked_in/studio/model/studio_project.dart';

/// Plays the project's audible clips while the preview runs.
///
/// Each active clip gets its own player, seeked into the source at the exact
/// timeline offset and stopped on its own end. The export mixes the same files
/// into one track, so what the user hears here is the arrangement they get.
///
/// A clip that the platform cannot play is skipped; it never blocks playback.
class StudioPreviewAudio {
  final Map<String, AudioPlayer> _players = {};
  final Map<String, Timer> _ends = {};
  bool _muted = false;

  bool get isMuted => _muted;

  void setMuted(bool muted) {
    _muted = muted;
    if (muted) {
      for (final player in _players.values) {
        player.setVolume(0);
      }
    }
  }

  /// Starts every clip that is audible at [timeMs].
  Future<void> startAt(StudioProject project, int timeMs) async {
    await stop();
    await _sync(project, timeMs);
  }

  /// Brings the players in line with the playhead during playback.
  Future<void> syncTo(StudioProject project, int timeMs) async {
    if (_muted) return;
    await _sync(project, timeMs);
  }

  Future<void> _sync(StudioProject project, int timeMs) async {
    final expected = <String, StudioClip>{};
    final volumes = <String, double>{};

    for (final track in project.tracks) {
      if (track.muted) continue;
      for (final clip in track.clips) {
        if (timeMs < clip.startMs || timeMs >= clip.endMs) continue;
        if (clip.kind == StudioClipKind.text ||
            clip.kind == StudioClipKind.shape) {
          continue;
        }
        final asset = project.assetFor(clip.assetId);
        if (asset == null || asset.path.trim().isEmpty) continue;
        if (!asset.hasAudio &&
            (clip.kind == StudioClipKind.audio ||
                clip.kind == StudioClipKind.video)) {
          // A video without audio is common; skip it silently.
          if (clip.kind == StudioClipKind.audio) continue;
        }

        expected[clip.id] = clip;
        volumes[clip.id] =
            (clip.volumeAt(timeMs - clip.startMs) * track.volume).clamp(0.0, 1.0);
      }
    }

    // Stop players whose clip has ended.
    for (final id in _players.keys.toList()) {
      if (!expected.containsKey(id)) {
        await _stopClip(id);
      }
    }

    for (final entry in expected.entries) {
      if (_players.containsKey(entry.key)) {
        final player = _players[entry.key]!;
        try {
          await player.setVolume(volumes[entry.key] ?? 1);
        } catch (_) {}
        continue;
      }

      final clip = entry.value;
      final asset = project.assetFor(clip.assetId);
      if (asset == null) continue;

      final player = AudioPlayer();
      try {
        if (kIsWeb) {
          await player.setUrl(asset.path);
        } else {
          await player.setFilePath(asset.path);
        }

        final intoSource = (timeMs - clip.startMs) * clip.speed;
        final position = clip.reversed
            ? clip.trimStartMs +
                (clip.durationMs * clip.speed - intoSource).round()
            : clip.trimStartMs + intoSource.round();

        await player.seek(Duration(milliseconds: position.clamp(0, 1 << 31)));
        await player.setVolume(volumes[clip.id] ?? 1);
        unawaited(player.play());

        _players[clip.id] = player;

        final remaining = clip.endMs - timeMs;
        _ends[clip.id] = Timer(
          Duration(milliseconds: remaining.clamp(0, 24 * 60 * 60 * 1000)),
          () => _stopClip(clip.id),
        );
      } catch (error) {
        debugPrint('Studio preview audio could not play: $error');
        unawaited(player.dispose());
      }
    }
  }

  Future<void> _stopClip(String id) async {
    _ends.remove(id)?.cancel();
    final player = _players.remove(id);
    if (player == null) return;
    try {
      await player.stop();
    } catch (_) {}
    await player.dispose();
  }

  Future<void> stop() async {
    for (final timer in _ends.values) {
      timer.cancel();
    }
    _ends.clear();

    for (final player in _players.values.toList()) {
      try {
        await player.stop();
      } catch (_) {}
      await player.dispose();
    }
    _players.clear();
  }

  Future<void> dispose() => stop();
}
