import 'package:flutter/material.dart';
import 'package:yoked_in/ai/movies/services/render_service_config.dart';
import 'package:yoked_in/studio/engine/studio_editing.dart';
import 'package:yoked_in/studio/model/studio_asset.dart';
import 'package:yoked_in/studio/model/studio_catalog.dart';
import 'package:yoked_in/studio/model/studio_project.dart';
import 'package:yoked_in/studio/studio_editor_controller.dart';
import 'package:yoked_in/studio/widgets/studio_ui.dart';

/// The editing rail: one scrollable panel per creative category.
///
/// Each panel edits the selected clip through the controller, so every control
/// here is an ordinary project edit and therefore undoable, autosaved and
/// identical in the preview and in the exported file.
class StudioPanelBody extends StatelessWidget {
  const StudioPanelBody({super.key, required this.controller});

  final StudioEditorController controller;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final panel = controller.panel;
        if (panel == StudioPanel.none) return const SizedBox.shrink();
        return Container(
          decoration: BoxDecoration(
            color: StudioPalette.panel,
            border: Border(left: BorderSide(color: StudioPalette.border)),
          ),
          child: Column(
            children: [
              _header(context, panel),
              Expanded(child: _body(context, panel)),
            ],
          ),
        );
      },
    );
  }

  Widget _header(BuildContext context, StudioPanel panel) {
    final meta = _panelMeta(panel);
    return Container(
      height: 46,
      padding: const EdgeInsets.only(left: 14, right: 6),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: StudioPalette.border)),
      ),
      child: Row(
        children: [
          Icon(meta.$2, size: 17, color: StudioPalette.accent),
          const SizedBox(width: 9),
          Expanded(
            child: Text(
              meta.$1,
              style: TextStyle(
                color: StudioPalette.text,
                fontSize: 13,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.30,
              ),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.close, size: 18),
            color: StudioPalette.muted,
            splashRadius: 18,
            tooltip: 'Close panel',
            onPressed: () => controller.setPanel(panel),
          ),
        ],
      ),
    );
  }

  Widget _body(BuildContext context, StudioPanel panel) {
    final Widget child = switch (panel) {
      StudioPanel.media => _MediaPanel(controller: controller),
      StudioPanel.effects => _EffectsPanel(controller: controller),
      StudioPanel.transitions => _TransitionsPanel(controller: controller),
      StudioPanel.text => _TextPanel(controller: controller),
      StudioPanel.audio => _AudioPanel(controller: controller),
      StudioPanel.animation => _AnimationPanel(controller: controller),
      StudioPanel.tools => _ToolsPanel(controller: controller),
      StudioPanel.ai => _AiPanel(controller: controller),
      StudioPanel.templates => _TemplatesPanel(controller: controller),
      StudioPanel.project => _ProjectPanel(controller: controller),
      StudioPanel.export => _ExportPanel(controller: controller),
      StudioPanel.none => const SizedBox.shrink(),
    };

    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 22),
      children: [child],
    );
  }

  (String, IconData) _panelMeta(StudioPanel panel) {
    return switch (panel) {
      StudioPanel.media => ('Media', Icons.perm_media_outlined),
      StudioPanel.effects => (
          'Filters & effects',
          Icons.auto_fix_high_outlined
        ),
      StudioPanel.transitions => ('Transitions', Icons.swap_horiz_rounded),
      StudioPanel.text => ('Text & titles', Icons.title_rounded),
      StudioPanel.audio => ('Audio', Icons.graphic_eq_rounded),
      StudioPanel.animation => ('Animation', Icons.animation_rounded),
      StudioPanel.tools => ('Tools', Icons.handyman_outlined),
      StudioPanel.ai => ('On-device AI', Icons.auto_awesome_outlined),
      StudioPanel.templates => (
          'Templates',
          Icons.dashboard_customize_outlined
        ),
      StudioPanel.project => ('Project', Icons.tune_rounded),
      StudioPanel.export => ('Export', Icons.ios_share_outlined),
      StudioPanel.none => ('Studio', Icons.movie_outlined),
    };
  }
}

// ---------------------------------------------------------------------------
// Shared pieces
// ---------------------------------------------------------------------------

Widget _hint(String text) => Padding(
      padding: const EdgeInsets.only(top: 2, bottom: 12),
      child: Text(
        text,
        style: TextStyle(
          color: StudioPalette.muted,
          fontSize: 11,
          height: 1.45,
        ),
      ),
    );

Widget _chip(String label, bool active, VoidCallback onTap, {IconData? icon}) {
  return Padding(
    padding: const EdgeInsets.only(right: 6, bottom: 6),
    child: StudioButton(
      label: label,
      icon: icon,
      active: active,
      compact: true,
      onPressed: onTap,
    ),
  );
}

Widget _chips(List<Widget> children) => Wrap(children: children);

Widget _needClip(
    Widget Function(StudioClip clip) builder, StudioEditorController controller,
    {String message = 'Select a clip on the timeline to edit it.'}) {
  final clip = controller.activeClip;
  if (clip == null) {
    return StudioEmptyState(
      icon: Icons.touch_app_outlined,
      title: 'Nothing selected',
      message: message,
    );
  }
  return builder(clip);
}

const List<int> _swatches = [
  0xFFFFFFFF,
  0xFF000000,
  0xFFFF3B6B,
  0xFF7C5CFF,
  0xFF4C7DFF,
  0xFF22B8A6,
  0xFF3DDC97,
  0xFFFF9F43,
  0xFFFFE066,
  0xFFB06CFF,
];

Widget _colourPicker(int value, ValueChanged<int> onPick) {
  return Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final colour in _swatches)
          StudioSwatch(
            colour: Color(colour),
            selected: colour == value,
            onTap: () => onPick(colour),
          ),
      ],
    ),
  );
}

String _bytes(int value) {
  if (value <= 0) return '0 MB';
  final mb = value / (1024 * 1024);
  if (mb >= 1024) return '${(mb / 1024).toStringAsFixed(1)} GB';
  return '${mb.toStringAsFixed(mb < 10 ? 1 : 0)} MB';
}

// ---------------------------------------------------------------------------
// Media
// ---------------------------------------------------------------------------

class _MediaPanel extends StatelessWidget {
  const _MediaPanel({required this.controller});

  final StudioEditorController controller;

  @override
  Widget build(BuildContext context) {
    final assets = controller.assets;
    final missing = controller.project.missingAssets;
    final sounds = StudioCatalog.sounds;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: StudioButton(
                label: 'Videos & pictures',
                icon: Icons.add_photo_alternate_outlined,
                tone: StudioButtonTone.accent,
                onPressed: controller.importVisuals,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: StudioButton(
                label: 'Audio',
                icon: Icons.library_music_outlined,
                onPressed: controller.importAudio,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: StudioButton(
                label: controller.recording ? 'Stop' : 'Voiceover',
                icon: controller.recording
                    ? Icons.stop_circle_outlined
                    : Icons.mic_none,
                active: controller.recording,
                onPressed: controller.canRecordVoiceover || controller.recording
                    ? controller.toggleVoiceover
                    : null,
              ),
            ),
          ],
        ),
        _hint(
          'Files stay on this device. Studio copies a picked file into the '
          'app’s own folder so the project keeps working after the picker’s '
          'cache is cleared. Nothing is uploaded.',
        ),
        if (missing.isNotEmpty) ...[
          StudioPanelCard(
            colour: StudioPalette.hot.withValues(alpha: 0.12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${missing.length} file${missing.length == 1 ? '' : 's'} missing',
                  style: TextStyle(
                    color: StudioPalette.text,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'The edit is kept. Relink the file to see it again.',
                  style: TextStyle(color: StudioPalette.muted, fontSize: 11),
                ),
                const SizedBox(height: 10),
                StudioButton(
                  label: 'Relink files',
                  icon: Icons.link_rounded,
                  compact: true,
                  onPressed: controller.relinkMissing,
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
        ],
        const StudioSectionTitle('Your media'),
        if (assets.isEmpty)
          StudioPanelCard(
            child: Column(
              children: [
                Icon(Icons.perm_media_outlined,
                    color: StudioPalette.muted, size: 26),
                const SizedBox(height: 8),
                Text(
                  'Nothing imported yet',
                  style: TextStyle(
                    color: StudioPalette.text,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Tap a media tile to add it at the playhead.',
                  style: TextStyle(
                    color: StudioPalette.muted.withValues(alpha: 0.9),
                    fontSize: 11,
                  ),
                ),
              ],
            ),
          )
        else
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final asset in assets)
                _assetTile(asset, () => controller.addAssets([asset])),
            ],
          ),
        const SizedBox(height: 16),
        const StudioSectionTitle('Generated library'),
        _hint(
          'Music and sound effects are synthesised on this device from code, '
          'so there is no third-party track and no licence to clear.',
        ),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final sound in sounds)
              SizedBox(
                width: 136,
                child: StudioPanelCard(
                  padding: const EdgeInsets.all(10),
                  child: InkWell(
                    onTap: () => controller.addLibrarySound(sound),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          sound.isMusic
                              ? Icons.music_note_rounded
                              : Icons.bolt_rounded,
                          size: 16,
                          color: StudioPalette.audio,
                        ),
                        const SizedBox(height: 6),
                        Text(
                          sound.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: StudioPalette.text,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          sound.isMusic
                              ? '${sound.bpm} BPM'
                              : sound.description,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: StudioPalette.muted,
                            fontSize: 10,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }

  Widget _assetTile(StudioAsset asset, VoidCallback onTap) {
    final icon = switch (asset.kind) {
      StudioAssetKind.video => Icons.videocam_outlined,
      StudioAssetKind.image => Icons.image_outlined,
      StudioAssetKind.audio => Icons.audiotrack_rounded,
    };
    final Widget tile = SizedBox(
      width: 136,
      child: StudioPanelCard(
        padding: const EdgeInsets.all(10),
        child: InkWell(
          onTap: onTap,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    icon,
                    size: 16,
                    color: asset.missing
                        ? StudioPalette.hot
                        : StudioPalette.accent,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      asset.kind.label,
                      style: TextStyle(
                        color: StudioPalette.muted,
                        fontSize: 9.5,
                        letterSpacing: 0.6,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                asset.name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: asset.missing ? StudioPalette.hot : StudioPalette.text,
                  fontSize: 11.5,
                  height: 1.2,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                asset.missing
                    ? 'Missing file'
                    : asset.kind == StudioAssetKind.image
                        ? '${asset.width}×${asset.height}'
                        : controller.timeLabel(asset.durationMs),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: StudioPalette.muted,
                  fontSize: 10,
                ),
              ),
            ],
          ),
        ),
      ),
    );

    // A tile can be dragged onto a specific timeline lane, which is how a
    // video gets onto the Overlay track above a photo for chroma key or
    // picture-in-picture. Tapping still adds it at the playhead.
    return Draggable<StudioAsset>(
      data: asset,
      dragAnchorStrategy: pointerDragAnchorStrategy,
      feedback: Material(
        color: Colors.transparent,
        child: SizedBox(
          width: 136,
          child: Opacity(opacity: 0.92, child: tile),
        ),
      ),
      childWhenDragging: Opacity(opacity: 0.35, child: tile),
      child: tile,
    );
  }
}

// ---------------------------------------------------------------------------
// Filters & effects
// ---------------------------------------------------------------------------

const List<StudioEffectType> _effects = [
  StudioEffectType.blur,
  StudioEffectType.motionBlur,
  StudioEffectType.glow,
  StudioEffectType.vignette,
  StudioEffectType.grain,
  StudioEffectType.glitch,
  StudioEffectType.distortion,
  StudioEffectType.chromatic,
  StudioEffectType.sharpen,
  StudioEffectType.denoise,
  StudioEffectType.chromaKey,
  StudioEffectType.backgroundRemoval,
  StudioEffectType.relight,
  StudioEffectType.portraitEnhance,
  StudioEffectType.faceSmooth,
];

class _EffectsPanel extends StatelessWidget {
  const _EffectsPanel({required this.controller});

  final StudioEditorController controller;

  @override
  Widget build(BuildContext context) {
    return _needClip((clip) {
      final grade = clip.grade;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 8),
          const StudioSectionTitle('Looks'),
          _chips([
            for (final filter in StudioCatalog.filters)
              _chip(
                  filter.name,
                  filter.grade.lut == grade.lut && filter.id != 'none',
                  () => controller.applyFilter(filter)),
          ]),
          const StudioSectionTitle('Colour'),
          _GradeControls(controller: controller, grade: grade),
          const SizedBox(height: 8),
          const StudioSectionTitle('Masks'),
          _chips([
            for (final mask in StudioMaskType.values)
              _chip(mask.label, clip.mask.type == mask,
                  () => controller.setMask(mask)),
          ]),
          const StudioSectionTitle('Effects'),
          _hint(
            'Blur, grain and glow are painted by the same canvas renderer that '
            'exports the file. Chroma key and background removal compare '
            'pixels on device; they work best on a plain, evenly lit backdrop.',
          ),
          for (final type in _effects) _effectRow(clip, type),
        ],
      );
    }, controller);
  }

  Widget _effectRow(StudioClip clip, StudioEffectType type) {
    final effect = clip.effects
        .where((item) => item.type == type)
        .cast<StudioEffect?>()
        .firstWhere((item) => true, orElse: () => null);
    final enabled = effect?.enabled ?? false;

    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: StudioPanelCard(
        padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
        child: Column(
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    type.label,
                    style: TextStyle(
                      color: StudioPalette.text,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                Switch(
                  value: enabled,
                  activeThumbColor: StudioPalette.white,
                  activeTrackColor: StudioPalette.accent,
                  onChanged: (_) => controller.toggleEffect(type),
                ),
              ],
            ),
            if (enabled && effect != null) ...[
              StudioSliderRow(
                label: 'Amount',
                value: effect.amount,
                onChanged: (value) => controller.setEffectAmount(type, value),
                onChangeEnd: controller.commitLive,
                format: (value) => '${(value * 100).round()}%',
              ),
              if (type == StudioEffectType.chromaKey ||
                  type == StudioEffectType.backgroundRemoval) ...[
                const SizedBox(height: 4),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'Key colour',
                    style: TextStyle(
                      color: StudioPalette.muted.withValues(alpha: 0.9),
                      fontSize: 10.5,
                    ),
                  ),
                ),
                _colourPicker(effect.color, (colour) {
                  controller.setEffectColour(effect, colour);
                }),
                StudioSliderRow(
                  label: 'Tolerance',
                  value: effect.tolerance,
                  onChanged: (value) => controller.updateSelected(
                    (item) => item.copyWith(
                      effects: [
                        for (final existing in item.effects)
                          if (existing.type == type)
                            existing.copyWith(tolerance: value)
                          else
                            existing,
                      ],
                    ),
                    live: true,
                  ),
                  onChangeEnd: controller.commitLive,
                  format: (value) => '${(value * 100).round()}%',
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }
}

class _GradeControls extends StatelessWidget {
  const _GradeControls({required this.controller, required this.grade});

  final StudioEditorController controller;
  final StudioColorGrade grade;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        StudioSliderRow(
          label: 'Brightness',
          value: grade.brightness,
          min: -1,
          max: 1,
          onChanged: (value) =>
              controller.setGrade((g) => g.copyWith(brightness: value)),
          onChangeEnd: controller.commitLive,
        ),
        StudioSliderRow(
          label: 'Contrast',
          value: grade.contrast,
          min: -1,
          max: 1,
          onChanged: (value) =>
              controller.setGrade((g) => g.copyWith(contrast: value)),
          onChangeEnd: controller.commitLive,
        ),
        StudioSliderRow(
          label: 'Saturation',
          value: grade.saturation,
          min: -1,
          max: 1,
          onChanged: (value) =>
              controller.setGrade((g) => g.copyWith(saturation: value)),
          onChangeEnd: controller.commitLive,
        ),
        StudioSliderRow(
          label: 'Exposure',
          value: grade.exposure,
          min: -1,
          max: 1,
          onChanged: (value) =>
              controller.setGrade((g) => g.copyWith(exposure: value)),
          onChangeEnd: controller.commitLive,
        ),
        StudioSliderRow(
          label: 'Temperature',
          value: grade.temperature,
          min: -1,
          max: 1,
          onChanged: (value) =>
              controller.setGrade((g) => g.copyWith(temperature: value)),
          onChangeEnd: controller.commitLive,
        ),
        StudioSliderRow(
          label: 'Tint',
          value: grade.tint,
          min: -1,
          max: 1,
          onChanged: (value) =>
              controller.setGrade((g) => g.copyWith(tint: value)),
          onChangeEnd: controller.commitLive,
        ),
        StudioSliderRow(
          label: 'Highlights',
          value: grade.highlights,
          min: -1,
          max: 1,
          onChanged: (value) =>
              controller.setGrade((g) => g.copyWith(highlights: value)),
          onChangeEnd: controller.commitLive,
        ),
        StudioSliderRow(
          label: 'Shadows',
          value: grade.shadows,
          min: -1,
          max: 1,
          onChanged: (value) =>
              controller.setGrade((g) => g.copyWith(shadows: value)),
          onChangeEnd: controller.commitLive,
        ),
        StudioSliderRow(
          label: 'Fade',
          value: grade.fade,
          onChanged: (value) =>
              controller.setGrade((g) => g.copyWith(fade: value)),
          onChangeEnd: controller.commitLive,
        ),
        Padding(
          padding: const EdgeInsets.only(top: 4, bottom: 8),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  'Look-up table',
                  style: TextStyle(
                    color: StudioPalette.text,
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              DropdownButtonHideUnderline(
                child: DropdownButton<StudioLut>(
                  value: grade.lut,
                  dropdownColor: StudioPalette.cardRaised,
                  style: TextStyle(
                    color: StudioPalette.text,
                    fontSize: 12,
                  ),
                  items: [
                    for (final lut in StudioLut.values)
                      DropdownMenuItem(value: lut, child: Text(lut.label)),
                  ],
                  onChanged: (value) {
                    if (value == null) return;
                    controller.setGrade((g) => g.copyWith(lut: value),
                        live: false);
                  },
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Transitions
// ---------------------------------------------------------------------------

class _TransitionsPanel extends StatelessWidget {
  const _TransitionsPanel({required this.controller});

  final StudioEditorController controller;

  @override
  Widget build(BuildContext context) {
    return _needClip((clip) {
      final transition = clip.transitionIn;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 8),
          const StudioSectionTitle('Incoming transition'),
          _hint(
            'A transition belongs to the clip that follows it, so trimming or '
            'moving the clip keeps the effect attached to the right shot.',
          ),
          _chips([
            for (final type in StudioTransitionType.values)
              _chip(type.label, transition.type == type,
                  () => controller.setTransition(type)),
          ]),
          if (!transition.type.isCut) ...[
            const SizedBox(height: 6),
            StudioSliderRow(
              label: 'Duration',
              value: transition.durationMs.toDouble(),
              min: 60,
              max: 2000,
              onChanged: (value) =>
                  controller.setTransitionDuration(value.round()),
              onChangeEnd: controller.commitLive,
              format: (value) => '${(value / 1000).toStringAsFixed(2)} s',
            ),
          ],
          const SizedBox(height: 6),
          StudioPanelCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'How transitions render',
                  style: TextStyle(
                    color: StudioPalette.text,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  'The renderer blends the outgoing clip with this one for the '
                  'duration above, capped at a third of the clip so a short cut '
                  'never turns into a smear. The preview you see is the frame '
                  'that gets encoded.',
                  style: TextStyle(
                    color: StudioPalette.muted.withValues(alpha: 0.95),
                    fontSize: 11,
                    height: 1.45,
                  ),
                ),
              ],
            ),
          ),
        ],
      );
    }, controller, message: 'Select a clip to give it a transition.');
  }
}

// ---------------------------------------------------------------------------
// Text
// ---------------------------------------------------------------------------

class _TextPanel extends StatelessWidget {
  const _TextPanel({required this.controller});

  final StudioEditorController controller;

  @override
  Widget build(BuildContext context) {
    final clip = controller.activeClip;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 8),
        StudioButton(
          label: 'Add a text clip',
          icon: Icons.add_rounded,
          tone: StudioButtonTone.accent,
          onPressed: () => controller.addText(),
        ),
        const SizedBox(height: 12),
        const StudioSectionTitle('Presets'),
        _chips([
          for (final preset in StudioCatalog.textPresets)
            _chip(preset.name, false, () {
              controller.addText(text: preset.text);
              controller.updateSelected(
                (item) => item.copyWith(
                  name: preset.text,
                  text: preset.spec,
                  transform: item.transform.copyWith(y: preset.y),
                ),
              );
            }),
        ]),
        if (clip == null || clip.kind != StudioClipKind.text)
          _hint('Select a text clip to change its wording, font and animation.')
        else
          _TextControls(controller: controller, clip: clip),
      ],
    );
  }
}

class _TextControls extends StatelessWidget {
  const _TextControls({required this.controller, required this.clip});

  final StudioEditorController controller;
  final StudioClip clip;

  @override
  Widget build(BuildContext context) {
    final spec = clip.text;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const StudioSectionTitle('Content'),
        StudioPanelCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                spec.displayText,
                style: TextStyle(
                  color: StudioPalette.text,
                  fontSize: 13,
                  height: 1.3,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 8),
              StudioButton(
                label: 'Edit wording',
                icon: Icons.edit_outlined,
                compact: true,
                onPressed: () async {
                  final result = await studioPrompt(
                    context,
                    title: 'Text',
                    initial: spec.text,
                    multiline: true,
                    hint: 'Type the words to show on screen',
                  );
                  if (result == null) return;
                  controller.setText((text) => text.copyWith(text: result));
                  controller.updateClip(
                    clip.id,
                    (item) => item.copyWith(name: result),
                  );
                },
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        const StudioSectionTitle('Style'),
        StudioPanelCard(
          child: Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: DropdownButtonHideUnderline(
                      child: DropdownButton<String>(
                        value: spec.fontFamily,
                        isExpanded: true,
                        dropdownColor: StudioPalette.cardRaised,
                        style: TextStyle(
                          color: StudioPalette.text,
                          fontSize: 12,
                        ),
                        items: [
                          for (final font in StudioCatalog.fonts)
                            DropdownMenuItem(
                              value: font,
                              child: Text(StudioCatalog.fontLabel(font)),
                            ),
                        ],
                        onChanged: (value) {
                          if (value == null) return;
                          controller.setText(
                            (text) => text.copyWith(fontFamily: value),
                            live: false,
                          );
                        },
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  for (final align in const ['left', 'center', 'right'])
                    Padding(
                      padding: const EdgeInsets.only(left: 4),
                      child: StudioButton(
                        label: '',
                        icon: align == 'left'
                            ? Icons.format_align_left
                            : align == 'center'
                                ? Icons.format_align_center
                                : Icons.format_align_right,
                        compact: true,
                        active: spec.align == align,
                        onPressed: () => controller.setText(
                          (text) => text.copyWith(align: align),
                          live: false,
                        ),
                      ),
                    ),
                ],
              ),
              StudioSliderRow(
                label: 'Size',
                value: spec.fontSize,
                min: 8,
                max: 220,
                onChanged: (value) => controller
                    .setText((text) => text.copyWith(fontSize: value)),
                onChangeEnd: controller.commitLive,
                format: (value) => value.round().toString(),
              ),
              StudioSliderRow(
                label: 'Letter spacing',
                value: spec.letterSpacing,
                min: -4,
                max: 24,
                onChanged: (value) => controller
                    .setText((text) => text.copyWith(letterSpacing: value)),
                onChangeEnd: controller.commitLive,
                format: (value) => value.toStringAsFixed(1),
              ),
              StudioSliderRow(
                label: 'Line height',
                value: spec.lineHeight,
                min: 0.7,
                max: 2.2,
                onChanged: (value) => controller
                    .setText((text) => text.copyWith(lineHeight: value)),
                onChangeEnd: controller.commitLive,
              ),
              StudioSliderRow(
                label: 'Outline',
                value: spec.outlineWidth,
                min: 0,
                max: 12,
                onChanged: (value) => controller
                    .setText((text) => text.copyWith(outlineWidth: value)),
                onChangeEnd: controller.commitLive,
                format: (value) => value.toStringAsFixed(1),
              ),
              StudioToggleRow(
                label: 'Bold',
                value: spec.bold,
                onChanged: (value) => controller.setText(
                  (text) => text.copyWith(bold: value),
                  live: false,
                ),
              ),
              StudioToggleRow(
                label: 'Italic',
                value: spec.italic,
                onChanged: (value) => controller.setText(
                  (text) => text.copyWith(italic: value),
                  live: false,
                ),
              ),
              StudioToggleRow(
                label: 'Underline',
                value: spec.underline,
                onChanged: (value) => controller.setText(
                  (text) => text.copyWith(underline: value),
                  live: false,
                ),
              ),
              StudioToggleRow(
                label: 'Uppercase',
                value: spec.uppercase,
                onChanged: (value) => controller.setText(
                  (text) => text.copyWith(uppercase: value),
                  live: false,
                ),
              ),
              StudioToggleRow(
                label: 'Drop shadow',
                value: spec.shadow,
                onChanged: (value) => controller.setText(
                  (text) => text.copyWith(shadow: value),
                  live: false,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        const StudioSectionTitle('Colour'),
        _colourPicker(
            spec.color,
            (value) => controller.setText((text) => text.copyWith(color: value),
                live: false)),
        const StudioSectionTitle('Background'),
        _colourPicker(
          spec.background,
          (value) => controller.setText(
            (text) => text.copyWith(background: value),
            live: false,
          ),
        ),
        const SizedBox(height: 4),
        StudioButton(
          label: 'No background',
          icon: Icons.format_color_reset_outlined,
          compact: true,
          onPressed: () => controller.setText(
            (text) => text.copyWith(background: 0x00000000),
            live: false,
          ),
        ),
        const SizedBox(height: 12),
        const StudioSectionTitle('Animation'),
        _chips([
          for (final animation in StudioTextAnimation.values)
            _chip(
              animation.label,
              spec.animation == animation,
              () => controller.setText(
                (text) => text.copyWith(animation: animation),
                live: false,
              ),
            ),
        ]),
        const SizedBox(height: 8),
        const StudioSectionTitle('Position'),
        StudioSliderRow(
          label: 'Vertical',
          value: clip.transform.y,
          onChanged: (value) => controller.setTransform(
            (transform) => transform.copyWith(y: value),
          ),
          onChangeEnd: controller.commitLive,
          format: (value) => '${(value * 100).round()}%',
        ),
        StudioSliderRow(
          label: 'Width limit',
          value: spec.maxWidth,
          min: 0.2,
          max: 1,
          onChanged: (value) =>
              controller.setText((text) => text.copyWith(maxWidth: value)),
          onChangeEnd: controller.commitLive,
          format: (value) => '${(value * 100).round()}%',
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Audio
// ---------------------------------------------------------------------------

class _AudioPanel extends StatelessWidget {
  const _AudioPanel({required this.controller});

  final StudioEditorController controller;

  @override
  Widget build(BuildContext context) {
    final clip = controller.activeClip;
    if (clip == null) {
      return Column(
        children: [
          const SizedBox(height: 8),
          StudioButton(
            label: 'Add audio',
            icon: Icons.library_music_outlined,
            tone: StudioButtonTone.accent,
            onPressed: controller.importAudio,
          ),
          const SizedBox(height: 8),
          StudioButton(
            label:
                controller.recording ? 'Stop recording' : 'Record a voiceover',
            icon: Icons.mic_none,
            active: controller.recording,
            onPressed: controller.canRecordVoiceover || controller.recording
                ? controller.toggleVoiceover
                : null,
          ),
          const StudioEmptyState(
            icon: Icons.graphic_eq_rounded,
            title: 'Select a clip',
            message:
                'Every clip that carries sound has its own volume, fades, EQ, '
                'pitch, panning and voice preset.',
          ),
        ],
      );
    }

    final audio = clip.audio;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 8),
        const StudioSectionTitle('Level'),
        StudioSliderRow(
          label: 'Volume',
          value: audio.volume,
          max: 2,
          onChanged: (value) =>
              controller.setAudio((spec) => spec.copyWith(volume: value)),
          onChangeEnd: controller.commitLive,
          format: (value) => '${(value * 100).round()}%',
        ),
        StudioSliderRow(
          label: 'Pan',
          value: audio.pan,
          min: -1,
          max: 1,
          onChanged: (value) =>
              controller.setAudio((spec) => spec.copyWith(pan: value)),
          onChangeEnd: controller.commitLive,
          format: (value) => value == 0
              ? 'Centre'
              : '${(value.abs() * 100).round()}% ${value < 0 ? 'L' : 'R'}',
        ),
        StudioSliderRow(
          label: 'Fade in',
          value: audio.fadeInMs.toDouble(),
          max: 8000,
          onChanged: (value) => controller
              .setAudio((spec) => spec.copyWith(fadeInMs: value.round())),
          onChangeEnd: controller.commitLive,
          format: (value) => '${(value / 1000).toStringAsFixed(2)} s',
        ),
        StudioSliderRow(
          label: 'Fade out',
          value: audio.fadeOutMs.toDouble(),
          max: 8000,
          onChanged: (value) => controller
              .setAudio((spec) => spec.copyWith(fadeOutMs: value.round())),
          onChangeEnd: controller.commitLive,
          format: (value) => '${(value / 1000).toStringAsFixed(2)} s',
        ),
        const SizedBox(height: 6),
        const StudioSectionTitle('Pitch & character'),
        StudioSliderRow(
          label: 'Pitch',
          value: audio.pitchSemitones,
          min: -12,
          max: 12,
          onChanged: (value) => controller
              .setAudio((spec) => spec.copyWith(pitchSemitones: value)),
          onChangeEnd: controller.commitLive,
          format: (value) => '${value.toStringAsFixed(1)} st',
        ),
        _chips([
          for (final preset in StudioVoicePreset.values)
            _chip(
              preset.label,
              audio.voicePreset == preset,
              () => controller.setAudio(
                (spec) => spec.copyWith(voicePreset: preset),
                live: false,
              ),
            ),
        ]),
        const SizedBox(height: 6),
        const StudioSectionTitle('Equaliser'),
        StudioSliderRow(
          label: 'Low',
          value: audio.eqLowDb,
          min: -18,
          max: 18,
          onChanged: (value) =>
              controller.setAudio((spec) => spec.copyWith(eqLowDb: value)),
          onChangeEnd: controller.commitLive,
          format: (value) => '${value.toStringAsFixed(1)} dB',
        ),
        StudioSliderRow(
          label: 'Mid',
          value: audio.eqMidDb,
          min: -18,
          max: 18,
          onChanged: (value) =>
              controller.setAudio((spec) => spec.copyWith(eqMidDb: value)),
          onChangeEnd: controller.commitLive,
          format: (value) => '${value.toStringAsFixed(1)} dB',
        ),
        StudioSliderRow(
          label: 'High',
          value: audio.eqHighDb,
          min: -18,
          max: 18,
          onChanged: (value) =>
              controller.setAudio((spec) => spec.copyWith(eqHighDb: value)),
          onChangeEnd: controller.commitLive,
          format: (value) => '${value.toStringAsFixed(1)} dB',
        ),
        const SizedBox(height: 6),
        const StudioSectionTitle('Clean-up'),
        StudioSliderRow(
          label: 'High-pass',
          value: audio.highPassHz,
          max: 1200,
          onChanged: (value) =>
              controller.setAudio((spec) => spec.copyWith(highPassHz: value)),
          onChangeEnd: controller.commitLive,
          format: (value) => value < 1 ? 'Off' : '${value.round()} Hz',
        ),
        StudioSliderRow(
          label: 'Low-pass',
          value: audio.lowPassHz,
          max: 16000,
          onChanged: (value) =>
              controller.setAudio((spec) => spec.copyWith(lowPassHz: value)),
          onChangeEnd: controller.commitLive,
          format: (value) => value < 1 ? 'Off' : '${value.round()} Hz',
        ),
        StudioSliderRow(
          label: 'Noise gate',
          value: audio.noiseGateDb,
          min: -80,
          max: 0,
          onChanged: (value) =>
              controller.setAudio((spec) => spec.copyWith(noiseGateDb: value)),
          onChangeEnd: controller.commitLive,
          format: (value) => value <= -80 ? 'Off' : '${value.round()} dB',
        ),
        StudioToggleRow(
          label: 'Snap to beat',
          subtitle: 'Keeps this clip’s start on the nearest detected beat.',
          value: audio.syncToBeat,
          onChanged: (value) => controller.setAudio(
            (spec) => spec.copyWith(syncToBeat: value),
            live: false,
          ),
        ),
        const SizedBox(height: 8),
        StudioButton(
          label: 'Analyse beat & add markers',
          icon: Icons.timeline_rounded,
          onPressed: controller.runBeatSync,
        ),
        _hint(
          'Mixing, EQ, compression and the limiter run in Dart on this device. '
          'The same mixed WAV is what the encoder muxes into the MP4.',
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Animation
// ---------------------------------------------------------------------------

class _AnimationPanel extends StatelessWidget {
  const _AnimationPanel({required this.controller});

  final StudioEditorController controller;

  @override
  Widget build(BuildContext context) {
    return _needClip((clip) {
      final transform = clip.transform;
      final local =
          (controller.playheadMs - clip.startMs).clamp(0, clip.durationMs);
      final animated = <(String, String)>[
        (StudioKeyframes.opacity, 'Opacity'),
        (StudioKeyframes.scale, 'Scale'),
        (StudioKeyframes.x, 'Position X'),
        (StudioKeyframes.y, 'Position Y'),
        (StudioKeyframes.rotation, 'Rotation'),
        (StudioKeyframes.volume, 'Volume'),
      ];

      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 8),
          const StudioSectionTitle('Transform'),
          StudioSliderRow(
            label: 'Position X',
            value: transform.x,
            onChanged: (value) => controller.setTransform(
              (item) => item.copyWith(x: value),
            ),
            onChangeEnd: controller.commitLive,
            format: (value) => '${(value * 100).round()}%',
          ),
          StudioSliderRow(
            label: 'Position Y',
            value: transform.y,
            onChanged: (value) => controller.setTransform(
              (item) => item.copyWith(y: value),
            ),
            onChangeEnd: controller.commitLive,
            format: (value) => '${(value * 100).round()}%',
          ),
          StudioSliderRow(
            label: 'Scale',
            value: transform.scale,
            min: 0.05,
            max: 3,
            onChanged: (value) => controller.setTransform(
              (item) => item.copyWith(scale: value),
            ),
            onChangeEnd: controller.commitLive,
            format: (value) => '${(value * 100).round()}%',
          ),
          StudioSliderRow(
            label: 'Rotation',
            value: transform.rotationDeg,
            min: -180,
            max: 180,
            onChanged: (value) => controller.setTransform(
              (item) => item.copyWith(rotationDeg: value),
            ),
            onChangeEnd: controller.commitLive,
            format: (value) => '${value.round()}°',
          ),
          StudioSliderRow(
            label: 'Opacity',
            value: transform.opacity,
            onChanged: (value) => controller.setTransform(
              (item) => item.copyWith(opacity: value),
            ),
            onChangeEnd: controller.commitLive,
            format: (value) => '${(value * 100).round()}%',
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              StudioButton(
                label: 'Flip H',
                icon: Icons.flip_rounded,
                compact: true,
                active: transform.flipHorizontal,
                onPressed: () => controller.setTransform(
                  (item) => item.copyWith(
                    flipHorizontal: !item.flipHorizontal,
                  ),
                  live: false,
                ),
              ),
              const SizedBox(width: 8),
              StudioButton(
                label: 'Flip V',
                icon: Icons.flip_rounded,
                compact: true,
                active: transform.flipVertical,
                onPressed: () => controller.setTransform(
                  (item) => item.copyWith(flipVertical: !item.flipVertical),
                  live: false,
                ),
              ),
              const Spacer(),
              StudioButton(
                label: 'Reset',
                icon: Icons.restart_alt_rounded,
                compact: true,
                onPressed: controller.resetTransform,
              ),
            ],
          ),
          const SizedBox(height: 12),
          const StudioSectionTitle('Crop'),
          StudioSliderRow(
            label: 'Left',
            value: transform.crop.left,
            max: 0.45,
            onChanged: (value) => controller.setTransform(
              (item) => item.copyWith(crop: item.crop.copyWith(left: value)),
            ),
            onChangeEnd: controller.commitLive,
            format: (value) => '${(value * 100).round()}%',
          ),
          StudioSliderRow(
            label: 'Right',
            value: transform.crop.right,
            max: 0.45,
            onChanged: (value) => controller.setTransform(
              (item) => item.copyWith(crop: item.crop.copyWith(right: value)),
            ),
            onChangeEnd: controller.commitLive,
            format: (value) => '${(value * 100).round()}%',
          ),
          StudioSliderRow(
            label: 'Top',
            value: transform.crop.top,
            max: 0.45,
            onChanged: (value) => controller.setTransform(
              (item) => item.copyWith(crop: item.crop.copyWith(top: value)),
            ),
            onChangeEnd: controller.commitLive,
            format: (value) => '${(value * 100).round()}%',
          ),
          StudioSliderRow(
            label: 'Bottom',
            value: transform.crop.bottom,
            max: 0.45,
            onChanged: (value) => controller.setTransform(
              (item) => item.copyWith(crop: item.crop.copyWith(bottom: value)),
            ),
            onChangeEnd: controller.commitLive,
            format: (value) => '${(value * 100).round()}%',
          ),
          const SizedBox(height: 12),
          const StudioSectionTitle('Keyframes'),
          _hint(
            'Move the playhead to ${controller.timeLabel(controller.playheadMs)} '
            '(inside this clip from ${controller.timeLabel(clip.startMs)}), '
            'then pin a value. Pins interpolate between each other with the '
            'chosen curve; preview and export read the same curve.',
          ),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final (property, label) in animated)
                _keyframeTile(clip, property, label, local),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: Text(
                  '${clip.keyframes.tracks.values.where((frames) => frames.isNotEmpty).length} '
                  'animated properties',
                  style: TextStyle(
                    color: StudioPalette.muted,
                    fontSize: 11,
                  ),
                ),
              ),
              StudioButton(
                label: 'Clear animation',
                icon: Icons.delete_sweep_outlined,
                compact: true,
                onPressed:
                    clip.keyframes.isEmpty ? null : controller.clearAnimation,
              ),
            ],
          ),
        ],
      );
    }, controller, message: 'Select a clip to animate it.');
  }

  Widget _keyframeTile(
    StudioClip clip,
    String property,
    String label,
    int local,
  ) {
    final frames = clip.keyframes.framesFor(property);
    final count = frames.length;
    final value = switch (property) {
      StudioKeyframes.opacity => clip.opacityAt(local),
      StudioKeyframes.scale => clip.scaleAt(local),
      StudioKeyframes.x => clip.xAt(local),
      StudioKeyframes.y => clip.yAt(local),
      StudioKeyframes.rotation => clip.rotationAt(local),
      _ => clip.volumeAt(local),
    };

    return SizedBox(
      width: 150,
      child: StudioPanelCard(
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              style: TextStyle(
                color: StudioPalette.text,
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              count == 0
                  ? 'Static'
                  : '$count pin${count == 1 ? '' : 's'} · ${value.toStringAsFixed(2)}',
              style: TextStyle(
                color: StudioPalette.muted,
                fontSize: 9.5,
              ),
            ),
            const SizedBox(height: 7),
            StudioButton(
              label: 'Pin here',
              icon: Icons.add_location_alt_outlined,
              compact: true,
              onPressed: () => controller.addKeyframe(property),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Tools
// ---------------------------------------------------------------------------

class _ToolsPanel extends StatelessWidget {
  const _ToolsPanel({required this.controller});

  final StudioEditorController controller;

  @override
  Widget build(BuildContext context) {
    final clip = controller.activeClip;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 8),
        const StudioSectionTitle('Timeline tools'),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            StudioButton(
              label: 'Split',
              icon: Icons.content_cut_rounded,
              compact: true,
              onPressed: controller.splitAtPlayhead,
            ),
            StudioButton(
              label: 'Duplicate',
              icon: Icons.copy_all_outlined,
              compact: true,
              onPressed: controller.duplicateSelected,
            ),
            StudioButton(
              label: 'Group',
              icon: Icons.workspaces_outline,
              compact: true,
              onPressed: controller.toggleGroup,
            ),
            StudioButton(
              label: 'Close gaps',
              icon: Icons.unfold_less_rounded,
              compact: true,
              onPressed: controller.closeGaps,
            ),
            StudioButton(
              label: 'Delete',
              icon: Icons.delete_outline,
              compact: true,
              tone: StudioButtonTone.danger,
              onPressed:
                  controller.hasSelection ? controller.deleteSelected : null,
            ),
          ],
        ),
        if (clip != null) ...[
          const SizedBox(height: 12),
          const StudioSectionTitle('Speed'),
          _chips([
            for (final speed in const [0.25, 0.5, 1.0, 1.5, 2.0, 4.0])
              _chip(
                '${speed}x',
                (clip.speed - speed).abs() < 0.01,
                () => controller.setSpeed(speed),
              ),
          ]),
          const SizedBox(height: 4),
          StudioSliderRow(
            label: 'Custom speed',
            value: clip.speed.clamp(0.1, 4),
            min: 0.1,
            max: 4,
            onChanged: (value) => controller.setSpeed(value, live: true),
            onChangeEnd: controller.commitLive,
            format: (value) => '${value.toStringAsFixed(2)}x',
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              Expanded(
                child: StudioButton(
                  label: 'Freeze frame',
                  icon: Icons.ac_unit_rounded,
                  compact: true,
                  onPressed: () => controller.apply(
                    StudioEditing.freezeFrame(
                      controller.project,
                      clip.id,
                      controller.playheadMs,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: StudioButton(
                  label: clip.reversed ? 'Play forward' : 'Reverse',
                  icon: Icons.swap_vert_rounded,
                  compact: true,
                  active: clip.reversed,
                  onPressed: () => controller.updateClip(
                    clip.id,
                    (item) => item.copyWith(reversed: !item.reversed),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          const StudioSectionTitle('Split screen'),
          _chips([
            _chip('2 × 1', false, () => _layout(clip, 1, 2)),
            _chip('1 × 2', false, () => _layout(clip, 2, 1)),
            _chip('2 × 2', false, () => _layout(clip, 2, 2)),
            _chip('Picture in picture', false, () => _pictureInPicture(clip)),
            _chip(
                'Reset frame',
                false,
                () => controller.updateClip(
                      clip.id,
                      (item) => item.copyWith(
                        transform: item.transform.copyWith(
                          frame: const StudioFrameRect(),
                        ),
                      ),
                    )),
          ]),
          _hint(
            'Split-screen cells use the frame rectangle rather than scaling, '
            'so each cell keeps its own aspect ratio. With several clips '
            'selected, the whole selection is laid out together.',
          ),
        ],
        const SizedBox(height: 10),
        const StudioSectionTitle('Shapes'),
        _chips([
          for (final shape in StudioShapeType.values)
            if (shape != StudioShapeType.emoji)
              _chip(
                shape.label,
                clip?.shape.type == shape && clip?.kind == StudioClipKind.shape,
                () => controller.addShape(shape),
              ),
        ]),
        const StudioSectionTitle('Stickers'),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final emoji in StudioCatalog.stickers)
              InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: () => controller.addShape(
                  StudioShapeType.emoji,
                  emoji: emoji,
                ),
                child: Container(
                  height: 42,
                  width: 42,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: StudioPalette.card,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: StudioPalette.border),
                  ),
                  child: Text(emoji, style: const TextStyle(fontSize: 20)),
                ),
              ),
          ],
        ),
      ],
    );
  }

  void _layout(StudioClip clip, int rows, int columns) {
    final ids = controller.selection.isEmpty
        ? <String>[clip.id]
        : controller.selection.toList();
    final project = controller.project;
    final all =
        project.allClips.where((item) => ids.contains(item.id)).toList();
    if (all.isEmpty) return;

    var next = project;
    for (var index = 0; index < all.length; index += 1) {
      final slot = index % (rows * columns);
      final row = slot ~/ columns;
      final column = slot % columns;
      next = next.withClip(
        all[index].copyWith(
          startMs: all[0].startMs,
          transform: all[index].transform.copyWith(
                frame: StudioFrameRect(
                  left: column / columns,
                  top: row / rows,
                  width: 1 / columns,
                  height: 1 / rows,
                ),
                x: 0.5,
                y: 0.5,
                scale: 1,
              ),
        ),
      );
    }
    controller.apply(next);
  }

  void _pictureInPicture(StudioClip clip) {
    controller.updateClip(
      clip.id,
      (item) => item.copyWith(
        transform: item.transform.copyWith(
          frame: const StudioFrameRect(
            left: 0.58,
            top: 0.60,
            width: 0.38,
            height: 0.36,
          ),
          scale: 1,
          x: 0.5,
          y: 0.5,
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// On-device AI helpers
// ---------------------------------------------------------------------------

class _AiPanel extends StatelessWidget {
  const _AiPanel({required this.controller});

  final StudioEditorController controller;

  @override
  Widget build(BuildContext context) {
    final suggestions = controller.ai.suggestions(controller.project);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 8),
        StudioPanelCard(
          colour: StudioPalette.accent.withValues(alpha: 0.14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.memory_rounded,
                      size: 16, color: StudioPalette.accent),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      'On-device analysis',
                      style: TextStyle(
                        color: StudioPalette.text,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                'These helpers measure your own frames and audio on this device. '
                'They are not a generative model, they cost nothing and they '
                'send nothing to a server. Every result is ordinary editable '
                'clips and keyframes you can change or undo.',
                style: TextStyle(
                  color: StudioPalette.muted.withValues(alpha: 0.95),
                  fontSize: 11,
                  height: 1.45,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        const StudioSectionTitle('Editing helpers'),
        _aiButton(
            'Detect scene cuts',
            Icons.content_cut_rounded,
            'Splits the selected video where the picture changes.',
            controller.runSceneDetection),
        _aiButton(
            'Track motion',
            Icons.center_focus_strong_outlined,
            'Follows a moving subject and writes position keyframes.',
            controller.runTrackMotion),
        _aiButton(
            'Reduce shake',
            Icons.videocam_outlined,
            'Smooths handheld movement with counter keyframes.',
            controller.runStabilise),
        _aiButton(
            'Find highlights',
            Icons.bolt_outlined,
            'Keeps the busiest moments and trims the rest of the clip.',
            controller.runHighlights),
        _aiButton(
            'Remove silence',
            Icons.volume_off_outlined,
            'Cuts silent stretches out of the selected audio or video.',
            controller.runRemoveSilence),
        _aiButton(
            'Beat sync',
            Icons.timeline_rounded,
            'Finds the beat in your music and marks it on the timeline.',
            controller.runBeatSync),
        _aiButton('Captions from a script', Icons.subtitles_outlined,
            'Splits a pasted script into subtitle clips along the timeline.',
            () async {
          final script = await studioPrompt(
            context,
            title: 'Captions',
            multiline: true,
            hint: 'Paste the script. Each sentence becomes a subtitle.',
          );
          if (script == null) return;
          controller.addCaptions(script);
        }),
        if (suggestions.isNotEmpty) ...[
          const SizedBox(height: 10),
          const StudioSectionTitle('Suggestions for this edit'),
          for (final suggestion in suggestions)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: StudioPanelCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      suggestion.title,
                      style: TextStyle(
                        color: StudioPalette.text,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      suggestion.detail,
                      style: TextStyle(
                        color: StudioPalette.muted,
                        fontSize: 11,
                        height: 1.4,
                      ),
                    ),
                    const SizedBox(height: 8),
                    StudioButton(
                      label: suggestion.actionLabel,
                      icon: Icons.auto_fix_high_outlined,
                      compact: true,
                      onPressed: () => controller.applySuggestion(suggestion),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ],
    );
  }

  Widget _aiButton(
    String label,
    IconData icon,
    String detail,
    Future<void> Function() action,
  ) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: StudioPanelCard(
        padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
        child: Row(
          children: [
            Icon(icon, size: 17, color: StudioPalette.accent),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: TextStyle(
                      color: StudioPalette.text,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    detail,
                    style: TextStyle(
                      color: StudioPalette.muted,
                      fontSize: 10,
                      height: 1.35,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            StudioButton(
              label: 'Run',
              compact: true,
              onPressed: () => action(),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Templates
// ---------------------------------------------------------------------------

class _TemplatesPanel extends StatelessWidget {
  const _TemplatesPanel({required this.controller});

  final StudioEditorController controller;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 8),
        const StudioSectionTitle('Starter layouts'),
        _hint(
          'A template only adds text and shape clips at the playhead. Nothing '
          'is flattened and nothing is locked, so you can restyle every line.',
        ),
        for (final template in StudioCatalog.templates)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: StudioPanelCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          template.name,
                          style: TextStyle(
                            color: StudioPalette.text,
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      if (template.badge.isNotEmpty)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: StudioPalette.accent.withValues(alpha: 0.18),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            template.badge,
                            style: TextStyle(
                              color: StudioPalette.accent,
                              fontSize: 9.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    template.description,
                    style: TextStyle(
                      color: StudioPalette.muted,
                      fontSize: 11,
                      height: 1.4,
                    ),
                  ),
                  const SizedBox(height: 9),
                  StudioButton(
                    label: 'Add to timeline',
                    icon: Icons.add_rounded,
                    compact: true,
                    onPressed: () => controller.applyTemplate(template.id),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Project
// ---------------------------------------------------------------------------

class _ProjectPanel extends StatelessWidget {
  const _ProjectPanel({required this.controller});

  final StudioEditorController controller;

  @override
  Widget build(BuildContext context) {
    final project = controller.project;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 8),
        const StudioSectionTitle('Name'),
        StudioPanelCard(
          child: Row(
            children: [
              Expanded(
                child: Text(
                  project.name,
                  maxLines: 2,
                  style: TextStyle(
                    color: StudioPalette.text,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              StudioButton(
                label: 'Rename',
                icon: Icons.edit_outlined,
                compact: true,
                onPressed: () async {
                  final name = await studioPrompt(
                    context,
                    title: 'Project name',
                    initial: project.name,
                  );
                  if (name == null) return;
                  controller.renameProject(name);
                },
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        const StudioSectionTitle('Canvas'),
        _chips([
          _chip('16:9', project.width > project.height, () {
            controller.setProjectFormat(1920, 1080, project.fps);
          }),
          _chip('9:16', project.height > project.width, () {
            controller.setProjectFormat(1080, 1920, project.fps);
          }),
          _chip('1:1', project.width == project.height, () {
            controller.setProjectFormat(1080, 1080, project.fps);
          }),
          _chip('4:5', project.width == 1080 && project.height == 1350, () {
            controller.setProjectFormat(1080, 1350, project.fps);
          }),
          _chip('4K', project.width >= 3840, () {
            controller.setProjectFormat(3840, 2160, project.fps);
          }),
        ]),
        Row(
          children: [
            Expanded(
              child: Text(
                'Frame rate',
                style: TextStyle(
                  color: StudioPalette.text,
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            for (final fps in const [24, 25, 30, 60])
              Padding(
                padding: const EdgeInsets.only(left: 4),
                child: StudioButton(
                  label: '$fps',
                  compact: true,
                  active: project.fps == fps,
                  onPressed: () => controller.setProjectFormat(
                      project.width, project.height, fps),
                ),
              ),
          ],
        ),
        const SizedBox(height: 12),
        const StudioSectionTitle('Editing'),
        StudioToggleRow(
          label: 'Snapping',
          subtitle: 'Clips stick to clip edges, markers and the playhead.',
          value: controller.snapping,
          onChanged: controller.setSnapping,
        ),
        StudioToggleRow(
          label: 'Magnetic timeline',
          subtitle: 'Deleting a clip closes the gap it leaves behind.',
          value: controller.magnetic,
          onChanged: controller.setMagnetic,
        ),
        const SizedBox(height: 12),
        const StudioSectionTitle('Media health'),
        StudioPanelCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                project.missingAssets.isEmpty
                    ? 'All ${project.assets.length} file${project.assets.length == 1 ? '' : 's'} found'
                    : '${project.missingAssets.length} missing',
                style: TextStyle(
                  color: project.missingAssets.isEmpty
                      ? StudioPalette.text
                      : StudioPalette.hot,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  StudioButton(
                    label: 'Check again',
                    icon: Icons.refresh_rounded,
                    compact: true,
                    onPressed: controller.refreshMissing,
                  ),
                  const SizedBox(width: 8),
                  if (project.missingAssets.isNotEmpty)
                    StudioButton(
                      label: 'Relink',
                      icon: Icons.link_rounded,
                      compact: true,
                      onPressed: controller.relinkMissing,
                    ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        const StudioSectionTitle('This project'),
        StudioPanelCard(
          child: Column(
            children: [
              _fact('Clips', '${project.clipCount}'),
              _fact('Length', controller.timeLabel(project.durationMs)),
              _fact('Format',
                  '${project.width} × ${project.height} · ${project.fps} fps'),
              _fact('Exports', '${project.exports.length}'),
            ],
          ),
        ),
        const SizedBox(height: 10),
        FutureBuilder<String>(
          future: controller.store.location(),
          builder: (context, snapshot) {
            return Text(
              snapshot.hasData
                  ? 'Saved locally at ${snapshot.data}'
                  : 'Projects are stored on this device only.',
              style: TextStyle(
                color: StudioPalette.muted,
                fontSize: 10.5,
                height: 1.4,
              ),
            );
          },
        ),
        const SizedBox(height: 6),
        Text(
          'Project files, thumbnails and exports never leave this device. '
          'There is no cloud backup of your media.',
          style: TextStyle(
            color: StudioPalette.muted,
            fontSize: 10.5,
            height: 1.4,
          ),
        ),
      ],
    );
  }

  Widget _fact(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 5),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                color: StudioPalette.muted,
                fontSize: 11.5,
              ),
            ),
          ),
          Text(
            value,
            style: TextStyle(
              color: StudioPalette.text,
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Export
// ---------------------------------------------------------------------------

class _ExportPanel extends StatelessWidget {
  const _ExportPanel({required this.controller});

  final StudioEditorController controller;

  @override
  Widget build(BuildContext context) {
    final project = controller.project;
    final settings = project.exportSettings;
    final progress = controller.exportProgress;
    final outcome = controller.lastExport;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 8),
        const StudioSectionTitle('Resolution'),
        _chips([
          _quality('1080p', 1920, 1080, settings, project.fps),
          _quality('720p', 1280, 720, settings, project.fps),
          _quality('480p', 854, 480, settings, project.fps),
          _quality('Vertical 1080', 1080, 1920, settings, project.fps),
          _quality('Square 1080', 1080, 1080, settings, project.fps),
        ]),
        Row(
          children: [
            Expanded(
              child: Text(
                'Frame rate',
                style: TextStyle(
                  color: StudioPalette.text,
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            for (final fps in const [24, 30, 60])
              Padding(
                padding: const EdgeInsets.only(left: 4),
                child: StudioButton(
                  label: '${fps}fps',
                  compact: true,
                  active: settings.fps == fps,
                  onPressed: () => controller.setExportSettings(
                    settings.copyWith(fps: fps),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 12),
        const StudioSectionTitle('Quality'),
        StudioSliderRow(
          label: 'Video bitrate',
          value: settings.videoKbps.toDouble(),
          min: 1500,
          max: 24000,
          onChanged: (value) => controller.setExportSettings(
            settings.copyWith(videoKbps: value.round()),
          ),
          onChangeEnd: controller.commitLive,
          format: (value) => '${(value / 1000).toStringAsFixed(1)} Mbps',
        ),
        StudioToggleRow(
          label: 'Include audio',
          subtitle: project.hasAudio
              ? 'Mixes every audio clip on this device.'
              : 'There is no audio on the timeline yet.',
          value: settings.includeAudio,
          onChanged: (value) => controller.setExportSettings(
            settings.copyWith(includeAudio: value),
          ),
        ),
        const SizedBox(height: 8),
        StudioPanelCard(
          child: Column(
            children: [
              _fact('Length', controller.timeLabel(project.durationMs)),
              _fact('Output', '${settings.width} × ${settings.height}'),
              _fact('Container', 'MP4 (H.264 + AAC)'),
              _fact(
                'Estimated size',
                _bytes(settings.estimatedBytes(project.durationMs)),
              ),
            ],
          ),
        ),
        const SizedBox(height: 4),
        StudioToggleRow(
          label: RenderServiceConfig.isCloudBuild
              ? 'Render in the cloud'
              : 'Render in Docker',
          subtitle: controller.exportOnServer
              ? (RenderServiceConfig.isCloudBuild
                  ? 'Frames are drawn in the Cloudflare Container, not on this '
                      'device.'
                  : 'Frames are drawn in the render container, not on this device.')
              : 'Export on this device. Long projects can crash or overheat it.',
          value: controller.exportOnServer,
          onChanged: controller.setExportTarget,
        ),
        if (controller.exportOnServer) const _RenderServiceAddress(),
        const SizedBox(height: 12),
        if (controller.exporting) ...[
          StudioPanelCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  progress?.phase.label ?? 'Preparing',
                  style: TextStyle(
                    color: StudioPalette.text,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 8),
                ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: LinearProgressIndicator(
                    value: progress?.fraction ?? 0,
                    minHeight: 6,
                    backgroundColor: StudioPalette.border,
                    valueColor: AlwaysStoppedAnimation(
                      StudioPalette.accent,
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  progress != null && progress.totalFrames > 0
                      ? 'Frame ${progress.frame} of ${progress.totalFrames}'
                      : progress?.message ?? 'Warming up the encoder…',
                  style: TextStyle(
                    color: StudioPalette.muted,
                    fontSize: 10.5,
                  ),
                ),
                const SizedBox(height: 10),
                StudioButton(
                  label: 'Cancel',
                  icon: Icons.close_rounded,
                  tone: StudioButtonTone.danger,
                  compact: true,
                  onPressed: controller.cancelExport,
                ),
              ],
            ),
          ),
        ] else
          SizedBox(
            width: double.infinity,
            child: StudioButton(
              label: project.isEmpty ? 'Add a clip first' : 'Export MP4',
              icon: Icons.movie_filter_outlined,
              tone: StudioButtonTone.accent,
              onPressed: project.isEmpty ? null : controller.startExport,
            ),
          ),
        if (controller.lastError.isNotEmpty) ...[
          const SizedBox(height: 10),
          StudioPanelCard(
            colour: StudioPalette.hot.withValues(alpha: 0.14),
            child: Text(
              controller.lastError,
              style: TextStyle(
                color: StudioPalette.text,
                fontSize: 11.5,
                height: 1.45,
              ),
            ),
          ),
        ],
        if (outcome != null) ...[
          const SizedBox(height: 10),
          StudioPanelCard(
            colour: StudioPalette.audio.withValues(alpha: 0.12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  outcome.awaitingWebConfirmation
                      ? 'Download started in your browser'
                      : outcome.saved
                          ? 'Export finished'
                          : 'Export not saved',
                  style: TextStyle(
                    color: StudioPalette.text,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '${_bytes(outcome.result.sizeBytes)} · '
                  '${outcome.result.width} × ${outcome.result.height} · '
                  '${controller.timeLabel(outcome.result.durationMs)}',
                  style: TextStyle(
                    color: StudioPalette.muted,
                    fontSize: 11,
                    height: 1.4,
                  ),
                ),
                if (outcome.savedTo.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    outcome.savedTo,
                    style: TextStyle(
                      color: StudioPalette.muted,
                      fontSize: 10.5,
                    ),
                  ),
                ],
                if (outcome.warning.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    outcome.warning,
                    style: TextStyle(
                      color: StudioPalette.textClip,
                      fontSize: 10.5,
                      height: 1.4,
                    ),
                  ),
                ],
                if (outcome.deliveryError.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    outcome.deliveryError,
                    style: TextStyle(
                      color: StudioPalette.hot,
                      fontSize: 10.5,
                      height: 1.4,
                    ),
                  ),
                ],
                if (outcome.cloudDeleted) ...[
                  const SizedBox(height: 4),
                  Text(
                    'The cloud copy was removed.',
                    style: TextStyle(
                      color: StudioPalette.muted,
                      fontSize: 10.5,
                    ),
                  ),
                ],
                if (outcome.awaitingWebConfirmation) ...[
                  const SizedBox(height: 8),
                  Text(
                    outcome.confirmationMessage,
                    style: TextStyle(
                      color: StudioPalette.text,
                      fontSize: 11,
                      height: 1.4,
                    ),
                  ),
                  const SizedBox(height: 8),
                  StudioButton(
                    label: "I've saved my video",
                    icon: Icons.check_rounded,
                    tone: StudioButtonTone.accent,
                    compact: true,
                    onPressed: controller.exporting
                        ? null
                        : controller.confirmWebExportSaved,
                  ),
                ],
                if (!outcome.saved &&
                    !outcome.awaitingWebConfirmation &&
                    outcome.result.path.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  StudioButton(
                    label: 'Try saving again',
                    icon: Icons.save_alt_rounded,
                    tone: StudioButtonTone.accent,
                    compact: true,
                    onPressed: controller.exporting
                        ? null
                        : controller.retrySaveExport,
                  ),
                ],
              ],
            ),
          ),
        ],
        const SizedBox(height: 10),
        Text(
          controller.exportOnServer
              ? (RenderServiceConfig.isCloudBuild
                  ? 'The Cloudflare Container draws every frame and encodes the '
                      'MP4. The finished file is kept privately for two hours; '
                      'phones save it and confirm, while the web asks you to '
                      'confirm after the browser download finishes.'
                  : 'Docker draws every frame and encodes the MP4, so a long '
                      'project cannot crash or overheat this device. The '
                      'finished file is downloaded here and saved to the gallery.')
              : 'The file is rendered and encoded on this device. On phones it '
                  'is saved to the gallery and Files; in a browser it '
                  'downloads. Nothing is uploaded.',
          style: TextStyle(
            color: StudioPalette.muted,
            fontSize: 10.5,
            height: 1.45,
          ),
        ),
      ],
    );
  }

  Widget _quality(
    String label,
    int width,
    int height,
    StudioExportSettings settings,
    int fps,
  ) {
    final active = settings.width == width && settings.height == height;
    return _chip(label, active, () {
      controller.setExportSettings(
        StudioEditing.defaultExportSettings(width, height, fps),
      );
    });
  }

  Widget _fact(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 5),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                color: StudioPalette.muted,
                fontSize: 11.5,
              ),
            ),
          ),
          Text(
            value,
            style: TextStyle(
              color: StudioPalette.text,
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

/// The address of the Docker render service, remembered per device.
///
/// A phone cannot use 127.0.0.1 - that is the phone itself - so the value is
/// editable and stored with the same preference the Movie Studio export screen
/// uses. Chrome on the same computer keeps the loopback default.
class _RenderServiceAddress extends StatefulWidget {
  const _RenderServiceAddress();

  @override
  State<_RenderServiceAddress> createState() => _RenderServiceAddressState();
}

class _RenderServiceAddressState extends State<_RenderServiceAddress> {
  final TextEditingController _field = TextEditingController();
  String _status = '';
  bool _loaded = false;
  bool _cloud = RenderServiceConfig.isCloudBuild;

  @override
  void initState() {
    super.initState();
    RenderServiceConfig.load().then((config) {
      if (!mounted) return;
      setState(() {
        _cloud = config.isCloud;
        _field.text = config.isCloud ? '' : config.baseUrl;
        _loaded = true;
      });
    });
  }

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final value = RenderServiceConfig.normaliseUrl(_field.text);
    if (value.isEmpty) {
      setState(() => _status = 'Use an address like 192.168.0.5:8080');
      return;
    }
    await RenderServiceConfig.saveBaseUrl(value);
    if (!mounted) return;
    setState(() {
      _field.text = value;
      _status = 'Using $value';
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_cloud) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Text(
          'Cloud rendering uses the `yokedin-render-api` Worker with your '
          'Firebase sign-in. The finished MP4 is kept privately for two hours '
          'and is deleted immediately after you confirm it was saved.',
          style: TextStyle(
            color: StudioPalette.muted,
            fontSize: 10.5,
            height: 1.45,
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: _field,
            enabled: _loaded,
            style: TextStyle(color: StudioPalette.text, fontSize: 12),
            onSubmitted: (_) => _save(),
            decoration: InputDecoration(
              isDense: true,
              labelText: 'Render service address',
              hintText: '127.0.0.1:8080',
              labelStyle: TextStyle(
                color: StudioPalette.muted,
                fontSize: 11,
              ),
              hintStyle: TextStyle(
                color: StudioPalette.muted,
                fontSize: 11,
              ),
              suffixIcon: IconButton(
                icon: Icon(
                  Icons.check_rounded,
                  size: 18,
                  color: StudioPalette.accent,
                ),
                onPressed: _loaded ? _save : null,
              ),
            ),
          ),
          if (_status.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              _status,
              style: TextStyle(
                color: StudioPalette.muted,
                fontSize: 10.5,
              ),
            ),
          ],
        ],
      ),
    );
  }
}
