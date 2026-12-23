import 'dart:async';
import 'dart:ui' show FontFeature;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:yoked_in/studio/engine/studio_editing.dart';
import 'package:yoked_in/studio/model/studio_project.dart';
import 'package:yoked_in/studio/studio_editor_controller.dart';
import 'package:yoked_in/studio/widgets/studio_panels.dart';
import 'package:yoked_in/studio/widgets/studio_timeline_view.dart';
import 'package:yoked_in/studio/widgets/studio_ui.dart';
import 'package:yoked_in/theme/app_theme.dart';

/// The Studio editor: preview, transport, panel rail and multitrack timeline.
///
/// One layout serves a phone and a wide screen: the preview always keeps its
/// aspect ratio, the timeline keeps a fixed working height, and the panel rail
/// docks to the side when there is room and slides under the preview when there
/// is not.
class StudioEditorScreen extends StatefulWidget {
  const StudioEditorScreen({super.key, required this.project});

  final StudioProject project;

  @override
  State<StudioEditorScreen> createState() => _StudioEditorScreenState();
}

class _StudioEditorScreenState extends State<StudioEditorScreen> {
  late final StudioEditorController controller;

  @override
  void initState() {
    super.initState();
    controller = StudioEditorController(project: widget.project);
    unawaited(controller.refreshMissing());
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: StudioPalette.background,
      body: AnimatedBuilder(
        animation: controller,
        builder: (context, _) {
          final width = MediaQuery.sizeOf(context).width;
          final wide = width >= 1000;

          return SafeArea(
            child: Focus(
              autofocus: true,
              child: CallbackShortcuts(
                bindings: {
                  const SingleActivator(LogicalKeyboardKey.space):
                      controller.togglePlay,
                  const SingleActivator(LogicalKeyboardKey.keyZ, control: true):
                      controller.undo,
                  const SingleActivator(
                    LogicalKeyboardKey.keyZ,
                    control: true,
                    shift: true,
                  ): controller.redo,
                  const SingleActivator(LogicalKeyboardKey.keyE, control: true):
                      controller.startExport,
                  const SingleActivator(LogicalKeyboardKey.delete):
                      controller.deleteSelected,
                  const SingleActivator(LogicalKeyboardKey.keyS, control: true):
                      controller.splitAtPlayhead,
                },
                child: Column(
                  children: [
                    _topBar(context),
                    if (controller.exporting) _exportBanner(),
                    Expanded(
                      child: wide
                          ? Row(
                              children: [
                                Expanded(child: _previewArea()),
                                if (controller.panel != StudioPanel.none)
                                  SizedBox(
                                    width: 348,
                                    child: StudioPanelBody(
                                      controller: controller,
                                    ),
                                  ),
                              ],
                            )
                          : Column(
                              children: [
                                Expanded(child: _previewArea()),
                                if (controller.panel != StudioPanel.none)
                                  SizedBox(
                                    height: 286,
                                    child: StudioPanelBody(
                                      controller: controller,
                                    ),
                                  ),
                              ],
                            ),
                    ),
                    _panelStrip(),
                    SizedBox(
                      height: wide ? 258 : 224,
                      child: StudioTimelineView(controller: controller),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  // -------------------------------------------------------------------------
  // Top bar
  // -------------------------------------------------------------------------

  Widget _topBar(BuildContext context) {
    return Container(
      height: 54,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      decoration:  BoxDecoration(
        color: StudioPalette.panel,
        border: Border(bottom: BorderSide(color: StudioPalette.border)),
      ),
      child: Row(
        children: [
          IconButton(
            icon: const Icon(Icons.arrow_back_rounded, size: 20),
            color: StudioPalette.text,
            tooltip: 'Back to projects',
            onPressed: () async {
              await controller.saveNow();
              if (!context.mounted) return;
              Navigator.of(context).maybePop();
            },
          ),
          Expanded(
            child: InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () async {
                final name = await studioPrompt(
                  context,
                  title: 'Project name',
                  initial: controller.project.name,
                );
                if (name == null) return;
                controller.renameProject(name);
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      controller.project.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style:  TextStyle(
                        color: StudioPalette.text,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      '${controller.savedLabel} · ${controller.project.width}×'
                      '${controller.project.height} · ${controller.project.fps} fps',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style:  TextStyle(
                        color: StudioPalette.muted,
                        fontSize: 10,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.undo_rounded, size: 19),
            color:
                controller.canUndo ? StudioPalette.text : StudioPalette.muted,
            tooltip: 'Undo',
            onPressed: controller.canUndo ? controller.undo : null,
          ),
          IconButton(
            icon: const Icon(Icons.redo_rounded, size: 19),
            color:
                controller.canRedo ? StudioPalette.text : StudioPalette.muted,
            tooltip: 'Redo',
            onPressed: controller.canRedo ? controller.redo : null,
          ),
          const SizedBox(width: 2),
          IconButton(
            icon: const Icon(Icons.grid_view_rounded, size: 18),
            color: StudioPalette.text,
            tooltip: 'Projects',
            onPressed: () => controller.setPanel(StudioPanel.project),
          ),
          const SizedBox(width: 4),
          Padding(
            padding: const EdgeInsets.only(right: 6),
            child: StudioButton(
              label: controller.exporting ? 'Exporting' : 'Export',
              icon: Icons.ios_share_outlined,
              tone: StudioButtonTone.accent,
              compact: true,
              onPressed: () => controller.setPanel(StudioPanel.export),
            ),
          ),
        ],
      ),
    );
  }

  Widget _exportBanner() {
    final progress = controller.exportProgress;
    return Container(
      color: StudioPalette.accent.withValues(alpha: 0.14),
      padding: const EdgeInsets.fromLTRB(14, 6, 14, 8),
      child: Row(
        children: [
           SizedBox(
            height: 13,
            width: 13,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              valueColor: AlwaysStoppedAnimation(StudioPalette.accent),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              '${progress?.phase.label ?? 'Exporting'} · '
              '${((progress?.fraction ?? 0) * 100).round()}%',
              style:  TextStyle(
                color: StudioPalette.text,
                fontSize: 11.5,
              ),
            ),
          ),
          InkWell(
            onTap: controller.cancelExport,
            child:  Text(
              'Cancel',
              style: TextStyle(
                color: StudioPalette.hot,
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }

  // -------------------------------------------------------------------------
  // Preview and transport
  // -------------------------------------------------------------------------

  Widget _previewArea() {
    final frame = controller.previewFrame;
    final ratio = controller.project.aspectRatio;

    return Container(
      color: Colors.black,
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 0),
      child: Column(
        children: [
          Expanded(
            child: Center(
              child: AspectRatio(
                aspectRatio: ratio <= 0 ? 16 / 9 : ratio,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color:
                        _backgroundColour(controller.project.backgroundColor),
                    border: Border.all(color: StudioPalette.border),
                  ),
                  child: frame == null
                      ?  Center(
                          child: Padding(
                            padding: EdgeInsets.all(18),
                            child: Text(
                              'The first frame appears here.\n'
                              'Import a clip and it will be drawn exactly as it '
                              'will be exported.',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: StudioPalette.muted,
                                fontSize: 12,
                                height: 1.5,
                              ),
                            ),
                          ),
                        )
                      : RawImage(
                          image: frame,
                          fit: BoxFit.contain,
                          filterQuality: FilterQuality.medium,
                        ),
                ),
              ),
            ),
          ),
          _transport(),
          _statusLine(),
        ],
      ),
    );
  }

  Color _backgroundColour(int value) {
    if (value == 0xFF000000) return Colors.black;
    return Color(value);
  }

  Widget _transport() {
    final playing = controller.playing;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          _transportButton(
            Icons.skip_previous_rounded,
            'Start',
            () => controller.seek(0),
          ),
          _transportButton(
            Icons.replay_10_rounded,
            'Back 10s',
            () => controller.seek(controller.playheadMs - 10000),
          ),
          const SizedBox(width: 4),
          Material(
            color: StudioPalette.accent,
            shape: const CircleBorder(),
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: controller.togglePlay,
              child: SizedBox(
                height: 42,
                width: 42,
                child: Icon(
                  playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                  color: Colors.white,
                  size: 24,
                ),
              ),
            ),
          ),
          const SizedBox(width: 4),
          _transportButton(
            Icons.forward_10_rounded,
            'Forward 10s',
            () => controller.seek(controller.playheadMs + 10000),
          ),
          _transportButton(
            Icons.skip_next_rounded,
            'End',
            () => controller.seek(controller.durationMs),
          ),
          const SizedBox(width: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
            decoration: BoxDecoration(
              color: StudioPalette.card,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: StudioPalette.border),
            ),
            child: Text(
              '${controller.playheadLabel} / ${controller.durationLabel}',
              style:  TextStyle(
                color: StudioPalette.text,
                fontSize: 11,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
          ),
          const SizedBox(width: 10),
          IconButton(
            icon: const Icon(Icons.content_cut_rounded, size: 17),
            color: StudioPalette.text,
            tooltip: 'Split at playhead',
            onPressed: controller.splitAtPlayhead,
          ),
        ],
      ),
    );
  }

  Widget _transportButton(IconData icon, String tooltip, VoidCallback onTap) {
    return IconButton(
      icon: Icon(icon, size: 19),
      color: StudioPalette.text,
      tooltip: tooltip,
      onPressed: onTap,
    );
  }

  Widget _statusLine() {
    final message = controller.lastError.isNotEmpty
        ? controller.lastError
        : controller.statusMessage.isNotEmpty
            ? controller.statusMessage
            : controller.project.missingAssets.isNotEmpty
                ? '${controller.project.missingAssets.length} media file'
                    '${controller.project.missingAssets.length == 1 ? '' : 's'} '
                    'need relinking — open Media.'
                : '';
    if (message.isEmpty) return const SizedBox(height: 4);
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Text(
        message,
        maxLines: 2,
        textAlign: TextAlign.center,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: controller.lastError.isEmpty
              ? StudioPalette.muted
              : StudioPalette.hot,
          fontSize: 10.5,
        ),
      ),
    );
  }

  // -------------------------------------------------------------------------
  // Panel rail
  // -------------------------------------------------------------------------

  Widget _panelStrip() {
    const panels = <(StudioPanel, String, IconData)>[
      (StudioPanel.media, 'Media', Icons.perm_media_outlined),
      (StudioPanel.effects, 'Effects', Icons.auto_fix_high_outlined),
      (StudioPanel.transitions, 'Transitions', Icons.swap_horiz_rounded),
      (StudioPanel.text, 'Text', Icons.title_rounded),
      (StudioPanel.audio, 'Audio', Icons.graphic_eq_rounded),
      (StudioPanel.animation, 'Animation', Icons.animation_rounded),
      (StudioPanel.tools, 'Tools', Icons.handyman_outlined),
      (StudioPanel.ai, 'AI', Icons.auto_awesome_outlined),
      (StudioPanel.templates, 'Templates', Icons.dashboard_customize_outlined),
      (StudioPanel.project, 'Project', Icons.tune_rounded),
      (StudioPanel.export, 'Export', Icons.ios_share_outlined),
    ];

    return Container(
      height: 48,
      decoration:  BoxDecoration(
        color: StudioPalette.panel,
        border: Border(top: BorderSide(color: StudioPalette.border)),
      ),
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        itemCount: panels.length,
        separatorBuilder: (_, __) => const SizedBox(width: 6),
        itemBuilder: (context, index) {
          final (panel, label, icon) = panels[index];
          return StudioButton(
            label: label,
            icon: icon,
            compact: true,
            active: controller.panel == panel,
            onPressed: () => controller.setPanel(panel),
          );
        },
      ),
    );
  }
}

/// Shared project creation dialog: picks a canvas before the editor opens.
Future<StudioProject?> studioCreateProject(BuildContext context) async {
  final name = await studioPrompt(
    context,
    title: 'New Studio project',
    hint: 'Name this edit',
    initial: 'Untitled project',
  );
  if (name == null) return null;

  if (!context.mounted) return null;

  // The naming dialog has popped, but its route is still deactivating and the
  // keyboard is still animating closed. Pushing the canvas sheet in the same
  // frame made Android assert with `_dependents.isEmpty`; yielding one frame
  // lets the old route and its text field finish first.
  await WidgetsBinding.instance.endOfFrame;
  if (!context.mounted) return null;

  final format = await showModalBottomSheet<(int, int, int)>(
    context: context,
    // The canvas list is five rows tall; on a short phone the default sheet
    // height (9/16 of the screen) clips it. Scrolling from a taller sheet keeps
    // every option reachable and removes the RenderFlex overflow.
    isScrollControlled: true,
    backgroundColor: StudioPalette.panel,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (sheetContext) {
      const options = <(String, String, int, int, int)>[
        ('Landscape', 'YouTube, films, desktop', 1920, 1080, 30),
        ('Vertical', 'Shorts, Reels, TikTok', 1080, 1920, 30),
        ('Square', 'Feed posts', 1080, 1080, 30),
        ('Portrait 4:5', 'Instagram portrait', 1080, 1350, 30),
        ('4K landscape', 'Large screens, 24 fps', 3840, 2160, 24),
      ];
      return SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.85,
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                 Padding(
                  padding: EdgeInsets.fromLTRB(20, 18, 20, 6),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      'Canvas',
                      style: TextStyle(
                        color: StudioPalette.text,
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
                for (final option in options)
                  ListTile(
                    leading:  Icon(
                      Icons.aspect_ratio_rounded,
                      color: StudioPalette.accent,
                    ),
                    title: Text(
                      '${option.$1} · ${option.$3}×${option.$4}',
                      style:  TextStyle(
                        color: StudioPalette.text,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    subtitle: Text(
                      '${option.$2} · ${option.$5} fps',
                      style:  TextStyle(
                        color: StudioPalette.muted,
                        fontSize: 11,
                      ),
                    ),
                    onTap: () => Navigator.pop(
                      sheetContext,
                      (option.$3, option.$4, option.$5),
                    ),
                  ),
                const SizedBox(height: 8),
              ],
            ),
          ),
        ),
      );
    },
  );

  if (format == null) return null;
  return StudioEditing.newProject(
    name: name,
    width: format.$1,
    height: format.$2,
    fps: format.$3,
  );
}
