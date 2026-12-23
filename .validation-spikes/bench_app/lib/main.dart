// Movie Studio validation spike 2 — adaptive frame rendering benchmark.
//
// Compares, for a representative 2-layer scene (landscape background + posed
// portrait + mouth shade + subtitle):
//   A. RepaintBoundary -> RenderRepaintBoundary.toImage()
//   B. Canvas/CustomPainter (PictureRecorder -> Picture.toImage())
// plus the costs that decide the pipeline:
//   C. native PNG encode of a finished frame (dart:ui)
//   D. pure-Dart JPEG encode of a finished frame (package:image)
//   E. Phase 2 pose maths at 24 fps (every frame) vs 12 fps (held poses)
//
// The animation maths are copied from
// lib/ai/characters/calls/character_animation_math.dart (pose, gesturePose,
// mouthShade) so the numbers reflect the real engine, not a mock.
//
// Results are POSTed to http://localhost:8099/results.

import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:web/web.dart' as web;
import 'dart:js_interop';

const String sink = 'http://localhost:8099';

// ---------------------------------------------------------------------------
// Phase 2 maths (copied, unchanged in behaviour, from character_animation_math)
// ---------------------------------------------------------------------------

class Pose {
  const Pose({this.dx = 0, this.dy = 0, this.rotation = 0, this.scaleX = 1, this.scaleY = 1});
  final double dx, dy, rotation, scaleX, scaleY;
  static const Pose rest = Pose();
  Pose operator +(Pose o) => Pose(
        dx: dx + o.dx,
        dy: dy + o.dy,
        rotation: rotation + o.rotation,
        scaleX: scaleX * o.scaleX,
        scaleY: scaleY * o.scaleY,
      );
  static Pose lerp(Pose a, Pose b, double t) {
    final c = t.clamp(0.0, 1.0);
    return Pose(
      dx: a.dx + (b.dx - a.dx) * c,
      dy: a.dy + (b.dy - a.dy) * c,
      rotation: a.rotation + (b.rotation - a.rotation) * c,
      scaleX: a.scaleX + (b.scaleX - a.scaleX) * c,
      scaleY: a.scaleY + (b.scaleY - a.scaleY) * c,
    );
  }
}

class EmotionOffsets {
  const EmotionOffsets({this.dy = 0, this.rotation = 0, this.scale = 1, this.breath = 1});
  final double dy, rotation, scale, breath;
  static const none = EmotionOffsets();
}

class MotionProfile {
  const MotionProfile({
    this.breathAmplitude = 0.012,
    this.breathPeriodMs = 4400,
    this.swayAmplitude = 0.009,
    this.swayPeriodMs = 7800,
    this.headTilt = 0.010,
    this.gestureScale = 1.0,
    this.mouthCenterY = 0.62,
    this.mouthWidth = 0.26,
    this.mouthHeight = 0.085,
    this.mouthOpacity = 0.42,
  });
  final double breathAmplitude, swayAmplitude, headTilt, gestureScale;
  final int breathPeriodMs, swayPeriodMs;
  final double mouthCenterY, mouthWidth, mouthHeight, mouthOpacity;
  static const human = MotionProfile();
}

// CharacterCallStatus.speaking, inlined: the real enum lives in the app.
const int kSpeaking = 3;

double _rate(int ms) => ms <= 0 ? 0 : 2 * math.pi / (ms / 1000);

Pose pose({
  required double time,
  required MotionProfile profile,
  required int status,
  required EmotionOffsets emotion,
  double mouthEnergy = 0,
}) {
  final energy = mouthEnergy.clamp(0.0, 1.0);
  final breathRate = _rate(profile.breathPeriodMs);
  final swayRate = _rate(profile.swayPeriodMs);

  final breath = _sin(time * breathRate) * profile.breathAmplitude * emotion.breath;
  final sway = _sin(time * swayRate) * profile.swayAmplitude;
  final bob = _sin(time * swayRate * 0.7 + 1.2) * profile.swayAmplitude * 0.5;
  final tilt = _sin(time * swayRate * 0.5) * profile.headTilt;

  var p = Pose(
    dx: sway,
    dy: bob,
    rotation: tilt,
    scaleX: 1 - breath * 0.45,
    scaleY: 1 + breath,
  );

  if (status == kSpeaking) {
    p += Pose(
      dy: -energy * 0.012,
      rotation: _sin(time * 6.5) * 0.004 * energy,
      scaleY: 1 + energy * 0.004,
    );
  }

  return p +
      Pose(dy: emotion.dy, rotation: emotion.rotation, scaleX: emotion.scale, scaleY: emotion.scale);
}

Pose gesturePose({required double progress, required MotionProfile profile}) {
  final t = progress.clamp(0.0, 1.0);
  final weight = _sin(math.pi * t);
  final scale = profile.gestureScale * weight;
  // 'wave'
  return Pose(rotation: _sin(t * math.pi * 4) * 0.045 * scale);
}

double mouthShade({required double energy, required MotionProfile profile}) {
  final open = energy.clamp(0.0, 1.0);
  const weight = 0.55 + 0.45 * 0.8;
  const base = 0.18 * weight;
  return (base + open * 0.82 * weight).clamp(0.0, 1.0) * profile.mouthOpacity / 0.42;
}

double _sin(double v) => math.sin(v);

// ---------------------------------------------------------------------------
// Scene description shared by both renderers
// ---------------------------------------------------------------------------

class FrameSpec {
  FrameSpec({
    required this.size,
    required this.background,
    required this.portrait,
    required this.pose,
    required this.shade,
    required this.subtitle,
  });
  final Size size;
  final ui.Image background;
  final ui.Image portrait;
  final Pose pose;
  final double shade;
  final String subtitle;
}

/// The Canvas renderer: one PictureRecorder pass, no widget tree.
void paintScene(Canvas canvas, FrameSpec f) {
  final rect = Offset.zero & f.size;
  canvas.drawImageRect(
    f.background,
    Rect.fromLTWH(0, 0, f.background.width.toDouble(), f.background.height.toDouble()),
    rect,
    Paint()..filterQuality = FilterQuality.low,
  );

  // Portrait box: right third, full height.
  final box = Rect.fromLTWH(f.size.width * 0.52, 0, f.size.width * 0.44, f.size.height);
  canvas.save();
  canvas.translate(box.center.dx + f.pose.dx * box.width, box.center.dy + f.pose.dy * box.height);
  canvas.rotate(f.pose.rotation);
  canvas.scale(f.pose.scaleX, f.pose.scaleY);
  canvas.drawImageRect(
    f.portrait,
    Rect.fromLTWH(0, 0, f.portrait.width.toDouble(), f.portrait.height.toDouble()),
    Rect.fromCenter(center: Offset.zero, width: box.width * 0.8, height: box.height * 0.92),
    Paint()..filterQuality = FilterQuality.low,
  );
  canvas.restore();

  // Mouth shade: soft radial ellipse at the profile's mouth position.
  final mw = box.width * MotionProfile.human.mouthWidth;
  final mh = box.height * MotionProfile.human.mouthHeight;
  final mouth = Rect.fromCenter(
    center: Offset(
      box.center.dx + f.pose.dx * box.width,
      box.top + box.height * MotionProfile.human.mouthCenterY + f.pose.dy * box.height,
    ),
    width: mw,
    height: mh,
  );
  canvas.drawOval(
    mouth,
    Paint()
      ..shader = ui.Gradient.radial(
        mouth.center,
        mw * 0.75,
        [const Color(0x9E000000), const Color(0x4D000000), const Color(0x00000000)],
        [0, 0.55, 1],
      ),
  );

  // Subtitle card.
  final tp = TextPainter(
    text: TextSpan(
      text: f.subtitle,
      style: TextStyle(
        color: Colors.white,
        fontSize: f.size.height * 0.045,
        fontWeight: FontWeight.w600,
        shadows: const [Shadow(blurRadius: 6, color: Colors.black)],
      ),
    ),
    textDirection: TextDirection.ltr,
    maxLines: 2,
  )..layout(maxWidth: f.size.width * 0.85);
  tp.paint(canvas, Offset(f.size.width * 0.075, f.size.height * 0.82));
}

/// The widget equivalent, for the RepaintBoundary comparison.
class SceneWidget extends StatelessWidget {
  const SceneWidget({super.key, required this.spec});
  final FrameSpec spec;

  @override
  Widget build(BuildContext context) {
    final box = Rect.fromLTWH(spec.size.width * 0.52, 0, spec.size.width * 0.44, spec.size.height);
    return SizedBox(
      width: spec.size.width,
      height: spec.size.height,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(
            child: RawImage(image: spec.background, fit: BoxFit.cover, filterQuality: FilterQuality.low),
          ),
          Positioned.fromRect(
            rect: box,
            child: Transform.translate(
              offset: Offset(spec.pose.dx * box.width, spec.pose.dy * box.height),
              child: Transform.rotate(
                angle: spec.pose.rotation,
                child: Transform.scale(
                  scaleX: spec.pose.scaleX,
                  scaleY: spec.pose.scaleY,
                  child: RawImage(image: spec.portrait, fit: BoxFit.contain, filterQuality: FilterQuality.low),
                ),
              ),
            ),
          ),
          Positioned(
            left: box.left + box.width * (0.5 - MotionProfile.human.mouthWidth / 2),
            top: box.top + box.height * MotionProfile.human.mouthCenterY - box.height * MotionProfile.human.mouthHeight / 2,
            width: box.width * MotionProfile.human.mouthWidth,
            height: box.height * MotionProfile.human.mouthHeight,
            child: Opacity(
              opacity: spec.shade.clamp(0.0, 1.0),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.all(
                    Radius.elliptical(box.width * MotionProfile.human.mouthWidth / 2,
                        box.height * MotionProfile.human.mouthHeight / 2),
                  ),
                  gradient: const RadialGradient(
                    radius: 0.75,
                    colors: [Color(0x9E000000), Color(0x4D000000), Color(0x00000000)],
                    stops: [0, 0.55, 1],
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            left: spec.size.width * 0.075,
            top: spec.size.height * 0.82,
            width: spec.size.width * 0.85,
            child: Text(
              spec.subtitle,
              maxLines: 2,
              style: TextStyle(
                color: Colors.white,
                fontSize: spec.size.height * 0.045,
                fontWeight: FontWeight.w600,
                shadows: const [Shadow(blurRadius: 6, color: Colors.black)],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Harness
// ---------------------------------------------------------------------------

class Stats {
  Stats(this.label, this.samples) : assert(samples.isNotEmpty);
  final String label;
  final List<double> samples;
  double get mean => samples.reduce((a, b) => a + b) / samples.length;
  double get min => samples.reduce((a, b) => a < b ? a : b);
  double get max => samples.reduce((a, b) => a > b ? a : b);
  double get p95 {
    final s = [...samples]..sort();
    return s[(s.length * 0.95).floor().clamp(0, s.length - 1)];
  }

  Map<String, Object> toJson() => {
        'label': label,
        'frames': samples.length,
        'meanMs': _r(mean),
        'minMs': _r(min),
        'p95Ms': _r(p95),
        'maxMs': _r(max),
        'fps': _r(1000 / mean),
      };
}

double _r(double v) => double.parse(v.toStringAsFixed(2));

final GlobalKey boundaryKey = GlobalKey();
final GlobalKey boundaryHostKey = GlobalKey();
FrameSpec? liveSpec;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const BenchApp());
}

class BenchApp extends StatefulWidget {
  const BenchApp({super.key});
  @override
  State<BenchApp> createState() => _BenchAppState();
}

class _BenchAppState extends State<BenchApp> {
  String _status = 'starting';
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _run());
  }

  Future<void> _run() async {
    final results = <String, Object>{};
    final env = <String, Object>{
      'userAgent': ui.PlatformDispatcher.instance.defaultRouteName, // placeholder
      'pixelRatio': ui.PlatformDispatcher.instance.views.first.devicePixelRatio,
      'physicalSize': '${ui.PlatformDispatcher.instance.views.first.physicalSize}',
      'renderer': 'flutter web',
      'generatedAt': DateTime.now().toUtc().toIso8601String(),
    };

    try {
      // WebCodecs / crossOriginIsolation are read by the probe page, not here.
      final bg = await _decode('assets/sample_bg.jpg');
      final portrait = await _decode('assets/sample_portrait.jpg');
      env['backgroundPx'] = '${bg.width}x${bg.height}';
      env['portraitPx'] = '${portrait.width}x${portrait.height}';

      const sizes = [Size(1280, 720), Size(960, 540), Size(640, 360)];
      const frames = 40;
      const warmup = 5;

      for (final size in sizes) {
        final tag = '${size.width.toInt()}x${size.height.toInt()}';
        final specs = <FrameSpec>[];
        for (var i = 0; i < frames + warmup; i++) {
          final t = i / 24.0;
          final p = pose(
            time: t,
            profile: MotionProfile.human,
            status: kSpeaking,
            emotion: const EmotionOffsets(dy: -0.004, rotation: 0.006, scale: 1.006, breath: 1.1),
            mouthEnergy: (i % 7) / 6,
          );
          specs.add(FrameSpec(
            size: size,
            background: bg,
            portrait: portrait,
            pose: p + gesturePose(progress: (i % 18) / 18, profile: MotionProfile.human),
            shade: mouthShade(energy: (i % 7) / 6, profile: MotionProfile.human),
            subtitle: 'Line $i: we are still here, and the city is listening.',
          ));
        }

        // --- A. RepaintBoundary capture ---
        final boundarySamples = <double>[];
        for (var i = 0; i < frames + warmup; i++) {
          liveSpec = specs[i];
          setState(() {});
          await WidgetsBinding.instance.endOfFrame;
          if (i < warmup) continue;
          final sw = Stopwatch()..start();
          final boundary =
              boundaryKey.currentContext!.findRenderObject() as RenderRepaintBoundary;
          final image = await boundary.toImage(pixelRatio: 1.0);
          final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
          sw.stop();
          image.dispose();
          boundarySamples.add(sw.elapsedMicroseconds / 1000.0);
          if (data == null) throw StateError('no pixels');
        }
        results['A_repaint_boundary_$tag'] = Stats('A RepaintBoundary.toImage $tag', boundarySamples).toJson();

        // --- B. Canvas / Picture ---
        final canvasSamples = <double>[];
        for (var i = 0; i < frames + warmup; i++) {
          final spec = specs[i];
          if (i < warmup) continue;
          final sw = Stopwatch()..start();
          final recorder = ui.PictureRecorder();
          paintScene(Canvas(recorder), spec);
          final picture = recorder.endRecording();
          final image =
              await picture.toImage(size.width.toInt(), size.height.toInt());
          final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
          sw.stop();
          image.dispose();
          picture.dispose();
          canvasSamples.add(sw.elapsedMicroseconds / 1000.0);
          if (data == null) throw StateError('no pixels');
        }
        results['B_canvas_picture_$tag'] = Stats('B Canvas/Picture $tag', canvasSamples).toJson();

        // --- C/D. encode of the last finished frame ---
        final recorder = ui.PictureRecorder();
        paintScene(Canvas(recorder), specs.last);
        final picture = recorder.endRecording();
        final frame = await picture.toImage(size.width.toInt(), size.height.toInt());
        picture.dispose();

        final pngSamples = <double>[];
        for (var i = 0; i < 8; i++) {
          final sw = Stopwatch()..start();
          final png = await frame.toByteData(format: ui.ImageByteFormat.png);
          sw.stop();
          pngSamples.add(sw.elapsedMicroseconds / 1000.0);
          if (i == 7) results['pngBytes_$tag'] = png!.lengthInBytes;
        }
        results['C_png_encode_$tag'] = Stats('C native PNG encode $tag', pngSamples).toJson();

        final rgba = await frame.toByteData(format: ui.ImageByteFormat.rawRgba);
        final jpgSamples = <double>[];
        int jpgBytes = 0;
        for (var i = 0; i < 5; i++) {
          final sw = Stopwatch()..start();
          final decoded = img.Image.fromBytes(
            width: frame.width,
            height: frame.height,
            bytes: rgba!.buffer,
            numChannels: 4,
            order: img.ChannelOrder.rgba,
          );
          final jpg = img.encodeJpg(decoded, quality: 85);
          sw.stop();
          jpgSamples.add(sw.elapsedMicroseconds / 1000.0);
          jpgBytes = jpg.length;
        }
        results['D_jpeg_encode_$tag'] = Stats('D pure-Dart JPEG encode $tag', jpgSamples).toJson();
        results['jpegBytes_$tag'] = jpgBytes;
        frame.dispose();
      }

      // --- E. pose maths: 24 fps vs 12 fps + lerp, for a 60 s movie ---
      const totalFrames = 1440; // 60 s @ 24 fps
      final fullPoses = <double>[];
      final halfPoses = <double>[];
      for (var pass = 0; pass < 3; pass++) {
        var sw = Stopwatch()..start();
        var last = Pose.rest;
        for (var i = 0; i < totalFrames; i++) {
          final t = i / 24.0;
          last = pose(
                time: t,
                profile: MotionProfile.human,
                status: kSpeaking,
                emotion: const EmotionOffsets(dy: -0.004, rotation: 0.006, scale: 1.006),
                mouthEnergy: (i % 7) / 6,
              ) +
              gesturePose(progress: (i % 18) / 18, profile: MotionProfile.human);
          mouthShade(energy: (i % 7) / 6, profile: MotionProfile.human);
        }
        sw.stop();
        fullPoses.add(sw.elapsedMicroseconds / 1000.0);
        if (last.dx.isNaN) throw StateError('bad pose');

        sw = Stopwatch()..start();
        Pose? previous;
        Pose? next;
        for (var i = 0; i < totalFrames; i++) {
          final key = i ~/ 2;
          next = pose(
                time: key / 12.0,
                profile: MotionProfile.human,
                status: kSpeaking,
                emotion: const EmotionOffsets(dy: -0.004, rotation: 0.006, scale: 1.006),
                mouthEnergy: (key % 7) / 6,
              ) +
              gesturePose(progress: (key % 18) / 18, profile: MotionProfile.human);
          final blended = previous == null ? next : Pose.lerp(previous, next, (i % 2) / 2);
          if (i.isEven) previous = next;
          mouthShade(energy: (key % 7) / 6, profile: MotionProfile.human);
          if (blended.dx.isNaN) throw StateError('bad lerp');
        }
        sw.stop();
        halfPoses.add(sw.elapsedMicroseconds / 1000.0);
      }
      results['E_pose_math_1440_frames'] = {
        'every_frame_ms': _r(fullPoses.reduce((a, b) => a < b ? a : b)),
        'every_frame_runs': fullPoses.map(_r).toList(),
        'half_keys_with_lerp_ms': _r(halfPoses.reduce((a, b) => a < b ? a : b)),
        'half_keys_runs': halfPoses.map(_r).toList(),
        'per_frame_us': _r(fullPoses.reduce((a, b) => a < b ? a : b) * 1000 / totalFrames),
      };

      _status = 'done';
      setState(() {});
    } catch (e, st) {
      results['error'] = '$e\n$st';
      _status = 'error: $e';
      setState(() {});
    }

    try {
      final xhr = web.XMLHttpRequest();
      xhr.open('POST', '$sink/results');
      xhr.setRequestHeader('Content-Type', 'application/json');
      xhr.send(jsonEncode({'environment': env, 'results': results}).toJS);
      _status = 'posted';
      setState(() {});
    } catch (e) {
      debugPrint('POST failed: $e');
    }
  }

  Future<ui.Image> _decode(String asset) async {
    final data = await rootBundle.load(asset);
    final codec = await ui.instantiateImageCodec(data.buffer.asUint8List());
    final frame = await codec.getNextFrame();
    return frame.image;
  }

  @override
  Widget build(BuildContext context) {
    // The boundary host is painted off to the side, scaled down, but its
    // RepaintBoundary layer rasterises at its logical size.
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Stack(
        children: [
          Positioned(
            left: 0,
            top: 0,
            child: Transform.scale(
              scale: 0.12,
              alignment: Alignment.topLeft,
              child: RepaintBoundary(
                key: boundaryKey,
                child: liveSpec == null
                    ? const SizedBox(width: 1280, height: 720)
                    : SceneWidget(spec: liveSpec!),
              ),
            ),
          ),
          Positioned(
            left: 8,
            bottom: 8,
            child: Text('bench: $_status', style: const TextStyle(fontSize: 14)),
          ),
        ],
      ),
    );
  }
}
