import 'package:flutter/material.dart';
import 'package:yoked_in/theme/app_theme.dart';

/// Creator Editor's visual language: an editing surface with the app's accent,
/// built to stay legible on a phone and to give a wide screen the density a
/// desktop editor needs.
///
/// The surfaces, text and accent come from the theme on screen, so the editor
/// looks like the rest of the app in Light, Dim and Dark. Only the clip colours
/// are fixed, because they label a track type, not a surface.
class StudioPalette {
   StudioPalette._();

  static Color get background => AppColors.background;
  static Color get panel => AppColors.surface;
  static Color get card => AppColors.surface;
  static Color get cardRaised => AppColors.surfaceAlt;
  static Color get border => AppColors.line;
  static Color get text => AppColors.text;
  static Color get muted => AppColors.muted;
  static Color get accent => AppColors.primary;
  static Color get hot => AppColors.danger;
  static const Color video = Color(0xFF4C7DFF);
  static const Color image = Color(0xFF22B8A6);
  static const Color overlay = Color(0xFFB06CFF);
  static const Color textClip = Color(0xFFFF9F43);
  static const Color audio = Color(0xFF3DDC97);
  static const Color white = Color(0xFFFFFFFF);
}

Color studioTrackColour(String id) {
  switch (id) {
    case 'image':
      return StudioPalette.image;
    case 'overlay':
      return StudioPalette.overlay;
    case 'text':
    case 'subtitle':
      return StudioPalette.textClip;
    case 'audio':
      return StudioPalette.audio;
    default:
      return StudioPalette.video;
  }
}

class StudioPanelCard extends StatelessWidget {
  const StudioPanelCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(14),
    this.colour,
  });

  final Widget child;
  final EdgeInsets padding;
  final Color? colour;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: colour ?? StudioPalette.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: StudioPalette.border),
      ),
      child: child,
    );
  }
}

class StudioSectionTitle extends StatelessWidget {
  const StudioSectionTitle(this.text, {super.key, this.trailing});

  final String text;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10, top: 4),
      child: Row(
        children: [
          Expanded(
            child: Text(
              text.toUpperCase(),
              style:  TextStyle(
                color: StudioPalette.muted,
                fontSize: 11,
                letterSpacing: 1.4,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          if (trailing != null) trailing!,
        ],
      ),
    );
  }
}

class StudioButton extends StatelessWidget {
  const StudioButton({
    super.key,
    required this.label,
    this.icon,
    this.onPressed,
    this.active = false,
    this.tone = StudioButtonTone.neutral,
    this.compact = false,
  });

  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;
  final bool active;
  final StudioButtonTone tone;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final background = switch (tone) {
      StudioButtonTone.accent => StudioPalette.accent,
      StudioButtonTone.danger => StudioPalette.hot,
      StudioButtonTone.ghost => Colors.transparent,
      StudioButtonTone.neutral => active
          ? StudioPalette.accent.withValues(alpha: 0.22)
          : StudioPalette.cardRaised,
    };

    final foreground = switch (tone) {
      StudioButtonTone.accent || StudioButtonTone.danger => Colors.white,
      _ => active ? StudioPalette.white : StudioPalette.text,
    };

    return Material(
      color: background,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onPressed,
        child: Container(
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 10 : 14,
            vertical: compact ? 8 : 11,
          ),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: active
                  ? StudioPalette.accent
                  : tone == StudioButtonTone.ghost
                      ? Colors.transparent
                      : StudioPalette.border,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                Icon(icon, size: compact ? 16 : 18, color: foreground),
                if (label.isNotEmpty) const SizedBox(width: 7),
              ],
              if (label.isNotEmpty)
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: foreground,
                      fontSize: compact ? 12 : 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

enum StudioButtonTone { neutral, accent, danger, ghost }

class StudioSliderRow extends StatelessWidget {
  const StudioSliderRow({
    super.key,
    required this.label,
    required this.value,
    required this.onChanged,
    this.min = 0,
    this.max = 1,
    this.onChangeStart,
    this.onChangeEnd,
    this.format,
    this.enabled = true,
  });

  final String label;
  final double value;
  final ValueChanged<double> onChanged;
  final double min;
  final double max;
  final VoidCallback? onChangeStart;
  final VoidCallback? onChangeEnd;
  final String Function(double value)? format;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final shown = format?.call(value) ??
        (value.abs() >= 100
            ? value.round().toString()
            : value.toStringAsFixed(2));
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  style:  TextStyle(
                    color: StudioPalette.text,
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              Text(
                shown,
                style:  TextStyle(
                  color: StudioPalette.muted,
                  fontSize: 11,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 3,
              activeTrackColor: StudioPalette.accent,
              inactiveTrackColor: StudioPalette.border,
              thumbColor: StudioPalette.text,
              overlayColor: StudioPalette.accent.withValues(alpha: 0.18),
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
            ),
            child: Slider(
              value: value.clamp(min, max),
              min: min,
              max: max,
              onChangeStart: enabled ? (_) => onChangeStart?.call() : null,
              onChangeEnd: enabled ? (_) => onChangeEnd?.call() : null,
              onChanged: enabled ? onChanged : null,
            ),
          ),
        ],
      ),
    );
  }
}

class StudioToggleRow extends StatelessWidget {
  const StudioToggleRow({
    super.key,
    required this.label,
    required this.value,
    required this.onChanged,
    this.subtitle,
  });

  final String label;
  final bool value;
  final ValueChanged<bool> onChanged;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style:  TextStyle(
                    color: StudioPalette.text,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                if (subtitle != null)
                  Text(
                    subtitle!,
                    style:  TextStyle(
                      color: StudioPalette.muted,
                      fontSize: 10.5,
                      height: 1.3,
                    ),
                  ),
              ],
            ),
          ),
          Switch(
            value: value,
            onChanged: onChanged,
            activeThumbColor: StudioPalette.white,
            activeTrackColor: StudioPalette.accent,
          ),
        ],
      ),
    );
  }
}

class StudioEmptyState extends StatelessWidget {
  const StudioEmptyState({
    super.key,
    required this.icon,
    required this.title,
    required this.message,
    this.action,
  });

  final IconData icon;
  final String title;
  final String message;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 34),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, color: StudioPalette.muted, size: 34),
          const SizedBox(height: 12),
          Text(
            title,
            textAlign: TextAlign.center,
            style:  TextStyle(
              color: StudioPalette.text,
              fontSize: 15,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            message,
            textAlign: TextAlign.center,
            style:  TextStyle(
              color: StudioPalette.muted,
              fontSize: 12,
              height: 1.45,
            ),
          ),
          if (action != null) ...[
            const SizedBox(height: 16),
            action!,
          ],
        ],
      ),
    );
  }
}

class StudioSwatch extends StatelessWidget {
  const StudioSwatch({
    super.key,
    required this.colour,
    required this.selected,
    required this.onTap,
    this.label,
  });

  final Color colour;
  final bool selected;
  final VoidCallback onTap;
  final String? label;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            height: 30,
            width: 30,
            decoration: BoxDecoration(
              color: colour,
              shape: BoxShape.circle,
              border: Border.all(
                color: selected ? StudioPalette.text : StudioPalette.border,
                width: selected ? 2.4 : 1.2,
              ),
            ),
          ),
          if (label != null) ...[
            const SizedBox(height: 4),
            SizedBox(
              width: 50,
              child: Text(
                label!,
                textAlign: TextAlign.center,
                maxLines: 2,
                style:  TextStyle(
                  color: StudioPalette.muted,
                  fontSize: 9,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

Future<bool> studioConfirm(
  BuildContext context, {
  required String title,
  required String message,
  String confirmLabel = 'Continue',
  bool destructive = false,
}) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      backgroundColor: StudioPalette.panel,
      title: Text(title, style:  TextStyle(color: StudioPalette.text)),
      content: Text(
        message,
        style:  TextStyle(color: StudioPalette.muted, height: 1.45),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, false),
          child:  Text('Cancel',
              style: TextStyle(color: StudioPalette.muted)),
        ),
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, true),
          child: Text(
            confirmLabel,
            style: TextStyle(
              color: destructive ? StudioPalette.hot : StudioPalette.accent,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ],
    ),
  );
  return result ?? false;
}

Future<String?> studioPrompt(
  BuildContext context, {
  required String title,
  String initial = '',
  String hint = '',
  bool multiline = false,
}) async {
  final controller = TextEditingController(text: initial);
  final result = await showDialog<String>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      backgroundColor: StudioPalette.panel,
      title: Text(title, style:  TextStyle(color: StudioPalette.text)),
      content: TextField(
        controller: controller,
        autofocus: true,
        maxLines: multiline ? 8 : 1,
        style:  TextStyle(color: StudioPalette.text),
        decoration: InputDecoration(
          hintText: hint,
          hintStyle:  TextStyle(color: StudioPalette.muted),
          enabledBorder:  OutlineInputBorder(
            borderSide: BorderSide(color: StudioPalette.border),
          ),
          focusedBorder:  OutlineInputBorder(
            borderSide: BorderSide(color: StudioPalette.accent),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext),
          child:  Text('Cancel',
              style: TextStyle(color: StudioPalette.muted)),
        ),
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, controller.text),
          child:  Text(
            'Done',
            style: TextStyle(
                color: StudioPalette.accent, fontWeight: FontWeight.w700),
          ),
        ),
      ],
    ),
  );
  // The dialog route is gone, but the keyboard's closing animation and the
  // route's teardown can still be in flight. Disposing the controller before
  // that finishes leaves the dialog's EditableText referring to a released
  // controller, and opening another modal route in the same frame is what
  // tripped Flutter's `_dependents.isEmpty` assertion on Android.
  // Waiting for the end of the frame lets both finish before the next route
  // is pushed and before the controller is released.
  await WidgetsBinding.instance.endOfFrame;
  controller.dispose();
  return result;
}
