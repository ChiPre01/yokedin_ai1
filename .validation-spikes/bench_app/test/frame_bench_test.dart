// Movie Studio validation spike 2 — frame rendering benchmark (headless).
//
// Runs on Flutter's own engine (flutter_test, real Skia/Impeller rasterisation,
// no browser, no compiler-to-JS step). Compares:
//   A. RepaintBoundary -> RenderRepaintBoundary.toImage()
//   B. Canvas/PictureRecorder -> Picture.toImage()
// for 1280x720, 960x540 and 640x360, then measures the per-frame encode cost
// that dominates a disk-backed frame pipeline.
//
// The pose maths are copied from lib/ai/characters/calls/character_animation_math.dart.

import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

// --- Phase 2 maths (faithful copy) ----------------------------------------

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
}

class Profile {
  const Profile();
  static const Profile human = Profile();
  double get breathAmplitude => 0.012;
  int get breathPeriodMs => 4400;
  double get swayAmplitude => 0.009;
  int get swayPeriodMs => 7800;
  double get headTilt => 0.010;
  double get gestureScale => 1.0;
  double get mouthCenterY => 0.62;
  double get mouthWidth => 0.26;
  double get mouthHeight => 0.085;
  double get mouthOpacity => 0.42;
}

double _rate(int ms) => 2 * math.pi / (ms / 1000);

Pose buildPose(double time, double energy) {
  const p = Profile.human;
  final breath = math.sin(time * _rate(p.breathPeriodMs)) * p.breathAmplitude * 1.1;
  final sway = math.sin(time * _rate(p.swayPeriodMs)) * p.swayAmplitude;
  final bob = math.sin(time * _rate(p.swayPeriodMs) * 0.7 + 1.2) * p.swayAmplitude * 0.5;
  final tilt = math.sin(time * _rate(p.swayPeriodMs) * 0.5) * p.headTilt;

  var pose = Pose(
    dx: sway,
    dy: bob,
    rotation: tilt,
    scaleX: 1 - breath * 0.45,
    scaleY: 1 + breath,
  );
  pose += Pose(
    dy: -energy * 0.012,
    rotation: math.sin(time * 6.5) * 0.004 * energy,
    scaleY: 1 + energy * 0.004,
  );
  return pose + const Pose(dy: -0.004, rotation: 0.006, scaleX: 1.006, scaleY: 1.006);
}

Pose buildGesture(double progress) {
  final t = progress.clamp(0.0, 1.0);
  final scale = 1.0 * math.sin(math.pi * t);
  return Pose(rotation: math.sin(t * math.pi * 4) * 0.045 * scale);
}

double buildShade(double energy) {
  const weight = 0.55 + 0.45 * 0.8;
  const base = 0.18 * weight;
  return (base + energy * 0.82 * weight).clamp(0.0, 1.0) * 0.42 / 0.42;
}

// --- Scene ----------------------------------------------------------------

class Spec {
  Spec(this.size, this.bg, this.portrait, this.pose, this.shade, this.line);
  final Size size;
  final ui.Image bg;
  final ui.Image portrait;
  final Pose pose;
  final double shade;
  final String line;
}

void paintScene(Canvas canvas, Spec f) {
  final rect = Offset.zero & f.size;
  canvas.drawImageRect(
    f.bg,
    Rect.fromLTWH(0, 0, f.bg.width.toDouble(), f.bg.height.toDouble()),
    rect,
    Paint()..filterQuality = FilterQuality.low,
  );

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

  final mw = box.width * Profile.human.mouthWidth;
  final mh = box.height * Profile.human.mouthHeight;
  final mouth = Rect.fromCenter(
    center: Offset(
      box.center.dx + f.pose.dx * box.width,
      box.top + box.height * Profile.human.mouthCenterY + f.pose.dy * box.height,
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

  final tp = TextPainter(
    text: TextSpan(
      text: f.line,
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

class Scene extends StatelessWidget {
  const Scene({super.key, required this.spec});
  final Spec spec;

  @override
  Widget build(BuildContext context) {
    final box = Rect.fromLTWH(spec.size.width * 0.52, 0, spec.size.width * 0.44, spec.size.height);
    return SizedBox(
      width: spec.size.width,
      height: spec.size.height,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(child: RawImage(image: spec.bg, fit: BoxFit.cover, filterQuality: FilterQuality.low)),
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
            left: box.left + box.width * (0.5 - Profile.human.mouthWidth / 2),
            top: box.top + box.height * Profile.human.mouthCenterY - box.height * Profile.human.mouthHeight / 2,
            width: box.width * Profile.human.mouthWidth,
            height: box.height * Profile.human.mouthHeight,
            child: Opacity(
              opacity: spec.shade.clamp(0.0, 1.0),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.all(Radius.elliptical(
                    box.width * Profile.human.mouthWidth / 2,
                    box.height * Profile.human.mouthHeight / 2,
                  )),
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
              spec.line,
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

// --- Harness --------------------------------------------------------------

String stats(List<double> s) {
  final sorted = [...s]..sort();
  final mean = s.reduce((a, b) => a + b) / s.length;
  return 'mean=${mean.toStringAsFixed(2)}ms '
      'min=${sorted.first.toStringAsFixed(2)} '
      'p95=${sorted[(sorted.length * 0.95).floor().clamp(0, sorted.length - 1)].toStringAsFixed(2)} '
      'max=${sorted.last.toStringAsFixed(2)} fps=${(1000 / mean).toStringAsFixed(1)}';
}

Future<ui.Image> decode(String asset) async {
  final data = await rootBundle.load(asset);
  final codec = await ui.instantiateImageCodec(data.buffer.asUint8List());
  return (await codec.getNextFrame()).image;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('frame rendering benchmark', (tester) async {
    final key = GlobalKey();
    Spec? live;

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Align(
          alignment: Alignment.topLeft,
          child: StatefulBuilder(
            builder: (context, setState) {
              return RepaintBoundary(
                key: key,
                child: live == null ? const SizedBox(width: 1280, height: 720) : Scene(spec: live!),
              );
            },
          ),
        ),
      ),
    );

    final bg = await tester.runAsync(() => decode('assets/sample_bg.jpg'));
    final portrait = await tester.runAsync(() => decode('assets/sample_portrait.jpg'));
    print('BENCH_ASSETS bg=${bg!.width}x${bg.height} portrait=${portrait!.width}x${portrait.height}');

    const sizes = [Size(1280, 720), Size(960, 540), Size(640, 360)];
    const measured = 30;

    for (final size in sizes) {
      final specs = <Spec>[];
      for (var i = 0; i < measured + 5; i++) {
        final t = i / 24.0;
        final energy = (i % 7) / 6;
        specs.add(Spec(
          size,
          bg,
          portrait,
          buildPose(t, energy) + buildGesture((i % 18) / 18),
          buildShade(energy),
          'Line $i: we are still here, and the city is listening.',
        ));
      }

      // A. RepaintBoundary.
      final a = <double>[];
      for (var i = 0; i < specs.length; i++) {
        live = specs[i];
        // Force the boundary to paint the new frame before capturing.
        await tester.pump();
        if (i < 5) continue;
        await tester.runAsync(() async {
          final sw = Stopwatch()..start();
          final boundary = key.currentContext!.findRenderObject() as RenderRepaintBoundary;
          final image = await boundary.toImage(pixelRatio: 1.0);
          final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
          sw.stop();
          image.dispose();
          if (bytes == null) throw StateError('no pixels');
          a.add(sw.elapsedMicroseconds / 1000);
        });
      }

      // B. Canvas / Picture.
      final b = <double>[];
      for (var i = 0; i < specs.length; i++) {
        if (i < 5) continue;
        await tester.runAsync(() async {
          final sw = Stopwatch()..start();
          final recorder = ui.PictureRecorder();
          paintScene(Canvas(recorder), specs[i]);
          final picture = recorder.endRecording();
          final image = await picture.toImage(size.width.toInt(), size.height.toInt());
          final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
          sw.stop();
          image.dispose();
          picture.dispose();
          if (bytes == null) throw StateError('no pixels');
          b.add(sw.elapsedMicroseconds / 1000);
        });
      }

      print('BENCH A boundary ${size.width.toInt()}x${size.height.toInt()} ${stats(a)}');

      // C. PNG + JPEG encode of one finished frame.
      late ui.Image frame;
      await tester.runAsync(() async {
        final recorder = ui.PictureRecorder();
        paintScene(Canvas(recorder), specs.last);
        final picture = recorder.endRecording();
        frame = await picture.toImage(size.width.toInt(), size.height.toInt());
        picture.dispose();
      });

      final png = <double>[];
      var pngBytes = 0;
      await tester.runAsync(() async {
        for (var i = 0; i < 3; i++) {
          final sw = Stopwatch()..start();
          final data = await frame.toByteData(format: ui.ImageByteFormat.png);
          sw.stop();
          png.add(sw.elapsedMicroseconds / 1000);
          pngBytes = data!.lengthInBytes;
        }
      });

      final jpg = <double>[];
      var jpgBytes = 0;
      await tester.runAsync(() async {
        final rgba = await frame.toByteData(format: ui.ImageByteFormat.rawRgba);
        for (var i = 0; i < 3; i++) {
          final sw = Stopwatch()..start();
          final decoded = img.Image.fromBytes(
            width: frame.width,
            height: frame.height,
            bytes: rgba!.buffer,
            numChannels: 4,
            order: img.ChannelOrder.rgba,
          );
          final encoded = img.encodeJpg(decoded, quality: 85);
          sw.stop();
          jpg.add(sw.elapsedMicroseconds / 1000);
          jpgBytes = encoded.length;
        }
      });
      frame.dispose();

      print('BENCH B canvas   ${size.width.toInt()}x${size.height.toInt()} ${stats(b)}');
      print('BENCH C png      ${size.width.toInt()}x${size.height.toInt()} ${stats(png)} bytes=$pngBytes');
      print('BENCH D jpeg     ${size.width.toInt()}x${size.height.toInt()} ${stats(jpg)} bytes=$jpgBytes');
    }

    // E. Pose maths for a 60 s movie at 24 fps vs 12 fps keys + lerp.
    final sw1 = Stopwatch()..start();
    var last = Pose.rest;
    for (var i = 0; i < 1440; i++) {
      final t = i / 24.0;
      last = buildPose(t, (i % 7) / 6) + buildGesture((i % 18) / 18);
      buildShade((i % 7) / 6);
    }
    sw1.stop();
    final sw2 = Stopwatch()..start();
    for (var i = 0; i < 1440; i++) {
      final key = i ~/ 2;
      buildPose(key / 12.0, (key % 7) / 6);
      buildGesture((key % 18) / 18);
      buildShade((key % 7) / 6);
    }
    sw2.stop();
    print('BENCH E pose 1440 frames everyFrame=${sw1.elapsedMicroseconds / 1000}ms '
        'halfKeys=${sw2.elapsedMicroseconds / 1000}ms last=${last.dx}');
    expect(true, isTrue);
  });
}
