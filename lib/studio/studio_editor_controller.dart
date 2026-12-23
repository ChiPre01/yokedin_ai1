import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:yoked_in/ai/movies/delivery/movie_delivery.dart';
import 'package:yoked_in/ai/movies/delivery/movie_files.dart';
import 'package:yoked_in/ai/movies/services/render_service_client.dart';
import 'package:yoked_in/ai/movies/services/render_service_config.dart';
import 'package:yoked_in/studio/encode/studio_encoder.dart';
import 'package:yoked_in/studio/engine/studio_audio_engine.dart';
import 'package:yoked_in/studio/model/studio_catalog.dart';
import 'package:yoked_in/studio/engine/studio_editing.dart';
import 'package:yoked_in/studio/engine/studio_frame_renderer.dart';
import 'package:yoked_in/studio/media/studio_media_cache.dart';
import 'package:yoked_in/studio/model/studio_asset.dart';
import 'package:yoked_in/studio/model/studio_project.dart';
import 'package:yoked_in/studio/project/studio_project_store.dart';
import 'package:yoked_in/studio/services/studio_ai_tools.dart';
import 'package:yoked_in/studio/services/studio_export_service.dart';
import 'package:yoked_in/studio/services/studio_import_service.dart';
import 'package:yoked_in/studio/services/studio_preview_audio.dart';
import 'package:yoked_in/studio/services/studio_server_export_service.dart';
import 'package:yoked_in/studio/services/studio_voice_recorder.dart';

enum StudioPanel {
  none,
  media,
  effects,
  transitions,
  text,
  audio,
  animation,
  tools,
  ai,
  templates,
  project,
  export,
}

/// State behind the Studio editor.
///
/// The controller owns one immutable project snapshot at a time, which makes
/// undo trivial and keeps the renderer honest: it always paints exactly what is
/// on screen, never a half-applied edit.
class StudioEditorController extends ChangeNotifier {
  StudioEditorController({
    required StudioProject project,
    StudioMediaCache? media,
    StudioProjectStore? store,
    StudioImportService? importer,
    StudioPreviewAudio? previewAudio,
  })  : media = media ?? StudioMediaCache(),
        store = store ?? createStudioProjectStore(),
        importer = importer ?? StudioImportService(),
        _previewAudio = previewAudio ?? StudioPreviewAudio(),
        _project = project {
    playheadMs = 0;
    _ticker = Ticker(_onTick);
    _schedulePreview();
  }

  final StudioMediaCache media;
  final StudioProjectStore store;
  final StudioImportService importer;
  final StudioPreviewAudio _previewAudio;

  StudioProject _project;
  StudioProject get project => _project;

  ui.Image? previewFrame;
  ui.Image? posterFrame;

  final List<ui.Image> _previewHistory = [];

  StudioPanel panel = StudioPanel.none;
  int playheadMs = 0;
  double pixelsPerSecond = 64;
  bool snapping = true;
  bool magnetic = true;
  bool playing = false;
  bool exporting = false;

  final Set<String> selection = {};
  String statusMessage = '';
  String lastError = '';

  StudioExportProgress? exportProgress;
  StudioExportOutcome? lastExport;
  String savedLabel = 'Saved';

  /// One preview renderer is kept alive while the project and preview size do
  /// not change, so playback reuses its caches instead of rebuilding it for
  /// every frame (about thirty a second).
  StudioFrameRenderer? _previewRenderer;
  StudioProject? _previewRendererProject;
  int _previewRendererWidth = 0;
  int _previewRendererHeight = 0;

  late final Ticker _ticker;
  final Stopwatch _clock = Stopwatch();
  int _playStartMs = 0;
  int _lastRenderAt = 0;
  int _lastAudioSyncAt = 0;
  bool _renderInFlight = false;
  bool _renderQueued = false;
  bool _disposed = false;

  final StudioVoiceRecorder _voiceRecorder = StudioVoiceRecorder();
  bool recording = false;

  Timer? _saveDebounce;
  final List<StudioProject> _undoStack = [];
  final List<StudioProject> _redoStack = [];
  void Function()? _cancelExport;

  /// Studio exports render inside the Docker container by default.
  ///
  /// The on-device canvas renderer plus the native encoder is what made long
  /// projects crash or overheat a phone; the container draws the same timeline
  /// and the finished MP4 is downloaded here. The device path is kept as an
  /// explicit opt-out, never as a silent fallback.
  bool exportOnServer = true;

  /// Kept open only while a cloud Web download waits for the user's explicit
  /// "I've saved my video" confirmation.
  RenderServiceClient? _pendingConfirmClient;

  bool _liveSnapshotTaken = false;

  StudioAiTools get ai => StudioAiTools(media: media);

  bool get canUndo => _undoStack.isNotEmpty;

  bool get canRedo => _redoStack.isNotEmpty;

  bool get hasSelection => selection.isNotEmpty;

  StudioClip? get activeClip {
    for (final id in selection) {
      final clip = _project.clipById(id);
      if (clip != null) return clip;
    }
    return null;
  }

  StudioTrack? get activeTrack {
    final clip = activeClip;
    if (clip == null) return null;
    return _project.trackOfClip(clip.id);
  }

  List<StudioClip> get selectedClips => [
        for (final id in selection)
          if (_project.clipById(id) != null) _project.clipById(id)!,
      ];

  int get durationMs => math.max(1000, _project.durationMs);

  List<StudioAsset> get assets => _project.assets;

  // -----------------------------------------------------------------------
  // Project changes
  // -----------------------------------------------------------------------

  void _setProject(StudioProject next, {bool render = true}) {
    _project = next;
    selection.removeWhere((id) => _project.clipById(id) == null);
    playheadMs = playheadMs.clamp(0, durationMs);
    _notify();
    _scheduleSave();
    if (render) _schedulePreview();
    if (playing) {
      _previewAudio.syncTo(_project, playheadMs);
    }
  }

  /// Applies an edit and records it for undo.
  void apply(StudioProject next) {
    if (identical(next, _project)) return;
    _undoStack.add(_project);
    if (_undoStack.length > 40) _undoStack.removeAt(0);
    _redoStack.clear();
    _setProject(next);
    statusMessage = '';
  }

  /// Applies a live change (a slider drag) without flooding the undo stack.
  ///
  /// The state before the first change of the drag is pushed once, so one undo
  /// reverses the whole gesture rather than one pixel of it.
  void applyLive(StudioProject next) {
    if (!_liveSnapshotTaken) {
      _undoStack.add(_project);
      if (_undoStack.length > 40) _undoStack.removeAt(0);
      _redoStack.clear();
      _liveSnapshotTaken = true;
    }
    _project = next;
    _notify();
    _scheduleSave();
    _schedulePreview();
  }

  void commitLive() {
    _liveSnapshotTaken = false;
  }

  void undo() {
    if (_undoStack.isEmpty) return;
    _redoStack.add(_project);
    _setProject(_undoStack.removeLast());
  }

  void redo() {
    if (_redoStack.isEmpty) return;
    _undoStack.add(_project);
    _setProject(_redoStack.removeLast());
  }

  void setPanel(StudioPanel value) {
    panel = panel == value ? StudioPanel.none : value;
    _notify();
  }

  void setZoom(double value) {
    pixelsPerSecond = value.clamp(12, 240);
    _notify();
  }

  void setSnapping(bool value) {
    snapping = value;
    _notify();
  }

  void setMagnetic(bool value) {
    magnetic = value;
    _notify();
  }

  void selectClip(String id, {bool add = false}) {
    if (add) {
      if (!selection.add(id)) selection.remove(id);
    } else {
      selection
        ..clear()
        ..add(id);
    }
    _notify();
  }

  void clearSelection() {
    if (selection.isEmpty) return;
    selection.clear();
    _notify();
  }

  void selectAll() {
    selection
      ..clear()
      ..addAll(_project.allClips.map((clip) => clip.id));
    _notify();
  }

  // -----------------------------------------------------------------------
  // Playback and preview
  // -----------------------------------------------------------------------

  void seek(int timeMs) {
    playheadMs = timeMs.clamp(0, durationMs);
    if (playing) {
      _playStartMs = playheadMs;
      _clock
        ..reset()
        ..start();
      _previewAudio.startAt(_project, playheadMs);
    }
    _notify();
    _schedulePreview();
  }

  void togglePlay() {
    if (playing) {
      pause();
    } else {
      play();
    }
  }

  void play() {
    if (_project.isEmpty) return;
    if (playheadMs >= durationMs - 30) playheadMs = 0;
    playing = true;
    _playStartMs = playheadMs;
    _clock
      ..reset()
      ..start();
    _ticker
      ..stop()
      ..start();
    _previewAudio.startAt(_project, playheadMs);
    _notify();
  }

  void pause() {
    playing = false;
    _ticker.stop();
    _clock.stop();
    _previewAudio.stop();
    _notify();
  }

  void _onTick(Duration elapsed) {
    if (!playing || _disposed) return;
    final next = _playStartMs + elapsed.inMilliseconds;
    if (next >= durationMs) {
      playheadMs = durationMs;
      pause();
      _schedulePreview();
      return;
    }
    playheadMs = next;

    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - _lastRenderAt > 30) {
      _lastRenderAt = now;
      _schedulePreview();
      // Notifying on every vblank rebuilt the whole editor twice per preview
      // frame: once here and once when the frame arrived. The playhead only
      // moves as fast as the preview loop can draw it, so notify here.
      _notify();
    }
    if (now - _lastAudioSyncAt > 220) {
      _lastAudioSyncAt = now;
      _previewAudio.syncTo(_project, playheadMs);
    }
  }

  Future<void> _schedulePreview() async {
    if (_disposed) return;
    if (_renderInFlight) {
      _renderQueued = true;
      return;
    }
    _renderInFlight = true;

    try {
      final size = previewSize;
      final renderer = _rendererFor(size.$1, size.$2);
      final image = await renderer.render(playheadMs);
      if (_disposed) {
        image.dispose();
        return;
      }

      previewFrame = image;
      _previewHistory.add(image);
      while (_previewHistory.length > 6) {
        _previewHistory.removeAt(0).dispose();
      }
      _notify();
    } catch (error) {
      debugPrint('Studio preview failed: $error');
      lastError = 'The preview could not be drawn: $error';
      _notify();
    } finally {
      _renderInFlight = false;
      if (_renderQueued) {
        _renderQueued = false;
        unawaited(_schedulePreview());
      }
    }
  }

  /// The preview renderer for this project and size, reusing the previous one
  /// when neither changed.
  StudioFrameRenderer _rendererFor(int width, int height) {
    final cached = _previewRenderer;
    if (cached != null &&
        identical(_previewRendererProject, _project) &&
        _previewRendererWidth == width &&
        _previewRendererHeight == height) {
      return cached;
    }

    cached?.dispose();
    final created = StudioFrameRenderer(
      project: _project,
      media: media,
      width: width,
      height: height,
    );
    _previewRenderer = created;
    _previewRendererProject = _project;
    _previewRendererWidth = width;
    _previewRendererHeight = height;
    return created;
  }

  /// Preview resolution: small enough for smooth playback, large enough to
  /// judge the frame.
  (int, int) get previewSize {
    final targetWidth = kIsWeb ? 640 : 854;
    final ratio = _project.aspectRatio;
    final width = math.min(targetWidth, _project.width);
    var height = (width / ratio).round();
    if (height.isOdd) height += 1;
    return (width.isEven ? width : width + 1, height);
  }

  /// Renders a single frame at a larger size, used by the export sheet and by
  /// the project thumbnail.
  Future<ui.Image?> renderPoster({int width = 480}) async {
    try {
      final height = math.max(2, (width / _project.aspectRatio).round());
      final renderer = StudioFrameRenderer(
        project: _project,
        media: media,
        width: width,
        height: height,
      );
      final image = await renderer.render(math.min(playheadMs, durationMs));
      renderer.dispose();
      return image;
    } catch (error) {
      debugPrint('Studio poster failed: $error');
      return null;
    }
  }

  // -----------------------------------------------------------------------
  // Timeline edits
  // -----------------------------------------------------------------------

  void splitAtPlayhead() {
    if (selection.isEmpty) {
      statusMessage = 'Select a clip to split.';
      _notify();
      return;
    }
    var next = _project;
    for (final id in selection) {
      next = StudioEditing.splitClip(next, id, playheadMs);
    }
    apply(next);
  }

  void deleteSelected() {
    if (selection.isEmpty) return;
    apply(
      StudioEditing.deleteClips(
        _project,
        StudioEditing.expandGroups(_project, selection),
        closeGaps: magnetic,
      ),
    );
    selection.clear();
    _notify();
  }

  void duplicateSelected() {
    if (selection.isEmpty) return;
    apply(
      StudioEditing.duplicateClips(
        _project,
        StudioEditing.expandGroups(_project, selection),
      ),
    );
  }

  void toggleGroup() {
    if (selection.length < 2) {
      statusMessage = 'Select two or more clips to group them.';
      _notify();
      return;
    }
    final grouped = selectedClips.every((clip) => clip.groupId.isNotEmpty);
    apply(StudioEditing.setGroup(_project, selection, group: !grouped));
  }

  void closeGaps() {
    final track = activeTrack;
    apply(
      track == null
          ? StudioEditing.closeGapsOnAllTracks(_project)
          : StudioEditing.closeGaps(_project, track.id),
    );
  }

  void moveClip(String clipId, int newStartMs, {String? trackId}) {
    final clip = _project.clipById(clipId);
    if (clip == null || clip.locked) return;
    final track = _project.trackOfClip(clipId);
    if (track == null || track.locked) return;

    var target = newStartMs.clamp(0, StudioClipLimits.maxDurationMs);
    if (snapping) {
      final threshold = (8 / pixelsPerSecond * 1000).round();
      target = StudioEditing.snapTime(
        _project,
        target,
        thresholdMs: threshold,
        excludeClipIds: selection.isEmpty ? {clipId} : selection,
        playheadMs: playheadMs,
      );
    }

    final ids = selection.contains(clipId) && selection.length > 1
        ? selection
        : {clipId};
    apply(
      StudioEditing.moveClips(
        _project,
        ids,
        target - clip.startMs,
        targetTrackId: trackId,
      ),
    );
  }

  void trimClipStart(String clipId, int deltaMs) {
    apply(StudioEditing.trimStart(_project, clipId, deltaMs));
  }

  void trimClipEnd(String clipId, int deltaMs) {
    final clip = _project.clipById(clipId);
    final asset = clip == null ? null : _project.assetFor(clip.assetId);
    apply(
      StudioEditing.trimEnd(
        _project,
        clipId,
        deltaMs,
        sourceDurationMs: asset != null && asset.kind != StudioAssetKind.image
            ? asset.durationMs
            : 0,
      ),
    );
  }

  void updateClip(String clipId, StudioClip Function(StudioClip clip) change,
      {bool live = false}) {
    final clip = _project.clipById(clipId);
    if (clip == null) return;
    final next = _project.withClip(change(clip));
    if (live) {
      applyLive(next);
    } else {
      apply(next);
    }
  }

  void updateSelected(StudioClip Function(StudioClip clip) change,
      {bool live = false}) {
    if (selection.isEmpty) return;
    var next = _project;
    for (final id in selection) {
      final clip = next.clipById(id);
      if (clip == null) continue;
      next = next.withClip(change(clip));
    }
    if (live) {
      applyLive(next);
    } else {
      apply(next);
    }
  }

  void renameProject(String name) {
    apply(StudioEditing.rename(_project, name));
  }

  void setExportSettings(StudioExportSettings settings) {
    apply(_project.copyWith(exportSettings: settings));
  }

  void setProjectFormat(int width, int height, int fps) {
    apply(
      _project.copyWith(
        width: width,
        height: height,
        fps: fps,
        exportSettings: StudioEditing.defaultExportSettings(width, height, fps),
      ),
    );
  }

  // -----------------------------------------------------------------------
  // Media
  // -----------------------------------------------------------------------

  Future<void> importVisuals() async {
    final assets = await importer.pickVisuals();
    if (assets.isEmpty) return;
    addAssets(assets);
  }

  Future<void> importAudio() async {
    final assets = await importer.pickAudio();
    if (assets.isEmpty) return;
    addAssets(assets, audioOnly: true);
  }

  void addAssets(List<StudioAsset> assets, {bool audioOnly = false}) {
    var next = _project;
    var start = playheadMs;
    var added = 0;

    for (final asset in assets) {
      if (audioOnly && asset.kind != StudioAssetKind.audio) continue;
      next = StudioEditing.addAsset(next, asset, startMs: start);
      start += asset.defaultClipDurationMs;
      added += 1;
    }
    if (added == 0) return;

    apply(next);
    panel = StudioPanel.none;
    statusMessage = assets.length == 1
        ? 'Added ${assets.first.name}'
        : 'Added ${assets.length} files';
    _notify();
  }

  bool get canRecordVoiceover => _voiceRecorder.isSupported && !recording;

  Future<void> toggleVoiceover() async {
    if (recording) {
      final path = await _voiceRecorder.stop();
      recording = false;
      _notify();
      if (path == null || path.isEmpty) return;

      final asset = await importer.createAsset(
        path: path,
        name: 'Voiceover ${DateTime.now().hour}:'
            '${DateTime.now().minute.toString().padLeft(2, '0')}',
        kind: StudioAssetKind.audio,
      );
      if (asset == null) {
        statusMessage = 'The recording could not be read back.';
        _notify();
        return;
      }
      addAssets([asset], audioOnly: true);
      return;
    }

    final started = await _voiceRecorder.start();
    recording = started;
    statusMessage = started
        ? 'Recording voiceover… tap again to stop.'
        : 'The microphone is not available. Check the app permission.';
    _notify();
  }

  Future<void> addLibrarySound(StudioSoundTrack sound) async {
    final asset = await importer.createSound(sound);
    if (asset == null) {
      statusMessage = 'The sound could not be generated on this device.';
      _notify();
      return;
    }
    addAssets([asset], audioOnly: true);
  }

  void addText({String? text}) {
    final before = _project.allClips.map((clip) => clip.id).toSet();
    apply(StudioEditing.addTextClip(_project, text: text ?? 'Your text'));
    final created =
        _project.allClips.where((clip) => !before.contains(clip.id));
    if (created.isNotEmpty) {
      selection
        ..clear()
        ..add(created.first.id);
    }
    panel = StudioPanel.text;
    _notify();
  }

  void addShape(StudioShapeType type, {String emoji = '⭐'}) {
    final before = _project.allClips.map((clip) => clip.id).toSet();
    apply(StudioEditing.addShapeClip(_project, type: type, emoji: emoji));
    final created =
        _project.allClips.where((clip) => !before.contains(clip.id));
    if (created.isNotEmpty) {
      selection
        ..clear()
        ..add(created.first.id);
    }
    panel = StudioPanel.tools;
    _notify();
  }

  void applyTemplate(String id) {
    apply(StudioTemplates.apply(_project, id));
    statusMessage = 'Template added. Every element is editable.';
    _notify();
  }

  Future<void> relinkMissing() async {
    var next = _project;
    var relinked = 0;
    for (final asset in _project.missingAssets) {
      final result = await importer.relink(asset);
      if (result == null) continue;
      next = next.copyWith(
        assets: [
          for (final existing in next.assets)
            if (existing.id == asset.id) result else existing,
        ],
      );
      media.forgetAsset(asset.id);
      relinked += 1;
    }
    if (relinked > 0) {
      apply(next);
      statusMessage = 'Relinked $relinked file${relinked == 1 ? '' : 's'}.';
      _notify();
    }
  }

  Future<void> refreshMissing() async {
    final checked = await importer.checkMissing(_project.assets);
    final missing = checked.where((asset) => asset.missing).length;
    if (missing > 0) {
      _setProject(
        _project.copyWith(
          assets: [
            for (final asset in _project.assets)
              checked.firstWhere(
                (item) => item.id == asset.id,
                orElse: () => asset,
              ),
          ],
        ),
        render: false,
      );
    }
  }

  // -----------------------------------------------------------------------
  // Templates, filters, effects
  // -----------------------------------------------------------------------

  void applyFilter(StudioFilterPreset filter) {
    updateSelected((clip) => filter.apply(clip));
    statusMessage = '${filter.name} applied';
    _notify();
  }

  void toggleEffect(StudioEffectType type) {
    updateSelected((clip) {
      final existing = clip.effects.any((effect) => effect.type == type);
      if (existing) {
        return clip.copyWith(
          effects: clip.effects.where((effect) => effect.type != type).toList(),
        );
      }
      return clip.copyWith(
        effects: [
          ...clip.effects,
          StudioEffect(
            type: type,
            color: type == StudioEffectType.chromaKey ? 0xFF00B140 : 0xFFFFFFFF,
          ),
        ],
      );
    });
  }

  void setEffectAmount(StudioEffectType type, double amount,
      {bool live = true}) {
    updateSelected(
      (clip) => clip.copyWith(
        effects: [
          for (final effect in clip.effects)
            if (effect.type == type)
              effect.copyWith(amount: amount)
            else
              effect,
        ],
      ),
      live: live,
    );
  }

  void setEffectColour(StudioEffect effect, int colour) {
    updateSelected(
      (clip) => clip.copyWith(
        effects: [
          for (final existing in clip.effects)
            if (existing.type == effect.type)
              existing.copyWith(color: colour)
            else
              existing,
        ],
      ),
    );
  }

  void setTransition(StudioTransitionType type) {
    updateSelected(
      (clip) => clip.copyWith(
        transitionIn: StudioTransition(
          type: type,
          durationMs: type.isCut ? 0 : 500,
        ),
      ),
    );
  }

  void setTransitionDuration(int ms) {
    updateSelected(
      (clip) => clip.copyWith(
        transitionIn: clip.transitionIn.copyWith(durationMs: ms),
      ),
      live: true,
    );
  }

  void setMask(StudioMaskType type) {
    updateSelected(
      (clip) => clip.copyWith(mask: clip.mask.copyWith(type: type)),
    );
  }

  void setSpeed(double speed, {bool live = false}) {
    if (selection.isEmpty) return;
    var next = _project;
    for (final id in selection) {
      final clip = next.clipById(id);
      if (clip == null) continue;
      final asset = next.assetFor(clip.assetId);
      next = StudioEditing.setClipSpeed(
        next,
        id,
        speed,
        sourceDurationMs: asset?.durationMs ?? 0,
      );
    }
    if (live) {
      applyLive(next);
    } else {
      apply(next);
    }
  }

  void setGrade(StudioColorGrade Function(StudioColorGrade grade) change,
      {bool live = true}) {
    updateSelected(
      (clip) => clip.copyWith(grade: change(clip.grade)),
      live: live,
    );
  }

  void setText(StudioTextSpec Function(StudioTextSpec spec) change,
      {bool live = true}) {
    updateSelected(
      (clip) => clip.copyWith(text: change(clip.text)),
      live: live,
    );
  }

  void setShape(StudioShapeSpec Function(StudioShapeSpec spec) change,
      {bool live = true}) {
    updateSelected(
      (clip) => clip.copyWith(shape: change(clip.shape)),
      live: live,
    );
  }

  void setAudio(StudioAudioSpec Function(StudioAudioSpec spec) change,
      {bool live = true}) {
    updateSelected(
      (clip) => clip.copyWith(audio: change(clip.audio)),
      live: live,
    );
  }

  void setTransform(StudioTransform Function(StudioTransform transform) change,
      {bool live = true}) {
    updateSelected(
      (clip) => clip.copyWith(transform: change(clip.transform)),
      live: live,
    );
  }

  void resetTransform() {
    updateSelected(
      (clip) => clip.copyWith(
        transform: const StudioTransform(),
        keyframes: const StudioKeyframes(),
      ),
    );
  }

  // -----------------------------------------------------------------------
  // Keyframes
  // -----------------------------------------------------------------------

  void addKeyframe(String property) {
    final clip = activeClip;
    if (clip == null) return;
    final local = (playheadMs - clip.startMs).clamp(0, clip.durationMs);
    final value = switch (property) {
      StudioKeyframes.opacity => clip.opacityAt(local),
      StudioKeyframes.scale => clip.scaleAt(local),
      StudioKeyframes.x => clip.xAt(local),
      StudioKeyframes.y => clip.yAt(local),
      StudioKeyframes.rotation => clip.rotationAt(local),
      StudioKeyframes.volume => clip.volumeAt(local),
      _ => 0.0,
    };

    updateClip(
      clip.id,
      (item) => item.copyWith(
        keyframes: item.keyframes.withKeyframe(property, local, value),
      ),
    );
    statusMessage = 'Keyframe added at ${timeLabel(playheadMs)}';
    _notify();
  }

  void clearAnimation() {
    updateSelected((clip) => clip.copyWith(keyframes: const StudioKeyframes()));
  }

  // -----------------------------------------------------------------------
  // AI tools
  // -----------------------------------------------------------------------

  Future<void> runSceneDetection() async {
    final clip = activeClip;
    if (clip == null || clip.kind != StudioClipKind.video) {
      statusMessage = 'Select a video clip first.';
      _notify();
      return;
    }
    statusMessage = 'Looking for cuts…';
    _notify();

    final cuts = await ai.detectScenes(_project, clip);
    if (cuts.isEmpty) {
      statusMessage = 'No clear cuts were found in this clip.';
      _notify();
      return;
    }
    apply(ai.applySceneCuts(_project, clip.id, cuts));
    statusMessage = 'Found ${cuts.length} cut${cuts.length == 1 ? '' : 's'}.';
    _notify();
  }

  Future<void> runTrackMotion() async {
    final clip = activeClip;
    if (clip == null || clip.kind != StudioClipKind.video) {
      statusMessage = 'Select a video clip to track.';
      _notify();
      return;
    }
    statusMessage = 'Tracking motion…';
    _notify();

    final tracked = await ai.trackMotion(_project, clip);
    if (tracked == null) {
      statusMessage = 'Nothing trackable was found in this clip.';
      _notify();
      return;
    }
    apply(_project.withClip(tracked));
    statusMessage = 'Motion tracked. Adjust or remove the keyframes in '
        'Animation.';
    _notify();
  }

  Future<void> runStabilise() async {
    final clip = activeClip;
    if (clip == null || clip.kind != StudioClipKind.video) {
      statusMessage = 'Select a video clip to stabilise.';
      _notify();
      return;
    }
    statusMessage = 'Reducing shake…';
    _notify();

    final stabilised = await ai.stabilise(_project, clip);
    if (stabilised == null) {
      statusMessage = 'This clip is already steady enough.';
      _notify();
      return;
    }
    apply(_project.withClip(stabilised));
    statusMessage = 'Shake reduced. Preview and export use the same keyframes.';
    _notify();
  }

  Future<void> runHighlights() async {
    final clip = activeClip;
    if (clip == null || clip.kind != StudioClipKind.video) {
      statusMessage = 'Select a video clip to find its highlights.';
      _notify();
      return;
    }
    statusMessage = 'Scoring the busiest moments…';
    _notify();

    final windows = await ai.findHighlights(_project, clip);
    if (windows.isEmpty) {
      statusMessage = 'This clip is too short to find highlights.';
      _notify();
      return;
    }
    apply(ai.applyHighlights(_project, clip, windows));
    statusMessage =
        'Kept ${windows.length} highlight${windows.length == 1 ? '' : 's'}.';
    _notify();
  }

  Future<void> runRemoveSilence() async {
    final clip = activeClip;
    if (clip == null) {
      statusMessage = 'Select an audio or video clip.';
      _notify();
      return;
    }
    statusMessage = 'Removing silent stretches…';
    _notify();

    final next = await ai.removeSilence(_project, clip);
    if (identical(next, _project)) {
      statusMessage = 'No long silences were found.';
      _notify();
      return;
    }
    apply(next);
    statusMessage = 'Silences removed.';
    _notify();
  }

  Future<void> runBeatSync() async {
    statusMessage = 'Analysing the beat…';
    _notify();

    final engine = StudioAudioEngine(project: _project, media: media);
    final beats = await engine.detectBeats();
    if (beats.isEmpty) {
      statusMessage = 'No clear beat was found. Add music first.';
      _notify();
      return;
    }
    apply(ai.syncToBeats(_project, beats));
    statusMessage = 'Found ${beats.length} beats and added markers.';
    _notify();
  }

  void addCaptions(String script) {
    if (script.trim().isEmpty) {
      statusMessage = 'Paste a script first.';
      _notify();
      return;
    }
    apply(ai.captionsFromScript(_project, script));
    statusMessage = 'Captions added as editable subtitle clips.';
    _notify();
  }

  void applySuggestion(StudioSuggestion suggestion) {
    final action = suggestion.action;
    if (action == null) return;
    apply(action(_project));
    statusMessage = '${suggestion.title} applied.';
    _notify();
  }

  // -----------------------------------------------------------------------
  // Export
  // -----------------------------------------------------------------------

  Future<void> startExport() async {
    if (exporting) return;
    exporting = true;
    lastError = '';
    lastExport = null;
    exportProgress = const StudioExportProgress(
      phase: StudioExportPhase.preparing,
      fraction: 0,
    );
    pause();
    _notify();

    try {
      final StudioExportOutcome outcome;

      if (exportOnServer) {
        final config = await RenderServiceConfig.load();
        if (!config.isConfigured) {
          throw StudioEncodeException(
            config.isCloud
                ? 'Cloud rendering is not configured in this build. Set '
                    'RENDER_CLOUD_URL, or turn off cloud rendering to export '
                    'with the local renderer.'
                : 'Enter the render service address, or turn off "Render in '
                    'Docker" to export on this device.',
          );
        }

        final client = RenderServiceClient.fromConfig(
          config: config,
          ownerUid: FirebaseAuth.instance.currentUser?.uid ?? '',
        );
        _pendingConfirmClient?.close();
        _pendingConfirmClient = null;
        final service = StudioServerExportService(
          client: client,
          media: media,
        );
        _cancelExport = service.cancel;

        try {
          outcome = await service.export(
            project: _project,
            onProgress: (progress) {
              exportProgress = progress;
              _notify();
            },
          );
          if (outcome.awaitingWebConfirmation) {
            _pendingConfirmClient = client;
          }
        } finally {
          if (_pendingConfirmClient != client) client.close();
        }
      } else {
        final service = StudioExportService(media: media);
        _cancelExport = service.cancel;

        outcome = await service.export(
          project: _project,
          onProgress: (progress) {
            exportProgress = progress;
            _notify();
          },
        );
      }

      lastExport = outcome;
      final record = StudioExportRecord(
        path: outcome.result.path,
        width: outcome.result.width,
        height: outcome.result.height,
        fps: _project.exportSettings.fps,
        durationMs: outcome.result.durationMs,
        sizeBytes: outcome.result.sizeBytes,
        hasAudio: outcome.result.hasAudio,
        finishedAt: DateTime.now(),
        savedTo: outcome.savedTo,
      );
      _project = _project.copyWith(exports: [..._project.exports, record]);
      _scheduleSave();
    } catch (error) {
      lastError = error.toString().replaceFirst('Exception: ', '');
    } finally {
      exporting = false;
      _cancelExport = null;
      _notify();
    }
  }

  void cancelExport() {
    _cancelExport?.call();
  }

  void _closeConfirmationClient() {
    _pendingConfirmClient?.close();
    _pendingConfirmClient = null;
  }

  /// Cloud Web: called only when the user taps "I've saved my video". The
  /// browser cannot verify that the download finished; the user's explicit
  /// action lets the Worker delete the cloud copy. Without it the copy expires
  /// after two hours on the server.
  Future<void> confirmWebExportSaved() async {
    final outcome = lastExport;
    if (outcome == null ||
        !outcome.awaitingWebConfirmation ||
        outcome.confirmationJobId.isEmpty) {
      return;
    }
    lastError = '';
    _notify();
    var client = _pendingConfirmClient;
    final created = client == null;
    try {
      if (client == null) {
        final config = await RenderServiceConfig.load();
        client = RenderServiceClient.fromConfig(
          config: config,
          ownerUid: FirebaseAuth.instance.currentUser?.uid ?? '',
        );
      }
      await client.confirmSaved(outcome.confirmationJobId);
      lastExport = outcome.copyWith(
        saved: true,
        savedTo: 'Downloads (confirmed by you)',
        awaitingWebConfirmation: false,
        confirmationMessage:
            'Thank you. The cloud copy has been removed. This app did not '
            'independently verify the browser download.',
        cloudDeleted: true,
        warning: '',
      );
    } on RenderServiceException catch (error) {
      lastError = error.message;
    } finally {
      if (client != null &&
          (created || identical(client, _pendingConfirmClient))) {
        if (identical(client, _pendingConfirmClient)) {
          _pendingConfirmClient = null;
        }
        client.close();
      }
      _notify();
    }
  }

  /// Repeats the platform save for a mobile export whose download succeeded
  /// but whose save failed. Confirmation is sent only after save succeeds.
  Future<void> retrySaveExport() async {
    final outcome = lastExport;
    if (outcome == null ||
        outcome.saved ||
        outcome.awaitingWebConfirmation ||
        outcome.result.path.trim().isEmpty) {
      return;
    }
    exporting = true;
    lastError = '';
    _notify();
    final config = await RenderServiceConfig.load();
    final client = RenderServiceClient.fromConfig(
      config: config,
      ownerUid: FirebaseAuth.instance.currentUser?.uid ?? '',
    );
    try {
      final delivery = await const MovieDelivery().save(
        title: _project.name,
        path: outcome.result.path,
        bytes: null,
        hasAudio: outcome.result.hasAudio,
      );
      if (!delivery.saved) {
        lastError = delivery.error.isEmpty
            ? 'The video could not be saved to this device.'
            : delivery.error;
        return;
      }
      var updated = outcome.copyWith(
        saved: true,
        savedTo: delivery.label,
        deliveryError: '',
        warning: '',
      );
      if (client.isCloudBackend && outcome.confirmationJobId.isNotEmpty) {
        try {
          await client.confirmSaved(outcome.confirmationJobId);
          updated = updated.copyWith(cloudDeleted: true, warning: '');
        } on RenderServiceException catch (error) {
          updated = updated.copyWith(
            warning: 'Saved to ${delivery.label}. The cloud copy could not be '
                'removed now (${error.message}) and will be deleted '
                'automatically within two hours.',
          );
        }
      }
      await MovieFiles.delete(outcome.result.path);
      lastExport = updated;
    } on RenderServiceException catch (error) {
      lastError = error.message;
    } finally {
      client.close();
      exporting = false;
      _notify();
    }
  }

  /// Switches between the Docker renderer and the on-device one.
  void setExportTarget(bool useServer) {
    if (exportOnServer == useServer) return;
    exportOnServer = useServer;
    _notify();
  }

  // -----------------------------------------------------------------------
  // Persistence
  // -----------------------------------------------------------------------

  void _scheduleSave() {
    _saveDebounce?.cancel();
    savedLabel = 'Saving…';
    _saveDebounce = Timer(const Duration(milliseconds: 900), () async {
      final ok = await store.save(_project);
      if (_disposed) return;
      savedLabel = ok ? 'Saved' : 'Not saved';
      _notify();
    });
  }

  Future<void> saveNow() async {
    _saveDebounce?.cancel();
    final ok = await store.save(_project);
    savedLabel = ok ? 'Saved' : 'Not saved';
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  String timeLabel(int ms) {
    final clamped = math.max(0, ms);
    final seconds = clamped ~/ 1000;
    final minutes = seconds ~/ 60;
    final rest = seconds % 60;
    final hundredths = (clamped % 1000) ~/ 10;
    return '$minutes:${rest.toString().padLeft(2, '0')}.'
        '${hundredths.toString().padLeft(2, '0')}';
  }

  String get playheadLabel => timeLabel(playheadMs);

  String get durationLabel => timeLabel(durationMs);

  @override
  void dispose() {
    _disposed = true;
    _closeConfirmationClient();
    _saveDebounce?.cancel();
    _ticker.dispose();
    unawaited(_previewAudio.dispose());
    unawaited(_voiceRecorder.dispose());
    media.dispose();
    _previewRenderer?.dispose();
    _previewRenderer = null;
    for (final image in _previewHistory) {
      image.dispose();
    }
    posterFrame?.dispose();
    previewFrame = null;
    super.dispose();
  }
}
