import 'package:flutter/material.dart';
import 'package:yoked_in/studio/model/studio_project.dart';
import 'package:yoked_in/studio/project/studio_project_store.dart';
import 'package:yoked_in/studio/screens/studio_editor_screen.dart';
import 'package:yoked_in/studio/widgets/studio_ui.dart';
import 'package:yoked_in/theme/app_theme.dart';

/// Entry point for the editor: every project on this device, newest first.
class StudioDashboardScreen extends StatefulWidget {
  const StudioDashboardScreen({super.key});

  @override
  State<StudioDashboardScreen> createState() => _StudioDashboardScreenState();
}

class _StudioDashboardScreenState extends State<StudioDashboardScreen> {
  late final StudioProjectStore store;
  List<StudioProject> projects = const [];
  bool loading = true;
  String error = '';

  @override
  void initState() {
    super.initState();
    store = createStudioProjectStore();
    _load();
  }

  Future<void> _load() async {
    try {
      final loaded = await store.list();
      loaded.sort((a, b) {
        final left = a.updatedAt ?? a.createdAt;
        final right = b.updatedAt ?? b.createdAt;
        if (left == null || right == null) return 0;
        return right.compareTo(left);
      });
      if (!mounted) return;
      setState(() {
        projects = loaded;
        loading = false;
        error = '';
      });
    } catch (failure) {
      if (!mounted) return;
      setState(() {
        loading = false;
        error = 'Projects could not be read: $failure';
      });
    }
  }

  Future<void> _create() async {
    final project = await studioCreateProject(context);
    if (project == null) return;
    await store.save(project);
    if (!mounted) return;
    await _open(project);
  }

  Future<void> _open(StudioProject project) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => StudioEditorScreen(project: project),
      ),
    );
    await _load();
  }

  Future<void> _delete(StudioProject project) async {
    final confirmed = await studioConfirm(
      context,
      title: 'Delete “${project.name}”?',
      message:
          'The project file is removed from this device. Your original videos '
          'and pictures are not touched, but this edit and its export history '
          'cannot be recovered.',
      confirmLabel: 'Delete project',
      destructive: true,
    );
    if (!confirmed) return;
    await store.delete(project.id);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: StudioPalette.background,
      appBar: AppBar(
        backgroundColor: StudioPalette.background,
        elevation: 0,
        iconTheme:  IconThemeData(color: StudioPalette.text),
        title:  Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Creator Editor',
              style: TextStyle(
                color: StudioPalette.text,
                fontSize: 16,
                fontWeight: FontWeight.w700,
              ),
            ),
            Text(
              'Your own videos, edited on this device',
              style: TextStyle(
                color: StudioPalette.muted,
                fontSize: 10.5,
                fontWeight: FontWeight.w400,
              ),
            ),
          ],
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: StudioButton(
              label: 'New project',
              icon: Icons.add_rounded,
              tone: StudioButtonTone.accent,
              compact: true,
              onPressed: _create,
            ),
          ),
        ],
      ),
      body: loading
          ?  Center(
              child: CircularProgressIndicator(
                valueColor: AlwaysStoppedAnimation(StudioPalette.accent),
              ),
            )
          : RefreshIndicator(
              color: StudioPalette.accent,
              backgroundColor: StudioPalette.panel,
              onRefresh: _load,
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 30),
                children: [
                  if (error.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: StudioPanelCard(
                        colour: StudioPalette.hot.withValues(alpha: 0.14),
                        child: Text(
                          error,
                          style:  TextStyle(
                            color: StudioPalette.text,
                            fontSize: 12,
                            height: 1.45,
                          ),
                        ),
                      ),
                    ),
                  _hero(),
                  const SizedBox(height: 18),
                  if (projects.isEmpty)
                    _empty()
                  else ...[
                    const StudioSectionTitle('On this device'),
                    for (final project in projects) ...[
                      _projectCard(project),
                      const SizedBox(height: 10),
                    ],
                  ],
                ],
              ),
            ),
    );
  }

  Widget _hero() {
    return StudioPanelCard(
      colour: StudioPalette.card,
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                height: 38,
                width: 38,
                decoration: BoxDecoration(
                  color: StudioPalette.accent.withValues(alpha: 0.22),
                  borderRadius: BorderRadius.circular(11),
                ),
                child:  Icon(
                  Icons.movie_creation_outlined,
                  color: StudioPalette.accent,
                  size: 20,
                ),
              ),
              const SizedBox(width: 12),
               Expanded(
                child: Text(
                  'A full editor, not a template filler',
                  style: TextStyle(
                    color: StudioPalette.text,
                    fontSize: 14.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            'Multitrack timeline, transitions, keyframes, text, shapes, '
            'filters, chroma key, speed ramps, split screen, voiceovers, '
            'on-device scene detection and MP4 export.',
            style: TextStyle(
              color: StudioPalette.muted.withValues(alpha: 0.95),
              fontSize: 11.5,
              height: 1.5,
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
               Icon(Icons.lock_outline_rounded,
                  size: 13, color: StudioPalette.audio),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Projects and media stay local. No upload, no cloud render, '
                  'no paid service.',
                  style: TextStyle(
                    color: StudioPalette.audio.withValues(alpha: 0.9),
                    fontSize: 10.5,
                    height: 1.4,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _empty() {
    return StudioEmptyState(
      icon: Icons.video_library_outlined,
      title: 'No projects yet',
      message:
          'Start a project, add your videos and pictures, and export an MP4 '
          'without anything leaving this device.',
      action: StudioButton(
        label: 'Create your first project',
        icon: Icons.add_rounded,
        tone: StudioButtonTone.accent,
        onPressed: _create,
      ),
    );
  }

  Widget _projectCard(StudioProject project) {
    final updated = project.updatedAt ?? project.createdAt;
    final missing = project.missingAssets.length;

    return StudioPanelCard(
      padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            height: 54,
            width: 54,
            decoration: BoxDecoration(
              color: StudioPalette.cardRaised,
              borderRadius: BorderRadius.circular(11),
              border: Border.all(color: StudioPalette.border),
            ),
            child: Center(
              child: Text(
                '${project.width ~/ math(project.width, project.height)}:'
                '${project.height ~/ math(project.width, project.height)}',
                style:  TextStyle(
                  color: StudioPalette.muted,
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: () => _open(project),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      project.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style:  TextStyle(
                        color: StudioPalette.text,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${project.clipCount} clip${project.clipCount == 1 ? '' : 's'} · '
                      '${_duration(project.durationMs)} · '
                      '${project.width}×${project.height}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style:  TextStyle(
                        color: StudioPalette.muted,
                        fontSize: 10.5,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      [
                        if (updated != null) 'Edited ${_when(updated)}',
                        if (project.exports.isNotEmpty)
                          '${project.exports.length} export'
                              '${project.exports.length == 1 ? '' : 's'}',
                        if (missing > 0) '$missing missing',
                      ].join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: missing > 0
                            ? StudioPalette.hot
                            : StudioPalette.muted.withValues(alpha: 0.8),
                        fontSize: 10,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.delete_outline_rounded, size: 18),
            color: StudioPalette.muted,
            tooltip: 'Delete project',
            onPressed: () => _delete(project),
          ),
        ],
      ),
    );
  }

  static int math(int a, int b) {
    var x = a;
    var y = b;
    while (y != 0) {
      final t = y;
      y = x % y;
      x = t;
    }
    return x == 0 ? 1 : x;
  }

  static String _duration(int ms) {
    final totalSeconds = (ms / 1000).round();
    final minutes = totalSeconds ~/ 60;
    final seconds = totalSeconds % 60;
    return '$minutes:${seconds.toString().padLeft(2, '0')}';
  }

  static String _when(DateTime time) {
    final difference = DateTime.now().difference(time);
    if (difference.inMinutes < 1) return 'just now';
    if (difference.inHours < 1) return '${difference.inMinutes}m ago';
    if (difference.inDays < 1) return '${difference.inHours}h ago';
    if (difference.inDays == 1) return 'yesterday';
    if (difference.inDays < 7) return '${difference.inDays}d ago';
    return '${time.day}/${time.month}/${time.year}';
  }
}
