import 'dart:math' as math;

import 'package:yoked_in/studio/model/studio_asset.dart';

/// Creator Editor project model.
///
/// Everything here is plain data: no Flutter widgets, no platform APIs, no
/// network. That keeps the timeline editable, serialisable and testable, and it
/// lets the same project run through the canvas renderer, the audio mixer and
/// the encoders on every platform.

// ---------------------------------------------------------------------------
// Enums
// ---------------------------------------------------------------------------

enum StudioTrackKind {
  video('video', 'Video'),
  image('image', 'Images'),
  overlay('overlay', 'Overlay'),
  text('text', 'Text'),
  subtitle('subtitle', 'Subtitles'),
  audio('audio', 'Audio');

  const StudioTrackKind(this.id, this.label);

  final String id;
  final String label;

  bool get isAudio => this == StudioTrackKind.audio;

  static StudioTrackKind fromId(Object? value) {
    final raw = value?.toString() ?? '';
    for (final kind in values) {
      if (kind.id == raw) return kind;
    }
    return StudioTrackKind.video;
  }
}

enum StudioClipKind {
  video('video'),
  image('image'),
  text('text'),
  shape('shape'),
  audio('audio');

  const StudioClipKind(this.id);

  final String id;

  bool get isVisual => this != StudioClipKind.audio;

  bool get isAudio => this == StudioClipKind.audio;

  static StudioClipKind fromId(Object? value) {
    final raw = value?.toString() ?? '';
    for (final kind in values) {
      if (kind.id == raw) return kind;
    }
    return StudioClipKind.video;
  }
}

enum StudioEasing {
  linear('linear'),
  easeIn('ease_in'),
  easeOut('ease_out'),
  easeInOut('ease_in_out'),
  hold('hold'),
  bounceOut('bounce_out'),
  elasticOut('elastic_out');

  const StudioEasing(this.id);

  final String id;

  double apply(double t) {
    final x = t.clamp(0.0, 1.0);
    switch (this) {
      case StudioEasing.linear:
        return x;
      case StudioEasing.easeIn:
        return x * x;
      case StudioEasing.easeOut:
        return 1 - (1 - x) * (1 - x);
      case StudioEasing.easeInOut:
        return x < 0.5 ? 2 * x * x : 1 - math.pow(-2 * x + 2, 2) / 2;
      case StudioEasing.hold:
        return x >= 1 ? 1 : 0;
      case StudioEasing.bounceOut:
        const n1 = 7.5625;
        const d1 = 2.75;
        if (x < 1 / d1) return n1 * x * x;
        if (x < 2 / d1) {
          final y = x - 1.5 / d1;
          return n1 * y * y + 0.75;
        }
        if (x < 2.5 / d1) {
          final y = x - 2.25 / d1;
          return n1 * y * y + 0.9375;
        }
        final y = x - 2.625 / d1;
        return n1 * y * y + 0.984375;
      case StudioEasing.elasticOut:
        if (x == 0 || x == 1) return x;
        return math.pow(2, -10 * x) * math.sin((x * 10 - 0.75) * (2 * math.pi / 3)) +
            1;
    }
  }

  static StudioEasing fromId(Object? value) {
    final raw = value?.toString() ?? '';
    for (final easing in values) {
      if (easing.id == raw) return easing;
    }
    return StudioEasing.easeInOut;
  }
}

enum StudioTransitionType {
  cut('cut', 'Cut'),
  fade('fade', 'Fade'),
  dissolve('dissolve', 'Dissolve'),
  slide('slide', 'Slide'),
  push('push', 'Push'),
  wipe('wipe', 'Wipe'),
  zoom('zoom', 'Zoom'),
  spin('spin', 'Spin'),
  blur('blur', 'Blur'),
  flash('flash', 'Flash'),
  glitch('glitch', 'Glitch'),
  maskCircle('mask_circle', 'Circle mask'),
  maskStar('mask_star', 'Star mask');

  const StudioTransitionType(this.id, this.label);

  final String id;
  final String label;

  bool get isCut => this == StudioTransitionType.cut;

  static StudioTransitionType fromId(Object? value) {
    final raw = value?.toString() ?? '';
    for (final type in values) {
      if (type.id == raw) return type;
    }
    return StudioTransitionType.cut;
  }
}

enum StudioMaskType {
  none('none', 'None'),
  rectangle('rectangle', 'Rectangle'),
  rounded('rounded', 'Rounded'),
  circle('circle', 'Circle'),
  ellipse('ellipse', 'Ellipse'),
  star('star', 'Star'),
  heart('heart', 'Heart'),
  triangle('triangle', 'Triangle');

  const StudioMaskType(this.id, this.label);

  final String id;
  final String label;

  static StudioMaskType fromId(Object? value) {
    final raw = value?.toString() ?? '';
    for (final type in values) {
      if (type.id == raw) return type;
    }
    return StudioMaskType.none;
  }
}

enum StudioShapeType {
  rectangle('rectangle', 'Rectangle'),
  rounded('rounded', 'Rounded box'),
  circle('circle', 'Circle'),
  triangle('triangle', 'Triangle'),
  star('star', 'Star'),
  heart('heart', 'Heart'),
  arrow('arrow', 'Arrow'),
  line('line', 'Line'),
  speechBubble('speech', 'Speech bubble'),
  emoji('emoji', 'Emoji');

  const StudioShapeType(this.id, this.label);

  final String id;
  final String label;

  static StudioShapeType fromId(Object? value) {
    final raw = value?.toString() ?? '';
    for (final shape in values) {
      if (shape.id == raw) return shape;
    }
    return StudioShapeType.rectangle;
  }
}

enum StudioTextAnimation {
  none('none', 'None'),
  fadeIn('fade_in', 'Fade in'),
  slideUp('slide_up', 'Slide up'),
  slideLeft('slide_left', 'Slide from right'),
  pop('pop', 'Pop'),
  typewriter('typewriter', 'Typewriter'),
  bounce('bounce', 'Bounce'),
  zoomIn('zoom_in', 'Zoom in');

  const StudioTextAnimation(this.id, this.label);

  final String id;
  final String label;

  static StudioTextAnimation fromId(Object? value) {
    final raw = value?.toString() ?? '';
    for (final animation in values) {
      if (animation.id == raw) return animation;
    }
    return StudioTextAnimation.none;
  }
}

enum StudioVoicePreset {
  natural('natural', 'Natural'),
  deep('deep', 'Deep'),
  bright('bright', 'Bright'),
  radio('radio', 'Radio'),
  telephone('telephone', 'Telephone'),
  giant('giant', 'Giant'),
  chipmunk('chipmunk', 'High'),
  robot('robot', 'Robot'),
  echo('echo', 'Echo');

  const StudioVoicePreset(this.id, this.label);

  final String id;
  final String label;

  static StudioVoicePreset fromId(Object? value) {
    final raw = value?.toString() ?? '';
    for (final preset in values) {
      if (preset.id == raw) return preset;
    }
    return StudioVoicePreset.natural;
  }
}

enum StudioLut {
  none('none', 'None'),
  cinematic('cinematic', 'Cinematic'),
  warm('warm', 'Golden hour'),
  cool('cool', 'Arctic'),
  vintage('vintage', 'Vintage film'),
  noir('noir', 'Noir'),
  vivid('vivid', 'Vivid'),
  faded('faded', 'Faded'),
  tealOrange('teal_orange', 'Teal & orange'),
  cyberpunk('cyberpunk', 'Cyberpunk');

  const StudioLut(this.id, this.label);

  final String id;
  final String label;

  static StudioLut fromId(Object? value) {
    final raw = value?.toString() ?? '';
    for (final lut in values) {
      if (lut.id == raw) return lut;
    }
    return StudioLut.none;
  }
}

enum StudioEffectType {
  blur('blur', 'Blur'),
  motionBlur('motion_blur', 'Motion blur'),
  glow('glow', 'Glow'),
  vignette('vignette', 'Vignette'),
  grain('grain', 'Film grain'),
  glitch('glitch', 'Glitch'),
  distortion('distortion', 'Distortion'),
  chromatic('chromatic', 'Chromatic aberration'),
  sharpen('sharpen', 'Sharpen'),
  denoise('denoise', 'Denoise'),
  chromaKey('chroma_key', 'Chroma key'),
  backgroundRemoval('background_removal', 'Remove background'),
  relight('relight', 'Relight'),
  portraitEnhance('portrait', 'Portrait enhance'),
  faceSmooth('face_smooth', 'Face smoothing');

  const StudioEffectType(this.id, this.label);

  final String id;
  final String label;

  bool get needsPixels =>
      this == StudioEffectType.chromaKey ||
      this == StudioEffectType.backgroundRemoval ||
      this == StudioEffectType.sharpen ||
      this == StudioEffectType.denoise ||
      this == StudioEffectType.faceSmooth;

  static StudioEffectType fromId(Object? value) {
    final raw = value?.toString() ?? '';
    for (final type in values) {
      if (type.id == raw) return type;
    }
    return StudioEffectType.glow;
  }
}

// ---------------------------------------------------------------------------
// Keyframes
// ---------------------------------------------------------------------------

class StudioKeyframe {
  const StudioKeyframe({
    required this.timeMs,
    required this.value,
    this.easing = StudioEasing.easeInOut,
  });

  /// Position inside the clip, not the timeline.
  final int timeMs;
  final double value;
  final StudioEasing easing;

  Map<String, dynamic> toMap() => {
        't': timeMs,
        'v': value,
        'e': easing.id,
      };

  factory StudioKeyframe.fromMap(Object? raw) {
    if (raw is! Map) {
      return const StudioKeyframe(timeMs: 0, value: 0);
    }
    final map = Map<String, dynamic>.from(raw);
    return StudioKeyframe(
      timeMs: _int(map['t']),
      value: _double(map['v']),
      easing: StudioEasing.fromId(map['e']),
    );
  }
}

/// Named animation curves attached to one clip.
///
/// Only the properties that were actually animated are stored, so editing a
/// clip never silently pins a property the user did not touch.
class StudioKeyframes {
  const StudioKeyframes([this.tracks = const {}]);

  final Map<String, List<StudioKeyframe>> tracks;

  static const String opacity = 'opacity';
  static const String scale = 'scale';
  static const String x = 'x';
  static const String y = 'y';
  static const String rotation = 'rotation';
  static const String volume = 'volume';
  static const String cropLeft = 'crop_left';
  static const String cropRight = 'crop_right';
  static const String cropTop = 'crop_top';
  static const String cropBottom = 'crop_bottom';
  static const String blur = 'blur_radius';

  bool get isEmpty =>
      tracks.values.every((frames) => frames.isEmpty);

  bool animates(String property) => (tracks[property] ?? const []).isNotEmpty;

  List<StudioKeyframe> framesFor(String property) =>
      tracks[property] ?? const [];

  double valueAt(String property, double fallback, int localMs) {
    final frames = tracks[property];
    if (frames == null || frames.isEmpty) return fallback;
    if (frames.length == 1) {
      return localMs >= frames.first.timeMs ? frames.first.value : fallback;
    }

    if (localMs <= frames.first.timeMs) return frames.first.value;
    if (localMs >= frames.last.timeMs) return frames.last.value;

    for (var index = 0; index < frames.length - 1; index += 1) {
      final from = frames[index];
      final to = frames[index + 1];
      if (localMs >= from.timeMs && localMs <= to.timeMs) {
        final span = to.timeMs - from.timeMs;
        if (span <= 0) return to.value;
        final progress = (localMs - from.timeMs) / span;
        return from.value +
            (to.value - from.value) * to.easing.apply(progress);
      }
    }
    return frames.last.value;
  }

  StudioKeyframes withKeyframe(
    String property,
    int localMs,
    double value,
    {StudioEasing easing = StudioEasing.easeInOut}
  ) {
    final next = Map<String, List<StudioKeyframe>>.from(tracks);
    final frames = [...(next[property] ?? const <StudioKeyframe>[])];
    frames.removeWhere((frame) => (frame.timeMs - localMs).abs() < 16);
    frames.add(StudioKeyframe(timeMs: localMs, value: value, easing: easing));
    frames.sort((a, b) => a.timeMs.compareTo(b.timeMs));
    next[property] = frames;
    return StudioKeyframes(next);
  }

  StudioKeyframes withoutProperty(String property) {
    final next = Map<String, List<StudioKeyframe>>.from(tracks);
    next.remove(property);
    return StudioKeyframes(next);
  }

  Map<String, dynamic> toMap() => {
        for (final entry in tracks.entries)
          entry.key: entry.value.map((frame) => frame.toMap()).toList(),
      };

  factory StudioKeyframes.fromMap(Object? raw) {
    if (raw is! Map) return const StudioKeyframes();
    final tracks = <String, List<StudioKeyframe>>{};
    for (final entry in raw.entries) {
      final value = entry.value;
      if (value is! List) continue;
      final frames = value
          .map(StudioKeyframe.fromMap)
          .toList()
        ..sort((a, b) => a.timeMs.compareTo(b.timeMs));
      if (frames.isNotEmpty) tracks[entry.key.toString()] = frames;
    }
    return StudioKeyframes(tracks);
  }
}

// ---------------------------------------------------------------------------
// Look: transform, crop, colour grade, effects
// ---------------------------------------------------------------------------

class StudioCrop {
  const StudioCrop({
    this.left = 0,
    this.right = 0,
    this.top = 0,
    this.bottom = 0,
  });

  final double left;
  final double right;
  final double top;
  final double bottom;

  bool get isActive => left + right + top + bottom > 0.001;

  double get widthFraction => (1 - left - right).clamp(0.05, 1.0);

  double get heightFraction => (1 - top - bottom).clamp(0.05, 1.0);

  StudioCrop copyWith({
    double? left,
    double? right,
    double? top,
    double? bottom,
  }) {
    return StudioCrop(
      left: (left ?? this.left).clamp(0.0, 0.48),
      right: (right ?? this.right).clamp(0.0, 0.48),
      top: (top ?? this.top).clamp(0.0, 0.48),
      bottom: (bottom ?? this.bottom).clamp(0.0, 0.48),
    );
  }

  Map<String, dynamic> toMap() =>
      {'l': left, 'r': right, 't': top, 'b': bottom};

  factory StudioCrop.fromMap(Object? raw) {
    if (raw is! Map) return const StudioCrop();
    final map = Map<String, dynamic>.from(raw);
    return StudioCrop(
      left: _double(map['l']).clamp(0.0, 0.48),
      right: _double(map['r']).clamp(0.0, 0.48),
      top: _double(map['t']).clamp(0.0, 0.48),
      bottom: _double(map['b']).clamp(0.0, 0.48),
    );
  }
}

/// A rectangle of the frame, in fractions of the frame.
///
/// Picture-in-picture, split screen and collage all become the same simple
/// operation: give a clip a smaller frame rectangle instead of scaling its
/// content down, so nothing overlaps and each cell keeps its own aspect.
class StudioFrameRect {
  const StudioFrameRect({
    this.left = 0,
    this.top = 0,
    this.width = 1,
    this.height = 1,
  });

  final double left;
  final double top;
  final double width;
  final double height;

  bool get isFull =>
      left == 0 && top == 0 && width == 1 && height == 1;

  StudioFrameRect copyWith({
    double? left,
    double? top,
    double? width,
    double? height,
  }) {
    return StudioFrameRect(
      left: (left ?? this.left).clamp(0.0, 0.95),
      top: (top ?? this.top).clamp(0.0, 0.95),
      width: (width ?? this.width).clamp(0.05, 1.0),
      height: (height ?? this.height).clamp(0.05, 1.0),
    );
  }

  Map<String, dynamic> toMap() => {
        'l': left,
        't': top,
        'w': width,
        'h': height,
      };

  factory StudioFrameRect.fromMap(Object? raw) {
    if (raw is! Map) return const StudioFrameRect();
    final map = Map<String, dynamic>.from(raw);
    return StudioFrameRect(
      left: _double(map['l']).clamp(0.0, 0.95),
      top: _double(map['t']).clamp(0.0, 0.95),
      width: _double(map['w'], 1).clamp(0.05, 1.0),
      height: _double(map['h'], 1).clamp(0.05, 1.0),
    );
  }
}

/// Position and shape of a clip inside the frame.
///
/// [x] and [y] are the clip's centre as a fraction of its [frame] (0.5, 0.5 is
/// dead centre), which makes picture-in-picture and split-screen arrangements
/// resolution independent.
class StudioTransform {
  const StudioTransform({
    this.x = 0.5,
    this.y = 0.5,
    this.scale = 1,
    this.rotationDeg = 0,
    this.opacity = 1,
    this.crop = const StudioCrop(),
    this.frame = const StudioFrameRect(),
    this.flipHorizontal = false,
    this.flipVertical = false,
  });

  final double x;
  final double y;
  final double scale;
  final double rotationDeg;
  final double opacity;
  final StudioCrop crop;
  final StudioFrameRect frame;
  final bool flipHorizontal;
  final bool flipVertical;

  StudioTransform copyWith({
    double? x,
    double? y,
    double? scale,
    double? rotationDeg,
    double? opacity,
    StudioCrop? crop,
    StudioFrameRect? frame,
    bool? flipHorizontal,
    bool? flipVertical,
  }) {
    return StudioTransform(
      x: x ?? this.x,
      y: y ?? this.y,
      scale: scale ?? this.scale,
      rotationDeg: rotationDeg ?? this.rotationDeg,
      opacity: (opacity ?? this.opacity).clamp(0.0, 1.0),
      crop: crop ?? this.crop,
      frame: frame ?? this.frame,
      flipHorizontal: flipHorizontal ?? this.flipHorizontal,
      flipVertical: flipVertical ?? this.flipVertical,
    );
  }

  Map<String, dynamic> toMap() => {
        'x': x,
        'y': y,
        'scale': scale,
        'rotation': rotationDeg,
        'opacity': opacity,
        'crop': crop.toMap(),
        'frame': frame.toMap(),
        'flipH': flipHorizontal,
        'flipV': flipVertical,
      };

  factory StudioTransform.fromMap(Object? raw) {
    if (raw is! Map) return const StudioTransform();
    final map = Map<String, dynamic>.from(raw);
    return StudioTransform(
      x: _double(map['x'], 0.5),
      y: _double(map['y'], 0.5),
      scale: _double(map['scale'], 1).clamp(0.02, 12.0),
      rotationDeg: _double(map['rotation']),
      opacity: _double(map['opacity'], 1).clamp(0.0, 1.0),
      crop: StudioCrop.fromMap(map['crop']),
      frame: StudioFrameRect.fromMap(map['frame']),
      flipHorizontal: map['flipH'] == true,
      flipVertical: map['flipV'] == true,
    );
  }
}

/// Colour controls that can be folded into a single 4×5 colour matrix.
class StudioColorGrade {
  const StudioColorGrade({
    this.brightness = 0,
    this.contrast = 0,
    this.saturation = 0,
    this.exposure = 0,
    this.temperature = 0,
    this.tint = 0,
    this.highlights = 0,
    this.shadows = 0,
    this.fade = 0,
    this.lut = StudioLut.none,
  });

  /// All values are -1..1 except [fade] (0..1).
  final double brightness;
  final double contrast;
  final double saturation;
  final double exposure;
  final double temperature;
  final double tint;
  final double highlights;
  final double shadows;
  final double fade;
  final StudioLut lut;

  bool get isNeutral =>
      brightness == 0 &&
      contrast == 0 &&
      saturation == 0 &&
      exposure == 0 &&
      temperature == 0 &&
      tint == 0 &&
      highlights == 0 &&
      shadows == 0 &&
      fade == 0 &&
      lut == StudioLut.none;

  StudioColorGrade copyWith({
    double? brightness,
    double? contrast,
    double? saturation,
    double? exposure,
    double? temperature,
    double? tint,
    double? highlights,
    double? shadows,
    double? fade,
    StudioLut? lut,
  }) {
    return StudioColorGrade(
      brightness: (brightness ?? this.brightness).clamp(-1.0, 1.0),
      contrast: (contrast ?? this.contrast).clamp(-1.0, 1.0),
      saturation: (saturation ?? this.saturation).clamp(-1.0, 1.0),
      exposure: (exposure ?? this.exposure).clamp(-1.0, 1.0),
      temperature: (temperature ?? this.temperature).clamp(-1.0, 1.0),
      tint: (tint ?? this.tint).clamp(-1.0, 1.0),
      highlights: (highlights ?? this.highlights).clamp(-1.0, 1.0),
      shadows: (shadows ?? this.shadows).clamp(-1.0, 1.0),
      fade: (fade ?? this.fade).clamp(0.0, 1.0),
      lut: lut ?? this.lut,
    );
  }

  Map<String, dynamic> toMap() => {
        'brightness': brightness,
        'contrast': contrast,
        'saturation': saturation,
        'exposure': exposure,
        'temperature': temperature,
        'tint': tint,
        'highlights': highlights,
        'shadows': shadows,
        'fade': fade,
        'lut': lut.id,
      };

  factory StudioColorGrade.fromMap(Object? raw) {
    if (raw is! Map) return const StudioColorGrade();
    final map = Map<String, dynamic>.from(raw);
    return StudioColorGrade(
      brightness: _double(map['brightness']).clamp(-1.0, 1.0),
      contrast: _double(map['contrast']).clamp(-1.0, 1.0),
      saturation: _double(map['saturation']).clamp(-1.0, 1.0),
      exposure: _double(map['exposure']).clamp(-1.0, 1.0),
      temperature: _double(map['temperature']).clamp(-1.0, 1.0),
      tint: _double(map['tint']).clamp(-1.0, 1.0),
      highlights: _double(map['highlights']).clamp(-1.0, 1.0),
      shadows: _double(map['shadows']).clamp(-1.0, 1.0),
      fade: _double(map['fade']).clamp(0.0, 1.0),
      lut: StudioLut.fromId(map['lut']),
    );
  }
}

class StudioEffect {
  const StudioEffect({
    required this.type,
    this.amount = 0.5,
    this.enabled = true,
    this.color = 0xFF00B140,
    this.tolerance = 0.32,
  });

  final StudioEffectType type;

  /// 0..1 strength. Each effect maps this onto its own useful range.
  final double amount;
  final bool enabled;

  /// Key colour for chroma key / background removal.
  final int color;

  /// How far from [color] still counts as background, 0..1.
  final double tolerance;

  StudioEffect copyWith({
    double? amount,
    bool? enabled,
    int? color,
    double? tolerance,
  }) {
    return StudioEffect(
      type: type,
      amount: (amount ?? this.amount).clamp(0.0, 1.0),
      enabled: enabled ?? this.enabled,
      color: color ?? this.color,
      tolerance: (tolerance ?? this.tolerance).clamp(0.01, 1.0),
    );
  }

  Map<String, dynamic> toMap() => {
        'type': type.id,
        'amount': amount,
        'enabled': enabled,
        'color': color,
        'tolerance': tolerance,
      };

  factory StudioEffect.fromMap(Object? raw) {
    if (raw is! Map) {
      return const StudioEffect(type: StudioEffectType.glow);
    }
    final map = Map<String, dynamic>.from(raw);
    return StudioEffect(
      type: StudioEffectType.fromId(map['type']),
      amount: _double(map['amount'], 0.5).clamp(0.0, 1.0),
      enabled: map['enabled'] != false,
      color: _int(map['color'], 0xFF00B140),
      tolerance: _double(map['tolerance'], 0.32).clamp(0.01, 1.0),
    );
  }
}

class StudioTransition {
  const StudioTransition({
    this.type = StudioTransitionType.cut,
    this.durationMs = 500,
  });

  final StudioTransitionType type;

  /// Never longer than a third of the clip, applied by the renderer.
  final int durationMs;

  StudioTransition copyWith({StudioTransitionType? type, int? durationMs}) {
    return StudioTransition(
      type: type ?? this.type,
      durationMs: (durationMs ?? this.durationMs).clamp(60, 2000),
    );
  }

  Map<String, dynamic> toMap() => {'type': type.id, 'durationMs': durationMs};

  factory StudioTransition.fromMap(Object? raw) {
    if (raw is! Map) return const StudioTransition();
    final map = Map<String, dynamic>.from(raw);
    return StudioTransition(
      type: StudioTransitionType.fromId(map['type']),
      durationMs: _int(map['durationMs'], 500).clamp(60, 2000),
    );
  }
}

class StudioMask {
  const StudioMask({this.type = StudioMaskType.none, this.roundness = 0.12});

  final StudioMaskType type;
  final double roundness;

  bool get isActive => type != StudioMaskType.none;

  StudioMask copyWith({StudioMaskType? type, double? roundness}) =>
      StudioMask(
        type: type ?? this.type,
        roundness: roundness ?? this.roundness,
      );

  Map<String, dynamic> toMap() => {'type': type.id, 'roundness': roundness};

  factory StudioMask.fromMap(Object? raw) {
    if (raw is! Map) return const StudioMask();
    final map = Map<String, dynamic>.from(raw);
    return StudioMask(
      type: StudioMaskType.fromId(map['type']),
      roundness: _double(map['roundness'], 0.12),
    );
  }
}

// ---------------------------------------------------------------------------
// Text, shapes, audio
// ---------------------------------------------------------------------------

class StudioTextSpec {
  const StudioTextSpec({
    this.text = 'Your text',
    this.fontFamily = '',
    this.fontSize = 42,
    this.color = 0xFFFFFFFF,
    this.bold = true,
    this.italic = false,
    this.underline = false,
    this.align = 'center',
    this.letterSpacing = 0,
    this.lineHeight = 1.2,
    this.background = 0x00000000,
    this.outlineColor = 0xFF000000,
    this.outlineWidth = 0,
    this.shadow = true,
    this.uppercase = false,
    this.maxWidth = 0.9,
    this.animation = StudioTextAnimation.fadeIn,
  });

  final String text;
  final String fontFamily;
  final double fontSize;
  final int color;
  final bool bold;
  final bool italic;
  final bool underline;

  /// 'left' | 'center' | 'right'.
  final String align;
  final double letterSpacing;
  final double lineHeight;
  final int background;
  final int outlineColor;
  final double outlineWidth;
  final bool shadow;
  final bool uppercase;

  /// Fraction of the frame width the block may occupy.
  final double maxWidth;
  final StudioTextAnimation animation;

  String get displayText => uppercase ? text.toUpperCase() : text;

  StudioTextSpec copyWith({
    String? text,
    String? fontFamily,
    double? fontSize,
    int? color,
    bool? bold,
    bool? italic,
    bool? underline,
    String? align,
    double? letterSpacing,
    double? lineHeight,
    int? background,
    int? outlineColor,
    double? outlineWidth,
    bool? shadow,
    bool? uppercase,
    double? maxWidth,
    StudioTextAnimation? animation,
  }) {
    return StudioTextSpec(
      text: text ?? this.text,
      fontFamily: fontFamily ?? this.fontFamily,
      fontSize: (fontSize ?? this.fontSize).clamp(8.0, 220.0),
      color: color ?? this.color,
      bold: bold ?? this.bold,
      italic: italic ?? this.italic,
      underline: underline ?? this.underline,
      align: align ?? this.align,
      letterSpacing:
          (letterSpacing ?? this.letterSpacing).clamp(-10.0, 40.0),
      lineHeight: (lineHeight ?? this.lineHeight).clamp(0.7, 3.0),
      background: background ?? this.background,
      outlineColor: outlineColor ?? this.outlineColor,
      outlineWidth: (outlineWidth ?? this.outlineWidth).clamp(0.0, 12.0),
      shadow: shadow ?? this.shadow,
      uppercase: uppercase ?? this.uppercase,
      maxWidth: (maxWidth ?? this.maxWidth).clamp(0.2, 1.0),
      animation: animation ?? this.animation,
    );
  }

  Map<String, dynamic> toMap() => {
        'text': text,
        'font': fontFamily,
        'size': fontSize,
        'color': color,
        'bold': bold,
        'italic': italic,
        'underline': underline,
        'align': align,
        'letterSpacing': letterSpacing,
        'lineHeight': lineHeight,
        'background': background,
        'outlineColor': outlineColor,
        'outlineWidth': outlineWidth,
        'shadow': shadow,
        'uppercase': uppercase,
        'maxWidth': maxWidth,
        'animation': animation.id,
      };

  factory StudioTextSpec.fromMap(Object? raw) {
    if (raw is! Map) return const StudioTextSpec();
    final map = Map<String, dynamic>.from(raw);
    return StudioTextSpec(
      text: (map['text'] ?? 'Your text').toString(),
      fontFamily: (map['font'] ?? '').toString(),
      fontSize: _double(map['size'], 42).clamp(8.0, 220.0),
      color: _int(map['color'], 0xFFFFFFFF),
      bold: map['bold'] != false,
      italic: map['italic'] == true,
      underline: map['underline'] == true,
      align: (map['align'] ?? 'center').toString(),
      letterSpacing: _double(map['letterSpacing']),
      lineHeight: _double(map['lineHeight'], 1.2),
      background: _int(map['background'], 0x00000000),
      outlineColor: _int(map['outlineColor'], 0xFF000000),
      outlineWidth: _double(map['outlineWidth']),
      shadow: map['shadow'] != false,
      uppercase: map['uppercase'] == true,
      maxWidth: _double(map['maxWidth'], 0.9).clamp(0.2, 1.0),
      animation: StudioTextAnimation.fromId(map['animation']),
    );
  }
}

class StudioShapeSpec {
  const StudioShapeSpec({
    this.type = StudioShapeType.rectangle,
    this.color = 0xFFFFFFFF,
    this.strokeOnly = false,
    this.strokeWidth = 3,
    this.emoji = '⭐',
  });

  final StudioShapeType type;
  final int color;
  final bool strokeOnly;
  final double strokeWidth;
  final String emoji;

  StudioShapeSpec copyWith({
    StudioShapeType? type,
    int? color,
    bool? strokeOnly,
    double? strokeWidth,
    String? emoji,
  }) {
    return StudioShapeSpec(
      type: type ?? this.type,
      color: color ?? this.color,
      strokeOnly: strokeOnly ?? this.strokeOnly,
      strokeWidth: strokeWidth ?? this.strokeWidth,
      emoji: emoji ?? this.emoji,
    );
  }

  Map<String, dynamic> toMap() => {
        'type': type.id,
        'color': color,
        'strokeOnly': strokeOnly,
        'strokeWidth': strokeWidth,
        'emoji': emoji,
      };

  factory StudioShapeSpec.fromMap(Object? raw) {
    if (raw is! Map) return const StudioShapeSpec();
    final map = Map<String, dynamic>.from(raw);
    return StudioShapeSpec(
      type: StudioShapeType.fromId(map['type']),
      color: _int(map['color'], 0xFFFFFFFF),
      strokeOnly: map['strokeOnly'] == true,
      strokeWidth: _double(map['strokeWidth'], 3),
      emoji: (map['emoji'] ?? '⭐').toString(),
    );
  }
}

class StudioAudioSpec {
  const StudioAudioSpec({
    this.volume = 1,
    this.fadeInMs = 0,
    this.fadeOutMs = 0,
    this.pan = 0,
    this.pitchSemitones = 0,
    this.eqLowDb = 0,
    this.eqMidDb = 0,
    this.eqHighDb = 0,
    this.highPassHz = 0,
    this.lowPassHz = 0,
    this.noiseGateDb = -60,
    this.voicePreset = StudioVoicePreset.natural,
    this.syncToBeat = false,
  });

  final double volume;
  final int fadeInMs;
  final int fadeOutMs;

  /// -1 left .. 1 right.
  final double pan;
  final double pitchSemitones;

  /// Shelving/peaking gains in dB, -18..18.
  final double eqLowDb;
  final double eqMidDb;
  final double eqHighDb;

  /// 0 disables the filter.
  final double highPassHz;
  final double lowPassHz;

  /// Samples below this level are pulled down; 0 disables the gate.
  final double noiseGateDb;
  final StudioVoicePreset voicePreset;

  /// Keeps the clip's start on the nearest detected beat.
  final bool syncToBeat;

  bool get isNeutral =>
      volume == 1 &&
      pitchSemitones == 0 &&
      eqLowDb == 0 &&
      eqMidDb == 0 &&
      eqHighDb == 0 &&
      highPassHz == 0 &&
      lowPassHz == 0 &&
      voicePreset == StudioVoicePreset.natural &&
      noiseGateDb <= -60;

  StudioAudioSpec copyWith({
    double? volume,
    int? fadeInMs,
    int? fadeOutMs,
    double? pan,
    double? pitchSemitones,
    double? eqLowDb,
    double? eqMidDb,
    double? eqHighDb,
    double? highPassHz,
    double? lowPassHz,
    double? noiseGateDb,
    StudioVoicePreset? voicePreset,
    bool? syncToBeat,
  }) {
    return StudioAudioSpec(
      volume: (volume ?? this.volume).clamp(0.0, 2.0),
      fadeInMs: (fadeInMs ?? this.fadeInMs).clamp(0, 20000),
      fadeOutMs: (fadeOutMs ?? this.fadeOutMs).clamp(0, 20000),
      pan: (pan ?? this.pan).clamp(-1.0, 1.0),
      pitchSemitones:
          (pitchSemitones ?? this.pitchSemitones).clamp(-12.0, 12.0),
      eqLowDb: (eqLowDb ?? this.eqLowDb).clamp(-18.0, 18.0),
      eqMidDb: (eqMidDb ?? this.eqMidDb).clamp(-18.0, 18.0),
      eqHighDb: (eqHighDb ?? this.eqHighDb).clamp(-18.0, 18.0),
      highPassHz: (highPassHz ?? this.highPassHz).clamp(0.0, 12000.0),
      lowPassHz: (lowPassHz ?? this.lowPassHz).clamp(0.0, 20000.0),
      noiseGateDb: (noiseGateDb ?? this.noiseGateDb).clamp(-80.0, 0.0),
      voicePreset: voicePreset ?? this.voicePreset,
      syncToBeat: syncToBeat ?? this.syncToBeat,
    );
  }

  Map<String, dynamic> toMap() => {
        'volume': volume,
        'fadeInMs': fadeInMs,
        'fadeOutMs': fadeOutMs,
        'pan': pan,
        'pitch': pitchSemitones,
        'eqLow': eqLowDb,
        'eqMid': eqMidDb,
        'eqHigh': eqHighDb,
        'highPass': highPassHz,
        'lowPass': lowPassHz,
        'gate': noiseGateDb,
        'voice': voicePreset.id,
        'syncToBeat': syncToBeat,
      };

  factory StudioAudioSpec.fromMap(Object? raw) {
    if (raw is! Map) return const StudioAudioSpec();
    final map = Map<String, dynamic>.from(raw);
    return StudioAudioSpec(
      volume: _double(map['volume'], 1).clamp(0.0, 2.0),
      fadeInMs: _int(map['fadeInMs']),
      fadeOutMs: _int(map['fadeOutMs']),
      pan: _double(map['pan']).clamp(-1.0, 1.0),
      pitchSemitones: _double(map['pitch']).clamp(-12.0, 12.0),
      eqLowDb: _double(map['eqLow']).clamp(-18.0, 18.0),
      eqMidDb: _double(map['eqMid']).clamp(-18.0, 18.0),
      eqHighDb: _double(map['eqHigh']).clamp(-18.0, 18.0),
      highPassHz: _double(map['highPass']).clamp(0.0, 12000.0),
      lowPassHz: _double(map['lowPass']).clamp(0.0, 20000.0),
      noiseGateDb: _double(map['gate'], -60).clamp(-80.0, 0.0),
      voicePreset: StudioVoicePreset.fromId(map['voice']),
      syncToBeat: map['syncToBeat'] == true,
    );
  }
}

// ---------------------------------------------------------------------------
// Clips and tracks
// ---------------------------------------------------------------------------

class StudioClip {
  const StudioClip({
    required this.id,
    required this.kind,
    this.name = '',
    this.assetId = '',
    required this.startMs,
    required this.durationMs,
    this.trimStartMs = 0,
    this.speed = 1,
    this.reversed = false,
    this.transform = const StudioTransform(),
    this.keyframes = const StudioKeyframes(),
    this.grade = const StudioColorGrade(),
    this.effects = const [],
    this.transitionIn = const StudioTransition(),
    this.text = const StudioTextSpec(),
    this.shape = const StudioShapeSpec(),
    this.audio = const StudioAudioSpec(),
    this.mask = const StudioMask(),
    this.groupId = '',
    this.locked = false,
  });

  final String id;
  final StudioClipKind kind;
  final String name;
  final String assetId;

  /// Timeline position.
  final int startMs;

  /// Timeline length. The amount of source consumed is
  /// `durationMs * speed`.
  final int durationMs;

  /// Offset into the source media.
  final int trimStartMs;
  final double speed;
  final bool reversed;

  final StudioTransform transform;
  final StudioKeyframes keyframes;
  final StudioColorGrade grade;
  final List<StudioEffect> effects;
  final StudioTransition transitionIn;

  final StudioTextSpec text;
  final StudioShapeSpec shape;
  final StudioAudioSpec audio;
  final StudioMask mask;

  /// Clips sharing a non-empty group id move and select together.
  final String groupId;

  final bool locked;

  int get endMs => startMs + durationMs;

  bool get isAudio => kind.isAudio;

  bool get hasPixelEffects =>
      effects.any((effect) => effect.enabled && effect.type.needsPixels);

  StudioEffect? effect(StudioEffectType type) {
    for (final effect in effects) {
      if (effect.type == type && effect.enabled) return effect;
    }
    return null;
  }

  /// Source position for a timeline time inside this clip.
  int sourceTimeAt(int timeMs) {
    final local = (timeMs - startMs).clamp(0, durationMs);
    final offset = reversed ? (durationMs - local) : local;
    return trimStartMs + (offset * speed).round();
  }

  double opacityAt(int localMs) =>
      keyframes.valueAt(StudioKeyframes.opacity, transform.opacity, localMs);

  double scaleAt(int localMs) =>
      keyframes.valueAt(StudioKeyframes.scale, transform.scale, localMs);

  double xAt(int localMs) =>
      keyframes.valueAt(StudioKeyframes.x, transform.x, localMs);

  double yAt(int localMs) =>
      keyframes.valueAt(StudioKeyframes.y, transform.y, localMs);

  double rotationAt(int localMs) => keyframes.valueAt(
        StudioKeyframes.rotation,
        transform.rotationDeg,
        localMs,
      );

  double volumeAt(int localMs) =>
      keyframes.valueAt(StudioKeyframes.volume, audio.volume, localMs);

  StudioClip copyWith({
    String? id,
    StudioClipKind? kind,
    String? name,
    String? assetId,
    int? startMs,
    int? durationMs,
    int? trimStartMs,
    double? speed,
    bool? reversed,
    StudioTransform? transform,
    StudioKeyframes? keyframes,
    StudioColorGrade? grade,
    List<StudioEffect>? effects,
    StudioTransition? transitionIn,
    StudioTextSpec? text,
    StudioShapeSpec? shape,
    StudioAudioSpec? audio,
    StudioMask? mask,
    String? groupId,
    bool? locked,
  }) {
    return StudioClip(
      id: id ?? this.id,
      kind: kind ?? this.kind,
      name: name ?? this.name,
      assetId: assetId ?? this.assetId,
      startMs: math.max(0, startMs ?? this.startMs),
      durationMs: math.max(StudioClipLimits.minDurationMs,
          durationMs ?? this.durationMs),
      trimStartMs: math.max(0, trimStartMs ?? this.trimStartMs),
      speed: (speed ?? this.speed).clamp(0.1, 8.0),
      reversed: reversed ?? this.reversed,
      transform: transform ?? this.transform,
      keyframes: keyframes ?? this.keyframes,
      grade: grade ?? this.grade,
      effects: effects ?? this.effects,
      transitionIn: transitionIn ?? this.transitionIn,
      text: text ?? this.text,
      shape: shape ?? this.shape,
      audio: audio ?? this.audio,
      mask: mask ?? this.mask,
      groupId: groupId ?? this.groupId,
      locked: locked ?? this.locked,
    );
  }

  Map<String, dynamic> toMap() => {
        'id': id,
        'kind': kind.id,
        'name': name,
        'assetId': assetId,
        'startMs': startMs,
        'durationMs': durationMs,
        'trimStartMs': trimStartMs,
        'speed': speed,
        'reversed': reversed,
        'transform': transform.toMap(),
        'keyframes': keyframes.toMap(),
        'grade': grade.toMap(),
        'effects': effects.map((effect) => effect.toMap()).toList(),
        'transition': transitionIn.toMap(),
        'text': text.toMap(),
        'shape': shape.toMap(),
        'audio': audio.toMap(),
        'mask': mask.toMap(),
        'groupId': groupId,
        'locked': locked,
      };

  factory StudioClip.fromMap(Object? raw) {
    final map = raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};
    final effects = map['effects'];
    return StudioClip(
      id: (map['id'] ?? '').toString(),
      kind: StudioClipKind.fromId(map['kind']),
      name: (map['name'] ?? '').toString(),
      assetId: (map['assetId'] ?? '').toString(),
      startMs: math.max(0, _int(map['startMs'])),
      durationMs: math.max(
        StudioClipLimits.minDurationMs,
        _int(map['durationMs'], 3000),
      ),
      trimStartMs: math.max(0, _int(map['trimStartMs'])),
      speed: _double(map['speed'], 1).clamp(0.1, 8.0),
      reversed: map['reversed'] == true,
      transform: StudioTransform.fromMap(map['transform']),
      keyframes: StudioKeyframes.fromMap(map['keyframes']),
      grade: StudioColorGrade.fromMap(map['grade']),
      effects: effects is List
          ? effects.map(StudioEffect.fromMap).toList()
          : const [],
      transitionIn: StudioTransition.fromMap(map['transition']),
      text: StudioTextSpec.fromMap(map['text']),
      shape: StudioShapeSpec.fromMap(map['shape']),
      audio: StudioAudioSpec.fromMap(map['audio']),
      mask: StudioMask.fromMap(map['mask']),
      groupId: (map['groupId'] ?? '').toString(),
      locked: map['locked'] == true,
    );
  }
}

class StudioClipLimits {
  const StudioClipLimits._();

  static const int minDurationMs = 100;
  static const int maxDurationMs = 60 * 60 * 1000;
}

class StudioTrack {
  const StudioTrack({
    required this.id,
    required this.kind,
    required this.name,
    this.clips = const [],
    this.locked = false,
    this.visible = true,
    this.muted = false,
    this.volume = 1,
    this.height = 58,
  });

  final String id;
  final StudioTrackKind kind;
  final String name;
  final List<StudioClip> clips;
  final bool locked;
  final bool visible;
  final bool muted;
  final double volume;
  final double height;

  bool get isAudio => kind.isAudio;

  StudioTrack copyWith({
    String? id,
    StudioTrackKind? kind,
    String? name,
    List<StudioClip>? clips,
    bool? locked,
    bool? visible,
    bool? muted,
    double? volume,
    double? height,
  }) {
    return StudioTrack(
      id: id ?? this.id,
      kind: kind ?? this.kind,
      name: name ?? this.name,
      clips: clips ?? this.clips,
      locked: locked ?? this.locked,
      visible: visible ?? this.visible,
      muted: muted ?? this.muted,
      volume: (volume ?? this.volume).clamp(0.0, 2.0),
      height: height ?? this.height,
    );
  }

  /// Clips in timeline order.
  List<StudioClip> get ordered {
    final copy = [...clips]..sort((a, b) => a.startMs.compareTo(b.startMs));
    return copy;
  }

  StudioClip? clipAt(int timeMs) {
    for (final clip in clips) {
      if (timeMs >= clip.startMs && timeMs < clip.endMs) return clip;
    }
    return null;
  }

  Map<String, dynamic> toMap() => {
        'id': id,
        'kind': kind.id,
        'name': name,
        'locked': locked,
        'visible': visible,
        'muted': muted,
        'volume': volume,
        'height': height,
        'clips': clips.map((clip) => clip.toMap()).toList(),
      };

  factory StudioTrack.fromMap(Object? raw) {
    final map = raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};
    final rawClips = map['clips'];
    return StudioTrack(
      id: (map['id'] ?? '').toString(),
      kind: StudioTrackKind.fromId(map['kind']),
      name: (map['name'] ?? 'Track').toString(),
      clips: rawClips is List
          ? rawClips.map(StudioClip.fromMap).toList()
          : const [],
      locked: map['locked'] == true,
      visible: map['visible'] != false,
      muted: map['muted'] == true,
      volume: _double(map['volume'], 1).clamp(0.0, 2.0),
      height: _double(map['height'], 58).clamp(36.0, 140.0),
    );
  }
}

class StudioMarker {
  const StudioMarker({required this.timeMs, this.label = 'Marker'});

  final int timeMs;
  final String label;

  Map<String, dynamic> toMap() => {'timeMs': timeMs, 'label': label};

  factory StudioMarker.fromMap(Object? raw) {
    if (raw is! Map) return const StudioMarker(timeMs: 0);
    final map = Map<String, dynamic>.from(raw);
    return StudioMarker(
      timeMs: _int(map['timeMs']),
      label: (map['label'] ?? 'Marker').toString(),
    );
  }
}

class StudioExportSettings {
  const StudioExportSettings({
    this.width = 1920,
    this.height = 1080,
    this.fps = 30,
    this.videoKbps = 8000,
    this.audioKbps = 160,
    this.includeAudio = true,
    this.qualityLabel = '1080p',
  });

  final int width;
  final int height;
  final int fps;
  final int videoKbps;
  final int audioKbps;
  final bool includeAudio;
  final String qualityLabel;

  int estimatedBytes(int durationMs) {
    final seconds = durationMs / 1000;
    return (seconds * (videoKbps + (includeAudio ? audioKbps : 0)) * 1000 / 8)
        .round();
  }

  StudioExportSettings copyWith({
    int? width,
    int? height,
    int? fps,
    int? videoKbps,
    int? audioKbps,
    bool? includeAudio,
    String? qualityLabel,
  }) {
    return StudioExportSettings(
      width: width ?? this.width,
      height: height ?? this.height,
      fps: fps ?? this.fps,
      videoKbps: videoKbps ?? this.videoKbps,
      audioKbps: audioKbps ?? this.audioKbps,
      includeAudio: includeAudio ?? this.includeAudio,
      qualityLabel: qualityLabel ?? this.qualityLabel,
    );
  }

  Map<String, dynamic> toMap() => {
        'width': width,
        'height': height,
        'fps': fps,
        'videoKbps': videoKbps,
        'audioKbps': audioKbps,
        'includeAudio': includeAudio,
        'qualityLabel': qualityLabel,
      };

  factory StudioExportSettings.fromMap(Object? raw) {
    if (raw is! Map) return const StudioExportSettings();
    final map = Map<String, dynamic>.from(raw);
    return StudioExportSettings(
      width: _int(map['width'], 1920),
      height: _int(map['height'], 1080),
      fps: _int(map['fps'], 30),
      videoKbps: _int(map['videoKbps'], 8000),
      audioKbps: _int(map['audioKbps'], 160),
      includeAudio: map['includeAudio'] != false,
      qualityLabel: (map['qualityLabel'] ?? '1080p').toString(),
    );
  }
}

class StudioExportRecord {
  const StudioExportRecord({
    required this.path,
    required this.width,
    required this.height,
    required this.fps,
    required this.durationMs,
    required this.sizeBytes,
    required this.hasAudio,
    required this.finishedAt,
    this.savedTo = '',
  });

  final String path;
  final int width;
  final int height;
  final int fps;
  final int durationMs;
  final int sizeBytes;
  final bool hasAudio;
  final DateTime finishedAt;
  final String savedTo;

  Map<String, dynamic> toMap() => {
        'path': path,
        'width': width,
        'height': height,
        'fps': fps,
        'durationMs': durationMs,
        'sizeBytes': sizeBytes,
        'hasAudio': hasAudio,
        'finishedAt': finishedAt.millisecondsSinceEpoch,
        'savedTo': savedTo,
      };

  factory StudioExportRecord.fromMap(Object? raw) {
    if (raw is! Map) {
      return StudioExportRecord(
        path: '',
        width: 0,
        height: 0,
        fps: 0,
        durationMs: 0,
        sizeBytes: 0,
        hasAudio: false,
        finishedAt: DateTime.fromMillisecondsSinceEpoch(0),
      );
    }
    final map = Map<String, dynamic>.from(raw);
    return StudioExportRecord(
      path: (map['path'] ?? '').toString(),
      width: _int(map['width']),
      height: _int(map['height']),
      fps: _int(map['fps']),
      durationMs: _int(map['durationMs']),
      sizeBytes: _int(map['sizeBytes']),
      hasAudio: map['hasAudio'] == true,
      finishedAt: DateTime.fromMillisecondsSinceEpoch(
        _int(map['finishedAt']),
      ),
      savedTo: (map['savedTo'] ?? '').toString(),
    );
  }
}

// ---------------------------------------------------------------------------
// Project
// ---------------------------------------------------------------------------

class StudioProject {
  const StudioProject({
    required this.id,
    required this.name,
    required this.tracks,
    this.assets = const [],
    this.markers = const [],
    this.width = 1920,
    this.height = 1080,
    this.fps = 30,
    this.backgroundColor = 0xFF000000,
    this.exportSettings = const StudioExportSettings(),
    this.exports = const [],
    this.createdAt,
    this.updatedAt,
    this.sourceMovieId = '',
    this.version = 1,
  });

  final String id;
  final String name;
  final List<StudioTrack> tracks;
  final List<StudioAsset> assets;
  final List<StudioMarker> markers;
  final int width;
  final int height;
  final int fps;
  final int backgroundColor;
  final StudioExportSettings exportSettings;
  final List<StudioExportRecord> exports;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  /// Set when the project was created from AI Movie Studio scenes.
  final String sourceMovieId;

  /// Bumped by every structural edit so caches can tell when to rebuild.
  final int version;

  double get aspectRatio => height <= 0 ? 16 / 9 : width / height;

  /// Timeline length: the end of the last clip on any track.
  int get durationMs {
    var end = 0;
    for (final track in tracks) {
      for (final clip in track.clips) {
        if (clip.endMs > end) end = clip.endMs;
      }
    }
    return end;
  }

  bool get isEmpty => tracks.every((track) => track.clips.isEmpty);

  /// True when exporting the audio would produce sound.
  ///
  /// An imported video carries its own sound, and [StudioAudioEngine] mixes it
  /// like any audio clip. Counting only audio clips here made a project whose
  /// only sound was on a video export silently.
  bool get hasAudio => tracks.any(
        (track) => track.clips.any(
          (clip) =>
              clip.kind.isAudio ||
              (clip.kind == StudioClipKind.video &&
                  (assetFor(clip.assetId)?.hasAudio ?? true)),
        ),
      );

  int get clipCount =>
      tracks.fold<int>(0, (total, track) => total + track.clips.length);

  StudioAsset? assetFor(String id) {
    for (final asset in assets) {
      if (asset.id == id) return asset;
    }
    return null;
  }

  StudioTrack? trackById(String id) {
    for (final track in tracks) {
      if (track.id == id) return track;
    }
    return null;
  }

  StudioClip? clipById(String id) {
    for (final track in tracks) {
      for (final clip in track.clips) {
        if (clip.id == id) return clip;
      }
    }
    return null;
  }

  StudioTrack? trackOfClip(String clipId) {
    for (final track in tracks) {
      for (final clip in track.clips) {
        if (clip.id == clipId) return track;
      }
    }
    return null;
  }

  /// Every clip in the project, bottom track first.
  List<StudioClip> get allClips => [
        for (final track in tracks)
          ...track.ordered,
      ];

  List<StudioAsset> get missingAssets =>
      assets.where((asset) => asset.missing).toList();

  StudioProject copyWith({
    String? id,
    String? name,
    List<StudioTrack>? tracks,
    List<StudioAsset>? assets,
    List<StudioMarker>? markers,
    int? width,
    int? height,
    int? fps,
    int? backgroundColor,
    StudioExportSettings? exportSettings,
    List<StudioExportRecord>? exports,
    DateTime? createdAt,
    DateTime? updatedAt,
    String? sourceMovieId,
    int? version,
  }) {
    return StudioProject(
      id: id ?? this.id,
      name: name ?? this.name,
      tracks: tracks ?? this.tracks,
      assets: assets ?? this.assets,
      markers: markers ?? this.markers,
      width: width ?? this.width,
      height: height ?? this.height,
      fps: fps ?? this.fps,
      backgroundColor: backgroundColor ?? this.backgroundColor,
      exportSettings: exportSettings ?? this.exportSettings,
      exports: exports ?? this.exports,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      sourceMovieId: sourceMovieId ?? this.sourceMovieId,
      version: version ?? this.version,
    );
  }

  /// Replaces one track, keeping track order.
  StudioProject withTrack(StudioTrack track) {
    final next = <StudioTrack>[];
    var replaced = false;
    for (final existing in tracks) {
      if (existing.id == track.id) {
        next.add(track);
        replaced = true;
      } else {
        next.add(existing);
      }
    }
    if (!replaced) next.add(track);
    return copyWith(tracks: next);
  }

  StudioProject withClip(StudioClip clip) {
    final track = trackOfClip(clip.id);
    if (track == null) return this;
    final clips = [
      for (final existing in track.clips)
        if (existing.id == clip.id) clip else existing,
    ];
    return withTrack(track.copyWith(clips: clips));
  }

  StudioProject removeClip(String clipId) {
    final track = trackOfClip(clipId);
    if (track == null) return this;
    return withTrack(
      track.copyWith(
        clips: track.clips.where((clip) => clip.id != clipId).toList(),
      ),
    );
  }

  StudioProject removeClips(Set<String> clipIds) {
    if (clipIds.isEmpty) return this;
    return copyWith(
      tracks: [
        for (final track in tracks)
          track.copyWith(
            clips: track.clips
                .where((clip) => !clipIds.contains(clip.id))
                .toList(),
          ),
      ],
    );
  }

  /// Adds a track after the last track of the same family.
  StudioProject addTrack(StudioTrack track) {
    final next = [...tracks];
    final index = next.lastIndexWhere((item) => item.isAudio == track.isAudio);
    next.insert(index < 0 ? next.length : index + 1, track);
    return copyWith(tracks: next);
  }

  StudioProject sortMarkers() {
    final next = [...markers]..sort((a, b) => a.timeMs.compareTo(b.timeMs));
    return copyWith(markers: next);
  }

  Map<String, dynamic> toMap() => {
        'id': id,
        'name': name,
        'tracks': tracks.map((track) => track.toMap()).toList(),
        'assets': assets.map((asset) => asset.toMap()).toList(),
        'markers': markers.map((marker) => marker.toMap()).toList(),
        'width': width,
        'height': height,
        'fps': fps,
        'background': backgroundColor,
        'exportSettings': exportSettings.toMap(),
        'exports': exports.map((record) => record.toMap()).toList(),
        'createdAt': createdAt?.millisecondsSinceEpoch ?? 0,
        'updatedAt': updatedAt?.millisecondsSinceEpoch ?? 0,
        'sourceMovieId': sourceMovieId,
        'version': version,
      };

  factory StudioProject.fromMap(Object? raw) {
    final map = raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};
    final rawTracks = map['tracks'];
    final rawAssets = map['assets'];
    final rawMarkers = map['markers'];
    final rawExports = map['exports'];

    final created = _int(map['createdAt']);
    final updated = _int(map['updatedAt']);

    return StudioProject(
      id: (map['id'] ?? '').toString(),
      name: (map['name'] ?? 'Untitled project').toString(),
      tracks: rawTracks is List
          ? rawTracks.map(StudioTrack.fromMap).toList()
          : const [],
      assets: rawAssets is List
          ? rawAssets.map(StudioAsset.fromMap).toList()
          : const [],
      markers: rawMarkers is List
          ? rawMarkers.map(StudioMarker.fromMap).toList()
          : const [],
      width: _int(map['width'], 1920),
      height: _int(map['height'], 1080),
      fps: _int(map['fps'], 30).clamp(12, 120),
      backgroundColor: _int(map['background'], 0xFF000000),
      exportSettings: StudioExportSettings.fromMap(map['exportSettings']),
      exports: rawExports is List
          ? rawExports.map(StudioExportRecord.fromMap).toList()
          : const [],
      createdAt:
          created > 0 ? DateTime.fromMillisecondsSinceEpoch(created) : null,
      updatedAt:
          updated > 0 ? DateTime.fromMillisecondsSinceEpoch(updated) : null,
      sourceMovieId: (map['sourceMovieId'] ?? '').toString(),
      version: _int(map['version'], 1),
    );
  }
}

// ---------------------------------------------------------------------------
// Small helpers shared with the asset model
// ---------------------------------------------------------------------------

int studioInt(Object? value, [int fallback = 0]) => _int(value, fallback);

double studioDouble(Object? value, [double fallback = 0]) =>
    _double(value, fallback);

int _int(Object? value, [int fallback = 0]) {
  if (value is int) return value;
  if (value is num) return value.round();
  return int.tryParse(value?.toString() ?? '') ?? fallback;
}

double _double(Object? value, [double fallback = 0]) {
  if (value is double) return value;
  if (value is num) return value.toDouble();
  return double.tryParse(value?.toString() ?? '') ?? fallback;
}
