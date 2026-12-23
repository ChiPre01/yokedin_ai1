import 'dart:ui' as ui;
import 'dart:ui' show FontFeature;

import 'package:flutter/material.dart';
import 'package:yoked_in/studio/engine/studio_audio_engine.dart';
import 'package:yoked_in/studio/engine/studio_editing.dart';
import 'package:yoked_in/studio/model/studio_asset.dart';
import 'package:yoked_in/studio/model/studio_project.dart';
import 'package:yoked_in/studio/studio_editor_controller.dart';
import 'package:yoked_in/studio/widgets/studio_ui.dart';
import 'package:yoked_in/theme/app_theme.dart';

/// The multitrack timeline.
///
/// Clips are real widgets, not a painting surface, so every clip keeps its own
/// gesture handling, accessibility label and context menu while the track area
/// stays virtualised by the scroll views around it.
class StudioTimelineView extends StatefulWidget {
  const StudioTimelineView({super.key, required this.controller});

  final StudioEditorController controller;

  @override
  State<StudioTimelineView> createState() => _StudioTimelineViewState();
}

class _StudioTimelineViewState extends State<StudioTimelineView> {
  static const double _headerWidth = 116;
  static const double _rulerHeight = 26;

  final ScrollController _horizontal = ScrollController();
  final Map<String, Future<ui.Image?>> _thumbnails = {};
  final Map<String, Future<List<double>>> _waveforms = {};

  String? _draggingClip;
  int _dragDeltaMs = 0;
  String? _trimmingClip;
  int _trimDeltaMs = 0;
  bool _trimStart = true;

  StudioEditorController get controller => widget.controller;

  @override
  void dispose() {
    _horizontal.dispose();
    super.dispose();
  }

  double get _pps => controller.pixelsPerSecond;

  double _xFor(int ms) => ms * _pps / 1000;

  int _msFor(double x) => (x / _pps * 1000).round();

  double get _contentWidth {
    final span = controller.durationMs + 6000;
    return (_xFor(span) + 240).clamp(600.0, 60000.0);
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        return Container(
          decoration:  BoxDecoration(
            color: StudioPalette.panel,
            border: Border(top: BorderSide(color: StudioPalette.border)),
          ),
          child: Column(
            children: [
              _toolbar(),
              Expanded(child: _body()),
            ],
          ),
        );
      },
    );
  }

  Widget _toolbar() {
    return Container(
      height: 46,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration:  BoxDecoration(
        border: Border(bottom: BorderSide(color: StudioPalette.border)),
      ),
      child: Row(
        children: [
          _iconButton(
            icon: Icons.zoom_out,
            tooltip: 'Zoom out',
            onTap: () => controller.setZoom(_pps / 1.35),
          ),
          SizedBox(
            width: 96,
            child: SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: 2,
                activeTrackColor: StudioPalette.accent,
                inactiveTrackColor: StudioPalette.border,
                thumbColor: StudioPalette.white,
                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
              ),
              child: Slider(
                value: _pps.clamp(12, 240),
                min: 12,
                max: 240,
                onChanged: controller.setZoom,
              ),
            ),
          ),
          _iconButton(
            icon: Icons.zoom_in,
            tooltip: 'Zoom in',
            onTap: () => controller.setZoom(_pps * 1.35),
          ),
          const SizedBox(width: 4),
          _toggleChip(
            label: 'Snap',
            icon: Icons.straighten,
            active: controller.snapping,
            onTap: () => controller.setSnapping(!controller.snapping),
          ),
          const SizedBox(width: 6),
          _toggleChip(
            label: 'Magnetic',
            icon: Icons.auto_awesome_motion,
            active: controller.magnetic,
            onTap: () => controller.setMagnetic(!controller.magnetic),
          ),
          const Spacer(),
          _iconButton(
            icon: Icons.flag_outlined,
            tooltip: 'Marker at playhead',
            onTap: () => controller.apply(
              StudioEditing.addMarker(controller.project, controller.playheadMs),
            ),
          ),
          _iconButton(
            icon: Icons.compress,
            tooltip: 'Close gaps',
            onTap: controller.closeGaps,
          ),
          PopupMenuButton<StudioTrackKind>(
            tooltip: 'Add a track',
            color: StudioPalette.cardRaised,
            icon:  Icon(
              Icons.add,
              size: 19,
              color: StudioPalette.muted,
            ),
            onSelected: (kind) => controller.apply(
              StudioEditing.addTrack(controller.project, kind),
            ),
            itemBuilder: (context) => [
              for (final kind in StudioTrackKind.values)
                PopupMenuItem(
                  value: kind,
                  child: Text(
                    '${kind.label} track',
                    style:  TextStyle(color: StudioPalette.text, fontSize: 13),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _body() {
    final project = controller.project;

    return SingleChildScrollView(
      child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: _headerWidth,
              child: Column(
                children: [
                  SizedBox(
                    height: _rulerHeight,
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Padding(
                        padding: const EdgeInsets.only(left: 10),
                        child: Text(
                          controller.playheadLabel,
                          style:  TextStyle(
                            color: StudioPalette.muted,
                            fontSize: 10,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    ),
                  ),
                  for (final track in project.tracks) _trackHeader(track),
                  const SizedBox(height: 300),
                ],
              ),
            ),
            Expanded(
              child: SingleChildScrollView(
                controller: _horizontal,
                scrollDirection: Axis.horizontal,
                child: SizedBox(
                  width: _contentWidth,
                  child: Stack(
                    children: [
                      Column(
                        children: [
                          _ruler(),
                          for (final track in project.tracks) _trackLane(track),
                          const SizedBox(height: 300),
                        ],
                      ),
                      Positioned(
                        left: _xFor(controller.playheadMs) - 1,
                        top: 0,
                        bottom: 0,
                        child: IgnorePointer(
                          child: Container(
                            width: 2,
                            color: StudioPalette.hot,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
    );
  }

  // -----------------------------------------------------------------------
  // Ruler and track headers
  // -----------------------------------------------------------------------

  Widget _ruler() {
    final stepMs = _pps < 30
        ? 5000
        : _pps < 70
            ? 2000
            : _pps < 130
                ? 1000
                : 500;

    final marks = <Widget>[];
    for (var time = 0; time <= controller.durationMs + 5000; time += stepMs) {
      marks.add(
        Positioned(
          left: _xFor(time),
          bottom: 0,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                controller.timeLabel(time).substring(
                      0,
                      controller.timeLabel(time).length - 3,
                    ),
                style:  TextStyle(
                  color: StudioPalette.muted,
                  fontSize: 9,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
              Container(
                width: 1,
                height: 6,
                color: StudioPalette.border,
              ),
            ],
          ),
        ),
      );
    }

    for (final marker in controller.project.markers) {
      marks.add(
        Positioned(
          left: _xFor(marker.timeMs) - 4,
          top: 2,
          child: GestureDetector(
            onTap: () => controller.apply(
              StudioEditing.removeMarker(controller.project, marker.timeMs),
            ),
            child:  Icon(
              Icons.flag,
              size: 9,
              color: StudioPalette.textClip,
            ),
          ),
        ),
      );
    }

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (details) => controller.seek(_msFor(details.localPosition.dx)),
      onHorizontalDragUpdate: (details) =>
          controller.seek(_msFor(details.localPosition.dx)),
      child: SizedBox(
        height: _rulerHeight,
        width: _contentWidth,
        child: Stack(children: marks),
      ),
    );
  }

  Widget _trackHeader(StudioTrack track) {
    final colour = studioTrackColour(track.kind.id);
    return Container(
      height: track.height,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration:  BoxDecoration(
        border: Border(
          bottom: BorderSide(color: StudioPalette.border, width: 0.6),
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 3,
            height: 22,
            decoration: BoxDecoration(
              color: colour,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  track.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style:  TextStyle(
                    color: StudioPalette.text,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  track.kind.label,
                  style:  TextStyle(
                    color: StudioPalette.muted,
                    fontSize: 9,
                  ),
                ),
              ],
            ),
          ),
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              GestureDetector(
                onTap: () => controller.apply(
                  StudioEditing.updateTrack(
                    controller.project,
                    track.copyWith(visible: !track.visible),
                  ),
                ),
                child: Icon(
                  track.visible ? Icons.visibility_outlined : Icons.visibility_off_outlined,
                  size: 14,
                  color: track.visible ? StudioPalette.muted : StudioPalette.hot,
                ),
              ),
              const SizedBox(height: 4),
              GestureDetector(
                onTap: () => controller.apply(
                  StudioEditing.updateTrack(
                    controller.project,
                    track.copyWith(locked: !track.locked),
                  ),
                ),
                child: Icon(
                  track.locked ? Icons.lock : Icons.lock_open,
                  size: 13,
                  color: track.locked ? StudioPalette.textClip : StudioPalette.muted,
                ),
              ),
            ],
          ),
          if (track.isAudio)
            GestureDetector(
              onTap: () => controller.apply(
                StudioEditing.updateTrack(
                  controller.project,
                  track.copyWith(muted: !track.muted),
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.only(left: 4),
                child: Icon(
                  track.muted ? Icons.volume_off : Icons.volume_up,
                  size: 14,
                  color: track.muted ? StudioPalette.hot : StudioPalette.muted,
                ),
              ),
            ),
          PopupMenuButton<String>(
            padding: EdgeInsets.zero,
            icon:  Icon(Icons.more_vert, size: 14, color: StudioPalette.muted),
            color: StudioPalette.cardRaised,
            onSelected: (value) => _trackAction(track, value),
            itemBuilder: (context) => [
               PopupMenuItem(
                value: 'up',
                child: Text('Move up', style: TextStyle(color: StudioPalette.text, fontSize: 12)),
              ),
               PopupMenuItem(
                value: 'down',
                child: Text('Move down', style: TextStyle(color: StudioPalette.text, fontSize: 12)),
              ),
              if (track.isAudio)
                 PopupMenuItem(
                  value: 'volume',
                  child: Text('Track volume', style: TextStyle(color: StudioPalette.text, fontSize: 12)),
                ),
               PopupMenuItem(
                value: 'delete',
                child: Text('Delete track', style: TextStyle(color: StudioPalette.hot, fontSize: 12)),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _trackAction(StudioTrack track, String action) async {
    switch (action) {
      case 'up':
        controller.apply(StudioEditing.moveTrack(controller.project, track.id, -1));
      case 'down':
        controller.apply(StudioEditing.moveTrack(controller.project, track.id, 1));
      case 'delete':
        final ok = await studioConfirm(
          context,
          title: 'Delete ${track.name}?',
          message: 'Every clip on this track is removed. You can undo this.',
          confirmLabel: 'Delete',
          destructive: true,
        );
        if (ok) {
          controller.apply(
            StudioEditing.removeTrack(controller.project, track.id),
          );
        }
      case 'volume':
        if (!mounted) return;
        await showDialog<void>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            backgroundColor: StudioPalette.panel,
            title: Text(
              '${track.name} volume',
              style:  TextStyle(color: StudioPalette.text, fontSize: 15),
            ),
            content: StatefulBuilder(
              builder: (context, setDialogState) => StudioSliderRow(
                label: 'Volume',
                value: track.volume,
                min: 0,
                max: 2,
                format: (value) => '${(value * 100).round()}%',
                onChanged: (value) {
                  controller.applyLive(
                    StudioEditing.updateTrack(
                      controller.project,
                      track.copyWith(volume: value),
                    ),
                  );
                  setDialogState(() {});
                },
                onChangeEnd: controller.commitLive,
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child:  Text('Done', style: TextStyle(color: StudioPalette.accent)),
              ),
            ],
          ),
        );
    }
  }

  // -----------------------------------------------------------------------
  // Track lane and clips
  // -----------------------------------------------------------------------

  Widget _trackLane(StudioTrack track) {
    final key = GlobalKey();
    return DragTarget<StudioAsset>(
      key: key,
      onAcceptWithDetails: (details) {
        final box = key.currentContext?.findRenderObject() as RenderBox?;
        final local = box?.globalToLocal(details.offset);
        final start = local == null ? controller.playheadMs : _msFor(local.dx);

        final before = controller.project.allClips.map((clip) => clip.id).toSet();
        controller.addAssets([details.data], audioOnly: track.isAudio);
        final created = controller.project.allClips
            .where((clip) => !before.contains(clip.id))
            .toList();
        if (created.isEmpty) return;

        final clip = created.first;
        controller.apply(
          StudioEditing.moveClips(
            controller.project,
            {clip.id},
            start - clip.startMs,
            targetTrackId: track.id,
          ),
        );
      },
      builder: (context, candidate, rejected) {
        return Container(
          height: track.height,
          decoration: BoxDecoration(
            color: candidate.isNotEmpty
                ? StudioPalette.accent.withValues(alpha: 0.08)
                : Colors.transparent,
            border:  Border(
              bottom: BorderSide(color: StudioPalette.border, width: 0.6),
            ),
          ),
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              for (final clip in track.clips) _clipBlock(track, clip),
            ],
          ),
        );
      },
    );
  }

  Widget _clipBlock(StudioTrack track, StudioClip clip) {
    final colour = studioTrackColour(track.kind.id);
    final selected = controller.selection.contains(clip.id);
    final isDragging = _draggingClip == clip.id;
    final isTrimming = _trimmingClip == clip.id;

    final offsetMs = isTrimming ? 0 : (isDragging ? _dragDeltaMs : 0);
    var left = _xFor(clip.startMs + offsetMs);
    var width = _xFor(clip.durationMs).clamp(14.0, 5000.0);

    if (isTrimming) {
      if (_trimStart) {
        left += _xFor(_trimDeltaMs);
        width -= _xFor(_trimDeltaMs);
      } else {
        width += _xFor(_trimDeltaMs);
      }
      width = width.clamp(14.0, 5000.0);
    }

    return Positioned(
      left: left,
      top: 5,
      height: track.height - 10,
      width: width,
      child: GestureDetector(
        onTap: () => controller.selectClip(clip.id),
        onLongPress: () => _clipMenu(clip),
        onPanStart: (_) {
          if (clip.locked || track.locked) return;
          controller.selectClip(clip.id);
          setState(() {
            _draggingClip = clip.id;
            _dragDeltaMs = 0;
          });
        },
        onPanUpdate: (details) {
          if (_draggingClip != clip.id) return;
          setState(() {
            _dragDeltaMs += _msFor(details.delta.dx);
          });
        },
        onPanEnd: (_) {
          if (_draggingClip != clip.id) return;
          final delta = _dragDeltaMs;
          setState(() {
            _draggingClip = null;
            _dragDeltaMs = 0;
          });
          controller.moveClip(clip.id, clip.startMs + delta);
        },
        onPanCancel: () => setState(() {
          _draggingClip = null;
          _dragDeltaMs = 0;
        }),
        child: Container(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: [
                colour.withValues(alpha: 0.85),
                colour.withValues(alpha: 0.55),
              ],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: selected ? StudioPalette.white : Colors.transparent,
              width: selected ? 2 : 0,
            ),
            boxShadow: selected
                ? [
                    BoxShadow(
                      color: colour.withValues(alpha: 0.4),
                      blurRadius: 8,
                    ),
                  ]
                : null,
          ),
          clipBehavior: Clip.antiAlias,
          child: Stack(
            children: [
              Positioned.fill(child: _clipPreview(clip, track)),
              Positioned(
                left: 6,
                right: 6,
                top: 4,
                child: Row(
                  children: [
                    Icon(_clipIcon(clip), size: 10, color: Colors.white),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        clip.name.isEmpty ? clip.kind.name : clip.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style:  TextStyle(
                          color: Colors.white,
                          fontSize: 9.5,
                          fontWeight: FontWeight.w600,
                          shadows: [Shadow(color: AppColors.muted, blurRadius: 3)],
                        ),
                      ),
                    ),
                    if (clip.effects.isNotEmpty)
                      const Icon(Icons.auto_awesome, size: 9, color: Colors.white70),
                  ],
                ),
              ),
              if (clip.keyframes.isEmpty == false)
                const Positioned(
                  right: 4,
                  bottom: 3,
                  child: Icon(Icons.timeline, size: 9, color: Colors.white70),
                ),
              // Trim handles.
              Positioned(
                left: 0,
                top: 0,
                bottom: 0,
                width: 10,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onHorizontalDragStart: (_) => setState(() {
                    _trimmingClip = clip.id;
                    _trimStart = true;
                    _trimDeltaMs = 0;
                  }),
                  onHorizontalDragUpdate: (details) => setState(() {
                    _trimDeltaMs += _msFor(details.delta.dx);
                  }),
                  onHorizontalDragEnd: (_) {
                    final delta = _trimDeltaMs;
                    setState(() {
                      _trimmingClip = null;
                      _trimDeltaMs = 0;
                    });
                    controller.trimClipStart(clip.id, delta);
                  },
                  child: Container(
                    color: Colors.white.withValues(alpha: selected ? 0.25 : 0.001),
                  ),
                ),
              ),
              Positioned(
                right: 0,
                top: 0,
                bottom: 0,
                width: 10,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onHorizontalDragStart: (_) => setState(() {
                    _trimmingClip = clip.id;
                    _trimStart = false;
                    _trimDeltaMs = 0;
                  }),
                  onHorizontalDragUpdate: (details) => setState(() {
                    _trimDeltaMs += _msFor(details.delta.dx);
                  }),
                  onHorizontalDragEnd: (_) {
                    final delta = _trimDeltaMs;
                    setState(() {
                      _trimmingClip = null;
                      _trimDeltaMs = 0;
                    });
                    controller.trimClipEnd(clip.id, delta);
                  },
                  child: Container(
                    color: Colors.white.withValues(alpha: selected ? 0.25 : 0.001),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _clipPreview(StudioClip clip, StudioTrack track) {
    if (clip.kind == StudioClipKind.audio || track.isAudio) {
      return FutureBuilder<List<double>>(
        future: _waveform(clip),
        builder: (context, snapshot) {
          final peaks = snapshot.data;
          if (peaks == null) return const SizedBox.shrink();
          return CustomPaint(
            painter: _WaveformPainter(peaks: peaks),
          );
        },
      );
    }

    if (clip.kind == StudioClipKind.text) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(8, 18, 8, 0),
        child: Align(
          alignment: Alignment.bottomLeft,
          child: Text(
            clip.text.text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: Colors.white.withValues(alpha: 0.85),
              fontSize: 9,
              fontStyle: FontStyle.italic,
            ),
          ),
        ),
      );
    }

    if (clip.kind == StudioClipKind.shape) {
      return Center(
        child: Icon(
          clip.shape.type == StudioShapeType.emoji
              ? Icons.emoji_emotions_outlined
              : Icons.category_outlined,
          color: Colors.white54,
          size: 18,
        ),
      );
    }

    if (clip.kind == StudioClipKind.image) {
      return FutureBuilder<ui.Image?>(
        future: _thumbnail(clip),
        builder: (context, snapshot) {
          final image = snapshot.data;
          if (image == null) return const SizedBox.shrink();
          return Opacity(
            opacity: 0.75,
            child: RawImage(image: image, fit: BoxFit.cover),
          );
        },
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 18, 8, 4),
      child: Align(
        alignment: Alignment.bottomLeft,
        child: Text(
          clip.speed == 1 ? '' : '${clip.speed.toStringAsFixed(2)}×',
          style: const TextStyle(
            color: Colors.white70,
            fontSize: 9,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }

  Future<ui.Image?> _thumbnail(StudioClip clip) {
    return _thumbnails.putIfAbsent(clip.id, () async {
      final asset = controller.project.assetFor(clip.assetId);
      if (asset == null) return null;
      if (clip.kind == StudioClipKind.image) {
        return controller.media.still(asset, maxWidth: 140);
      }
      return controller.media.videoFrame(
        asset,
        clip.trimStartMs + 400,
        width: 140,
        height: 80,
      );
    });
  }

  Future<List<double>> _waveform(StudioClip clip) {
    return _waveforms.putIfAbsent(clip.id, () async {
      final asset = controller.project.assetFor(clip.assetId);
      if (asset == null) return const <double>[];
      final wav = await controller.media.pcm(asset);
      if (wav == null) return const <double>[];
      return StudioAudioEngine.peaks(wav, 64);
    });
  }

  IconData _clipIcon(StudioClip clip) {
    switch (clip.kind) {
      case StudioClipKind.video:
        return Icons.videocam_outlined;
      case StudioClipKind.image:
        return Icons.image_outlined;
      case StudioClipKind.text:
        return Icons.text_fields;
      case StudioClipKind.shape:
        return Icons.star_outline;
      case StudioClipKind.audio:
        return Icons.graphic_eq;
    }
  }

  Future<void> _clipMenu(StudioClip clip) async {
    final action = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: StudioPalette.panel,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading:  Icon(Icons.content_cut, color: StudioPalette.text),
              title:  Text('Split at playhead', style: TextStyle(color: StudioPalette.text)),
              onTap: () => Navigator.pop(sheetContext, 'split'),
            ),
            ListTile(
              leading:  Icon(Icons.copy, color: StudioPalette.text),
              title:  Text('Duplicate', style: TextStyle(color: StudioPalette.text)),
              onTap: () => Navigator.pop(sheetContext, 'duplicate'),
            ),
            ListTile(
              leading:  Icon(Icons.group_work_outlined, color: StudioPalette.text),
              title:  Text('Group with selection', style: TextStyle(color: StudioPalette.text)),
              onTap: () => Navigator.pop(sheetContext, 'group'),
            ),
            if (clip.kind == StudioClipKind.video)
              ListTile(
                leading:  Icon(Icons.pause_circle_outline, color: StudioPalette.text),
                title:  Text('Freeze this frame', style: TextStyle(color: StudioPalette.text)),
                onTap: () => Navigator.pop(sheetContext, 'freeze'),
              ),
            if (clip.kind == StudioClipKind.video || clip.kind == StudioClipKind.image)
              ListTile(
                leading:  Icon(Icons.flip, color: StudioPalette.text),
                title:  Text('Mirror horizontally', style: TextStyle(color: StudioPalette.text)),
                onTap: () => Navigator.pop(sheetContext, 'mirror'),
              ),
            ListTile(
              leading:  Icon(Icons.swap_horiz, color: StudioPalette.text),
              title:  Text('Reverse playback', style: TextStyle(color: StudioPalette.text)),
              onTap: () => Navigator.pop(sheetContext, 'reverse'),
            ),
            ListTile(
              leading:  Icon(Icons.key, color: StudioPalette.text),
              title:  Text('Keyframe opacity here', style: TextStyle(color: StudioPalette.text)),
              onTap: () => Navigator.pop(sheetContext, 'keyframe'),
            ),
            ListTile(
              leading:  Icon(Icons.delete_outline, color: StudioPalette.hot),
              title:  Text('Delete', style: TextStyle(color: StudioPalette.hot)),
              onTap: () => Navigator.pop(sheetContext, 'delete'),
            ),
          ],
        ),
      ),
    );

    if (!mounted || action == null) return;
    switch (action) {
      case 'split':
        controller.selectClip(clip.id);
        controller.splitAtPlayhead();
      case 'duplicate':
        controller.selectClip(clip.id);
        controller.duplicateSelected();
      case 'group':
        if (!controller.selection.contains(clip.id)) {
          controller.selectClip(clip.id, add: true);
        }
        controller.toggleGroup();
      case 'freeze':
        controller.apply(
          StudioEditing.freezeFrame(
            controller.project,
            clip.id,
            controller.playheadMs.clamp(clip.startMs, clip.endMs - 1),
          ),
        );
      case 'mirror':
        controller.selectClip(clip.id);
        controller.setTransform(
          (transform) => transform.copyWith(
            flipHorizontal: !transform.flipHorizontal,
          ),
          live: false,
        );
      case 'reverse':
        controller.apply(
          StudioEditing.reverseClip(controller.project, clip.id),
        );
      case 'keyframe':
        controller.selectClip(clip.id);
        controller.seek(
          controller.playheadMs.clamp(clip.startMs, clip.endMs),
        );
        controller.addKeyframe(StudioKeyframes.opacity);
      case 'delete':
        controller.selectClip(clip.id);
        controller.deleteSelected();
    }
  }

  Widget _iconButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
  }) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(7),
          child: Icon(icon, size: 18, color: StudioPalette.muted),
        ),
      ),
    );
  }

  Widget _toggleChip({
    required String label,
    required IconData icon,
    required bool active,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        decoration: BoxDecoration(
          color: active
              ? StudioPalette.accent.withValues(alpha: 0.2)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: active ? StudioPalette.accent : StudioPalette.border,
          ),
        ),
        child: Row(
          children: [
            Icon(icon, size: 13, color: active ? StudioPalette.white : StudioPalette.muted),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(
                color: active ? StudioPalette.white : StudioPalette.muted,
                fontSize: 10.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _WaveformPainter extends CustomPainter {
  _WaveformPainter({required this.peaks});

  final List<double> peaks;

  @override
  void paint(Canvas canvas, Size size) {
    if (peaks.isEmpty) return;
    final paint = Paint()
      ..color = Colors.white.withValues(alpha: 0.5)
      ..strokeWidth = 1.4
      ..strokeCap = StrokeCap.round;
    final mid = size.height / 2 + 6;
    final step = size.width / peaks.length;
    for (var index = 0; index < peaks.length; index += 1) {
      final level = (peaks[index] * (size.height * 0.34)).clamp(1.0, size.height * 0.34);
      final x = index * step + step / 2;
      canvas.drawLine(Offset(x, mid - level), Offset(x, mid + level), paint);
    }
  }

  @override
  bool shouldRepaint(covariant _WaveformPainter oldDelegate) =>
      oldDelegate.peaks != peaks;
}
