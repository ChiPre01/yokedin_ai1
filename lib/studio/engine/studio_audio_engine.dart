import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:yoked_in/ai/movies/voice/wav_audio.dart';
import 'package:yoked_in/studio/media/studio_media_cache.dart';
import 'package:yoked_in/studio/model/studio_catalog.dart';
import 'package:yoked_in/studio/model/studio_project.dart';

/// The finished audio bed for a project.
class StudioAudioMix {
  const StudioAudioMix({
    required this.wav,
    required this.durationMs,
    required this.hasAudio,
    required this.sampleRate,
    required this.missingClips,
    required this.peak,
  });

  /// A complete 16-bit PCM WAV, or an empty list when the project is silent.
  final Uint8List wav;
  final int durationMs;
  final bool hasAudio;
  final int sampleRate;

  /// Clips whose audio the platform could not decode (unsupported codec, or a
  /// browser that refused the file).
  final int missingClips;

  /// Peak amplitude before the final safety limiter, 0..N.
  final double peak;
}

/// Mixes every audible clip into one synchronised stereo track.
///
/// Speech, music and sound effects are mixed here rather than by each platform
/// encoder, so Android, iOS and the web all receive exactly the same audio:
/// one WAV whose sample positions are derived from the timeline. That is what
/// keeps sound on the clock in preview and in the exported file.
class StudioAudioEngine {
  StudioAudioEngine({
    required this.project,
    required this.media,
    this.sampleRate = 44100,
  });

  final StudioProject project;
  final StudioMediaCache media;
  final int sampleRate;

  int _missingClips = 0;

  Float32List? _lastLeft;
  Float32List? _lastRight;

  Float32List? get lastLeft => _lastLeft;

  Float32List? get lastRight => _lastRight;

  int get sampleCount =>
      _lastLeft?.length ?? (project.durationMs * sampleRate / 1000).round();

  Future<StudioAudioMix> mix({void Function(double progress)? onProgress}) async {
    final durationMs = project.durationMs;
    if (durationMs <= 0) {
      return StudioAudioMix(
        wav: Uint8List(0),
        durationMs: 0,
        hasAudio: false,
        sampleRate: sampleRate,
        missingClips: 0,
        peak: 0,
      );
    }

    final frames = (durationMs * sampleRate / 1000).round();
    final left = Float32List(frames);
    final right = Float32List(frames);
    _missingClips = 0;

    final audioTracks = project.tracks.where((track) => !track.muted).toList();
    final audibleClips = <(StudioTrack, StudioClip)>[];
    for (final track in audioTracks) {
      for (final clip in track.clips) {
        if (clip.kind.isAudio ||
            (clip.kind == StudioClipKind.video &&
                (project.assetFor(clip.assetId)?.hasAudio ?? true))) {
          audibleClips.add((track, clip));
        }
      }
    }

    var processed = 0;
    for (final entry in audibleClips) {
      final track = entry.$1;
      final clip = entry.$2;
      final rendered = await _renderClip(clip, track);
      if (rendered != null) {
        _addToMaster(left, right, rendered, clip.startMs);
      }
      debugPrint(
        'Studio mix clip ${clip.name.isEmpty ? clip.id : clip.name}: '
        '${rendered == null ? 'no decodable audio' : '${rendered[0].length} frames'}',
      );
      processed += 1;
      onProgress?.call(
        audibleClips.isEmpty ? 1 : processed / audibleClips.length,
      );
    }

    // Safety limiter: a project with many loud tracks must not clip the file.
    var peak = 0.0;
    for (var index = 0; index < frames; index += 1) {
      final value = math.max(left[index].abs(), right[index].abs());
      if (value > peak) peak = value;
    }

    if (peak > 0.99) {
      final gain = 0.98 / peak;
      for (var index = 0; index < frames; index += 1) {
        left[index] = (left[index] * gain).clamp(-1.0, 1.0);
        right[index] = (right[index] * gain).clamp(-1.0, 1.0);
      }
    }

    _lastLeft = left;
    _lastRight = right;

    final hasAudio = peak > 0.0005;
    debugPrint(
      'Studio mix: $frames frames at $sampleRate Hz, '
      '${audibleClips.length} audible clip(s), $_missingClips missing, '
      'peak ${peak.toStringAsFixed(3)}',
    );
    final pcm = Int16List(frames * 2);
    for (var index = 0; index < frames; index += 1) {
      pcm[index * 2] = _toInt16(left[index]);
      pcm[index * 2 + 1] = _toInt16(right[index]);
    }

    return StudioAudioMix(
      wav: hasAudio
          ? WavAudio.encode(
              sampleRate: sampleRate,
              channels: 2,
              samples: pcm,
            )
          : Uint8List(0),
      durationMs: durationMs,
      hasAudio: hasAudio,
      sampleRate: sampleRate,
      missingClips: _missingClips,
      peak: peak,
    );
  }

  void _addToMaster(
    Float32List left,
    Float32List right,
    List<Float32List> clipChannels,
    int startMs,
  ) {
    final offset = (startMs * sampleRate / 1000).round();
    final sourceLeft = clipChannels[0];
    final sourceRight = clipChannels[1];

    for (var index = 0; index < sourceLeft.length; index += 1) {
      final target = offset + index;
      if (target < 0 || target >= left.length) continue;
      left[target] += sourceLeft[index];
      right[target] += sourceRight[index];
    }
  }

  // -----------------------------------------------------------------------
  // One clip
  // -----------------------------------------------------------------------

  Future<List<Float32List>?> _renderClip(
    StudioClip clip,
    StudioTrack track,
  ) async {
    final asset = project.assetFor(clip.assetId);
    if (asset == null) return null;

    final wav = await media.pcm(asset);
    if (wav == null || wav.samples.isEmpty) {
      _missingClips += 1;
      return null;
    }

    final outFrames = (clip.durationMs * sampleRate / 1000).round();
    if (outFrames <= 0) return null;

    final source = _toChannels(wav);
    final sourceFrames = wav.frameCount;
    if (sourceFrames <= 0) return null;

    final rate = clip.speed.clamp(0.1, 8.0);
    // The source file's own sample rate is what the trim offset and the speed
    // step are measured in. A 44.1 kHz recording mixed at 48 kHz must be read
    // 48/44.1 samples at a time, or it plays fast and drifts off the timeline.
    final sourceRate = wav.sampleRate > 0 ? wav.sampleRate : sampleRate;
    final step = rate * sourceRate / sampleRate;
    final startSample = (clip.trimStartMs * sourceRate / 1000).round();

    // 1. Speed: read the source at the clip's rate. Tape-style, so a faster
    //    clip is also higher, exactly as the preview expects.
    final spedLeft = Float32List(outFrames);
    final spedRight = Float32List(outFrames);
    for (var index = 0; index < outFrames; index += 1) {
      final position = clip.reversed
          ? startSample + (outFrames - index) * step
          : startSample + index * step;
      spedLeft[index] = _sampleAt(source[0], position);
      spedRight[index] = _sampleAt(source[1], position);
    }

    var left = spedLeft;
    var right = spedRight;

    // 2. Pitch and voice character.
    final preset = clip.audio.voicePreset;
    final pitch = (clip.audio.pitchSemitones + _presetPitch(preset))
        .clamp(-12.0, 12.0);
    if (pitch.abs() > 0.05) {
      final shifted = _pitchShift([left, right], math.pow(2, pitch / 12).toDouble());
      left = shifted[0];
      right = shifted[1];
    }

    // 3. Filters and character effects.
    _applyCharacter(left, right, clip.audio, preset);
    _applyEq(left, right, clip.audio, preset);

    // 4. Gain, fades, automation and pan.
    _applyGain(left, right, clip, track);

    return [left, right];
  }

  List<Float32List> _toChannels(WavAudio wav) {
    final channels = wav.channels.clamp(1, 8);
    final frames = wav.frameCount;
    final left = Float32List(frames);
    final right = Float32List(frames);

    for (var frame = 0; frame < frames; frame += 1) {
      var l = 0.0;
      var r = 0.0;
      for (var channel = 0; channel < channels; channel += 1) {
        final sample = wav.samples[frame * channels + channel] / 32768.0;
        if (channel.isEven) {
          l += sample;
        } else {
          r += sample;
        }
      }
      if (channels == 1) {
        left[frame] = wav.samples[frame] / 32768.0;
        right[frame] = left[frame];
      } else {
        final evenCount = (channels / 2).ceil();
        final oddCount = channels ~/ 2;
        left[frame] = l / (evenCount == 0 ? 1 : evenCount);
        right[frame] = r / (oddCount == 0 ? 1 : oddCount);
      }
    }
    return [left, right];
  }

  double _sampleAt(Float32List channel, double position) {
    if (position < 0) return 0;
    final index = position.floor();
    if (index >= channel.length - 1) return 0;
    final fraction = position - index;
    return channel[index] * (1 - fraction) + channel[index + 1] * fraction;
  }

  /// Overlap-add pitch shift that keeps the clip's length, so speech stays on
  /// the timeline after a voice change.
  List<Float32List> _pitchShift(List<Float32List> channels, double factor) {
    if (factor == 1) return channels;
    return [
      for (final channel in channels) _shiftChannel(channel, factor),
    ];
  }

  Float32List _shiftChannel(Float32List source, double factor) {
    final out = Float32List(source.length);
    const grain = 1536;
    const hopOut = 768;
    final hopIn = (hopOut * factor).round().clamp(64, grain * 4);

    var outPosition = 0;
    var inPosition = 0;

    while (outPosition < out.length) {
      for (var index = 0; index < grain; index += 1) {
        final target = outPosition + index;
        if (target >= out.length) break;

        final sourcePosition = inPosition + index * factor;
        final value = _sampleAt(source, sourcePosition);
        // Hann window keeps the grains from clicking where they overlap.
        final window =
            0.5 * (1 - math.cos(2 * math.pi * index / (grain - 1)));
        out[target] += value * window;
      }
      outPosition += hopOut;
      inPosition += hopIn;
    }
    return out;
  }

  void _applyCharacter(
    Float32List left,
    Float32List right,
    StudioAudioSpec spec,
    StudioVoicePreset preset,
  ) {
    switch (preset) {
      case StudioVoicePreset.robot:
        final frequency = 52.0;
        for (var index = 0; index < left.length; index += 1) {
          final modulator = math.sin(2 * math.pi * frequency * index / sampleRate);
          left[index] *= 0.55 + 0.45 * modulator;
          right[index] *= 0.55 + 0.45 * modulator;
        }
      case StudioVoicePreset.echo:
        final delay = (0.19 * sampleRate).round();
        for (var index = delay; index < left.length; index += 1) {
          left[index] += left[index - delay] * 0.34;
          right[index] += right[index - delay] * 0.34;
        }
      case StudioVoicePreset.natural:
      case StudioVoicePreset.deep:
      case StudioVoicePreset.bright:
      case StudioVoicePreset.radio:
      case StudioVoicePreset.telephone:
      case StudioVoicePreset.giant:
      case StudioVoicePreset.chipmunk:
        break;
    }
  }

  void _applyEq(
    Float32List left,
    Float32List right,
    StudioAudioSpec spec,
    StudioVoicePreset preset,
  ) {
    var low = spec.eqLowDb;
    var mid = spec.eqMidDb;
    var high = spec.eqHighDb;
    var highPass = spec.highPassHz;
    var lowPass = spec.lowPassHz;

    switch (preset) {
      case StudioVoicePreset.deep:
        low += 4;
        high -= 2;
      case StudioVoicePreset.bright:
        high += 4;
      case StudioVoicePreset.radio:
        highPass = math.max(highPass, 280);
        lowPass = lowPass <= 0 ? 3600 : math.min(lowPass, 3600);
        mid += 5;
      case StudioVoicePreset.telephone:
        highPass = math.max(highPass, 480);
        lowPass = lowPass <= 0 ? 3100 : math.min(lowPass, 3100);
        mid += 8;
      case StudioVoicePreset.giant:
        low += 6;
        high -= 4;
      case StudioVoicePreset.chipmunk:
        high += 3;
      case StudioVoicePreset.robot:
      case StudioVoicePreset.echo:
      case StudioVoicePreset.natural:
        break;
    }

    if (highPass > 20) {
      final filter = _Biquad.highPass(highPass, sampleRate);
      filter.process(left);
      filter.reset();
      filter.process(right);
    }
    if (lowPass > 100 && lowPass < sampleRate / 2) {
      final filter = _Biquad.lowPass(lowPass, sampleRate);
      filter.process(left);
      filter.reset();
      filter.process(right);
    }
    if (low.abs() > 0.05) {
      final filter = _Biquad.lowShelf(180, low, sampleRate);
      filter.process(left);
      filter.reset();
      filter.process(right);
    }
    if (mid.abs() > 0.05) {
      final filter = _Biquad.peaking(1400, mid, sampleRate);
      filter.process(left);
      filter.reset();
      filter.process(right);
    }
    if (high.abs() > 0.05) {
      final filter = _Biquad.highShelf(5200, high, sampleRate);
      filter.process(left);
      filter.reset();
      filter.process(right);
    }

    final gateDb = spec.noiseGateDb;
    if (gateDb > -60) {
      _gate(left, gateDb);
      _gate(right, gateDb);
    }
  }

  void _gate(Float32List channel, double thresholdDb) {
    final threshold = math.pow(10, thresholdDb / 20).toDouble();
    var envelope = 0.0;
    for (var index = 0; index < channel.length; index += 1) {
      final magnitude = channel[index].abs();
      envelope = magnitude > envelope
          ? envelope + (magnitude - envelope) * 0.4
          : envelope * 0.9995;
      if (envelope < threshold) {
        channel[index] *= 0.12;
      }
    }
  }

  void _applyGain(
    Float32List left,
    Float32List right,
    StudioClip clip,
    StudioTrack track,
  ) {
    final spec = clip.audio;
    final frames = left.length;
    final fadeIn = (spec.fadeInMs * sampleRate / 1000).round();
    final fadeOut = (spec.fadeOutMs * sampleRate / 1000).round();
    final pan = spec.pan;
    final leftGain = math.sqrt((1 - pan) / 2);
    final rightGain = math.sqrt((1 + pan) / 2);

    const block = 512;
    for (var start = 0; start < frames; start += block) {
      final end = math.min(frames, start + block);
      final timeMs = (start * 1000 / sampleRate).round();
      var gain = clip.volumeAt(timeMs) * track.volume;

      if (fadeIn > 0 && start < fadeIn) {
        gain *= start / fadeIn;
      }
      if (fadeOut > 0 && start > frames - fadeOut) {
        gain *= ((frames - start) / fadeOut).clamp(0.0, 1.0);
      }

      for (var index = start; index < end; index += 1) {
        left[index] *= gain * leftGain;
        right[index] *= gain * rightGain;
      }
    }
  }

  static double _presetPitch(StudioVoicePreset preset) {
    switch (preset) {
      case StudioVoicePreset.deep:
        return -3.5;
      case StudioVoicePreset.bright:
        return 2.5;
      case StudioVoicePreset.giant:
        return -6;
      case StudioVoicePreset.chipmunk:
        return 7;
      case StudioVoicePreset.natural:
      case StudioVoicePreset.radio:
      case StudioVoicePreset.telephone:
      case StudioVoicePreset.robot:
      case StudioVoicePreset.echo:
        return 0;
    }
  }

  // -----------------------------------------------------------------------
  // Beat detection and waveforms
  // -----------------------------------------------------------------------

  /// Finds likely beats from the mixed track's energy.
  ///
  /// This is onset detection, not a trained model: it is reliable for music
  /// with a clear pulse and honest about the limits of that approach.
  Future<List<int>> detectBeats({int maxBeats = 160}) async {
    if (_lastLeft == null) await mix();

    final left = _lastLeft;
    final right = _lastRight;
    if (left == null || right == null || left.isEmpty) return const [];

    const window = 1024;
    final energies = <double>[];
    for (var start = 0; start + window <= left.length; start += window) {
      var sum = 0.0;
      for (var index = start; index < start + window; index += 1) {
        final value = (left[index] + right[index]) * 0.5;
        sum += value * value;
      }
      energies.add(sum / window);
    }
    if (energies.isEmpty) return const [];

    final average = energies.reduce((a, b) => a + b) / energies.length;
    final threshold = average * 1.55;
    final beats = <int>[];
    var lastAt = -100000;

    for (var index = 1; index < energies.length - 1; index += 1) {
      final energy = energies[index];
      final rising =
          energy > energies[index - 1] && energy >= energies[index + 1];
      final timeMs = ((index * window) * 1000 / sampleRate).round();
      if (rising && energy > threshold && timeMs - lastAt > 240) {
        beats.add(timeMs);
        lastAt = timeMs;
        if (beats.length >= maxBeats) break;
      }
    }
    return beats;
  }

  /// Peak envelope for a waveform display.
  static List<double> peaks(WavAudio wav, int buckets) {
    if (buckets <= 0 || wav.samples.isEmpty) return const [];
    final result = List<double>.filled(buckets, 0);
    final channels = wav.channels.clamp(1, 2);
    final frames = wav.frameCount;
    if (frames == 0) return result;

    for (var bucket = 0; bucket < buckets; bucket += 1) {
      final start = (frames * bucket / buckets).floor();
      final end = math.min(frames, (frames * (bucket + 1) / buckets).ceil());
      var peak = 0;
      for (var frame = start; frame < end; frame += 1) {
        final sample = wav.samples[frame * channels].abs();
        if (sample > peak) peak = sample;
      }
      result[bucket] = peak / 32768.0;
    }
    return result;
  }

  /// Peaks of the mixed project audio, for the timeline ruler.
  static List<double> mixPeaks(
    Float32List left,
    Float32List right,
    int buckets,
  ) {
    if (buckets <= 0 || left.isEmpty) return const [];
    final result = List<double>.filled(buckets, 0);
    for (var bucket = 0; bucket < buckets; bucket += 1) {
      final start = (left.length * bucket / buckets).floor();
      final end = math.min(left.length, (left.length * (bucket + 1) / buckets).ceil());
      var peak = 0.0;
      for (var index = start; index < end; index += 1) {
        final value = math.max(left[index].abs(), right[index].abs());
        if (value > peak) peak = value;
      }
      result[bucket] = peak;
    }
    return result;
  }

  static int _toInt16(double value) {
    final scaled = (value.clamp(-1.0, 1.0) * 32767).round();
    return scaled;
  }
}

// ---------------------------------------------------------------------------
// Biquad filters
// ---------------------------------------------------------------------------

class _Biquad {
  _Biquad(this.b0, this.b1, this.b2, this.a1, this.a2);

  final double b0;
  final double b1;
  final double b2;
  final double a1;
  final double a2;

  double _x1 = 0;
  double _x2 = 0;
  double _y1 = 0;
  double _y2 = 0;

  void reset() {
    _x1 = 0;
    _x2 = 0;
    _y1 = 0;
    _y2 = 0;
  }

  void process(Float32List samples) {
    for (var index = 0; index < samples.length; index += 1) {
      final x = samples[index];
      final y = b0 * x + b1 * _x1 + b2 * _x2 - a1 * _y1 - a2 * _y2;
      _x2 = _x1;
      _x1 = x;
      _y2 = _y1;
      _y1 = y;
      samples[index] = y.clamp(-1.0, 1.0);
    }
  }

  factory _Biquad.lowPass(double frequency, int sampleRate) {
    final w0 = 2 * math.pi * frequency / sampleRate;
    final cos = math.cos(w0);
    final alpha = math.sin(w0) / (2 * 0.707);
    final a0 = 1 + alpha;
    return _Biquad(
      (1 - cos) / 2 / a0,
      (1 - cos) / a0,
      (1 - cos) / 2 / a0,
      -2 * cos / a0,
      (1 - alpha) / a0,
    );
  }

  factory _Biquad.highPass(double frequency, int sampleRate) {
    final w0 = 2 * math.pi * frequency / sampleRate;
    final cos = math.cos(w0);
    final alpha = math.sin(w0) / (2 * 0.707);
    final a0 = 1 + alpha;
    return _Biquad(
      (1 + cos) / 2 / a0,
      -(1 + cos) / a0,
      (1 + cos) / 2 / a0,
      -2 * cos / a0,
      (1 - alpha) / a0,
    );
  }

  factory _Biquad.peaking(double frequency, double gainDb, int sampleRate) {
    final a = math.pow(10, gainDb / 40).toDouble();
    final w0 = 2 * math.pi * frequency / sampleRate;
    final cos = math.cos(w0);
    final alpha = math.sin(w0) / (2 * 1.2);
    final a0 = 1 + alpha / a;
    return _Biquad(
      (1 + alpha * a) / a0,
      -2 * cos / a0,
      (1 - alpha * a) / a0,
      -2 * cos / a0,
      (1 - alpha / a) / a0,
    );
  }

  factory _Biquad.lowShelf(double frequency, double gainDb, int sampleRate) {
    return _shelf(frequency, gainDb, sampleRate, low: true);
  }

  factory _Biquad.highShelf(double frequency, double gainDb, int sampleRate) {
    return _shelf(frequency, gainDb, sampleRate, low: false);
  }

  static _Biquad _shelf(
    double frequency,
    double gainDb,
    int sampleRate, {
    required bool low,
  }) {
    final a = math.pow(10, gainDb / 40).toDouble();
    final w0 = 2 * math.pi * frequency / sampleRate;
    final cos = math.cos(w0);
    final sin = math.sin(w0);
    final beta = math.sqrt(a) / 1.2;
    final a0 = (a + 1) + (a - 1) * cos + beta * sin;

    if (low) {
      return _Biquad(
        a * ((a + 1) - (a - 1) * cos + beta * sin) / a0,
        2 * a * ((a - 1) - (a + 1) * cos) / a0,
        a * ((a + 1) - (a - 1) * cos - beta * sin) / a0,
        -2 * ((a - 1) + (a + 1) * cos) / a0,
        ((a + 1) + (a - 1) * cos - beta * sin) / a0,
      );
    }

    return _Biquad(
      a * ((a + 1) + (a - 1) * cos + beta * sin) / a0,
      -2 * a * ((a - 1) + (a + 1) * cos) / a0,
      a * ((a + 1) + (a - 1) * cos - beta * sin) / a0,
      2 * ((a - 1) - (a + 1) * cos) / a0,
      ((a + 1) - (a - 1) * cos - beta * sin) / a0,
    );
  }
}

// ---------------------------------------------------------------------------
// Built-in music and sound effects
// ---------------------------------------------------------------------------

/// Synthesises the Studio sound library on the device.
///
/// These are original tones generated by code, not recordings: nothing in this
/// app ships third-party music, and no licence fee is owed for a user's export.
class StudioSoundGenerator {
  const StudioSoundGenerator._();

  static const int sampleRate = 44100;

  static Uint8List generateWav(StudioSoundTrack sound) {
    final wav = generate(sound);
    return WavAudio.encode(
      sampleRate: wav.sampleRate,
      channels: wav.channels,
      samples: wav.samples,
    );
  }

  static WavAudio generate(StudioSoundTrack sound) {
    final frames = (sound.durationMs * sampleRate / 1000).round();
    final left = Float32List(frames);
    final right = Float32List(frames);
    final random = math.Random(sound.id.hashCode);

    switch (sound.id) {
      case 'music_soft_pad':
        _pad(left, right, frames, const [174.61, 220.0, 261.63, 329.63]);
      case 'music_ambient':
        _ambient(left, right, frames, random);
      case 'music_pulse':
        _pulse(left, right, frames, sound.bpm, 1.0);
      case 'music_drive':
        _pulse(left, right, frames, sound.bpm, 1.0);
        _arpeggio(left, right, frames, sound.bpm, const [261.63, 329.63, 392.0, 523.25]);
      case 'sfx_whoosh':
        _noiseSweep(left, right, frames, random, rising: false);
      case 'sfx_riser':
        _noiseSweep(left, right, frames, random, rising: true);
      case 'sfx_impact':
        _impact(left, right, frames, random);
      case 'sfx_pop':
        _pop(left, right, frames);
      case 'sfx_click':
        _click(left, right, frames, random);
      case 'sfx_sparkle':
        _sparkle(left, right, frames, random);
      default:
        break;
    }

    _normalise(left, right);
    final pcm = Int16List(frames * 2);
    for (var index = 0; index < frames; index += 1) {
      pcm[index * 2] = (left[index].clamp(-1.0, 1.0) * 32767).round();
      pcm[index * 2 + 1] = (right[index].clamp(-1.0, 1.0) * 32767).round();
    }

    return WavAudio(sampleRate: sampleRate, channels: 2, samples: pcm);
  }

  static void _pad(
    Float32List left,
    Float32List right,
    int frames,
    List<double> chord,
  ) {
    for (var index = 0; index < frames; index += 1) {
      final t = index / sampleRate;
      var value = 0.0;
      for (var note = 0; note < chord.length; note += 1) {
        final frequency = chord[note];
        final detune = 1 + (note - 1.5) * 0.0015;
        final swell = 0.6 + 0.4 * math.sin(t * 0.24 + note);
        value += math.sin(2 * math.pi * frequency * detune * t) * swell;
        value += math.sin(2 * math.pi * frequency * 2 * t) * 0.12;
      }
      value /= chord.length;
      final fade = _edgeFade(index, frames, sampleRate, 1.6);
      left[index] = value * 0.32 * fade;
      right[index] = value * 0.32 * fade * 0.96;
    }
  }

  static void _ambient(
    Float32List left,
    Float32List right,
    int frames,
    math.Random random,
  ) {
    var lowLeft = 0.0;
    var lowRight = 0.0;
    for (var index = 0; index < frames; index += 1) {
      final t = index / sampleRate;
      lowLeft += (random.nextDouble() * 2 - 1 - lowLeft) * 0.002;
      lowRight += (random.nextDouble() * 2 - 1 - lowRight) * 0.002;
      final drone =
          math.sin(2 * math.pi * 110 * t) * 0.18 +
              math.sin(2 * math.pi * 164.81 * t) * 0.12;
      final fade = _edgeFade(index, frames, sampleRate, 2.5);
      left[index] = (drone + lowLeft * 2) * fade * 0.5;
      right[index] = (drone + lowRight * 2) * fade * 0.5;
    }
  }

  static void _pulse(
    Float32List left,
    Float32List right,
    int frames,
    int bpm,
    double strength,
  ) {
    final beat = 60 / (bpm <= 0 ? 100 : bpm);
    for (var index = 0; index < frames; index += 1) {
      final t = index / sampleRate;
      final phase = (t % beat) / beat;
      final envelope = math.pow(1 - phase, 4).toDouble();
      final tone = math.sin(2 * math.pi * 70 * t) * 0.5 +
          math.sin(2 * math.pi * 140 * t) * 0.18;
      final fade = _edgeFade(index, frames, sampleRate, 0.8);
      final value = tone * envelope * 0.42 * strength * fade;
      left[index] = value;
      right[index] = value;
    }
  }

  static void _arpeggio(
    Float32List left,
    Float32List right,
    int frames,
    int bpm,
    List<double> notes,
  ) {
    final step = 60 / (bpm <= 0 ? 100 : bpm) / 2;
    for (var index = 0; index < frames; index += 1) {
      final t = index / sampleRate;
      final stepIndex = (t / step).floor();
      final note = notes[stepIndex % notes.length];
      final phase = (t % step) / step;
      final envelope = math.pow(1 - phase, 2).toDouble();
      final value = (math.sin(2 * math.pi * note * t) * 0.5 +
              math.sin(2 * math.pi * note * 2 * t) * 0.14) *
          envelope *
          0.16 *
          _edgeFade(index, frames, sampleRate, 0.8);
      left[index] += value;
      right[index] += value * 0.95;
    }
  }

  static void _noiseSweep(
    Float32List left,
    Float32List right,
    int frames,
    math.Random random, {
    required bool rising,
  }) {
    var filtered = 0.0;
    for (var index = 0; index < frames; index += 1) {
      final progress = index / math.max(1, frames - 1);
      final cutoff = rising ? 0.002 + progress * 0.2 : 0.2 - progress * 0.19;
      final noise = random.nextDouble() * 2 - 1;
      filtered += (noise - filtered) * cutoff.clamp(0.001, 0.6);
      final envelope = rising ? progress * progress : math.pow(1 - progress, 2);
      final pan = 0.5 + 0.35 * math.sin(progress * math.pi);
      left[index] = filtered * envelope * 0.8 * (1 - pan);
      right[index] = filtered * envelope * 0.8 * pan;
    }
  }

  static void _impact(
    Float32List left,
    Float32List right,
    int frames,
    math.Random random,
  ) {
    for (var index = 0; index < frames; index += 1) {
      final t = index / sampleRate;
      final envelope = math.exp(-t * 6);
      final boom = math.sin(2 * math.pi * 54 * t) * envelope;
      final noise = (random.nextDouble() * 2 - 1) * envelope * 0.18;
      final value = (boom + noise) * 0.9;
      left[index] = value;
      right[index] = value;
    }
  }

  static void _pop(Float32List left, Float32List right, int frames) {
    for (var index = 0; index < frames; index += 1) {
      final t = index / sampleRate;
      final envelope = math.exp(-t * 34);
      final value = math.sin(2 * math.pi * (620 - t * 900) * t) * envelope * 0.7;
      left[index] = value;
      right[index] = value;
    }
  }

  static void _click(
    Float32List left,
    Float32List right,
    int frames,
    math.Random random,
  ) {
    for (var index = 0; index < frames; index += 1) {
      final t = index / sampleRate;
      final envelope = math.exp(-t * 190);
      final value = ((random.nextDouble() * 2 - 1) * 0.6 +
              math.sin(2 * math.pi * 1800 * t) * 0.4) *
          envelope;
      left[index] = value;
      right[index] = value;
    }
  }

  static void _sparkle(
    Float32List left,
    Float32List right,
    int frames,
    math.Random random,
  ) {
    for (var index = 0; index < frames; index += 1) {
      final t = index / sampleRate;
      var value = 0.0;
      for (var sparkle = 0; sparkle < 7; sparkle += 1) {
        final start = random.nextDouble() * 0.6;
        if (t < start) continue;
        final local = t - start;
        final frequency = 1200 + random.nextDouble() * 2800;
        value += math.sin(2 * math.pi * frequency * local) *
            math.exp(-local * 9) *
            0.12;
      }
      final fade = _edgeFade(index, frames, sampleRate, 0.2);
      left[index] = value * fade;
      right[index] = value * fade * 0.9;
    }
  }

  static double _edgeFade(int index, int frames, int rate, double seconds) {
    final fadeFrames = (seconds * rate).round().clamp(1, frames ~/ 2);
    if (index < fadeFrames) return index / fadeFrames;
    if (index > frames - fadeFrames) {
      return (frames - index) / fadeFrames;
    }
    return 1;
  }

  static void _normalise(Float32List left, Float32List right) {
    var peak = 0.0;
    for (var index = 0; index < left.length; index += 1) {
      final value = math.max(left[index].abs(), right[index].abs());
      if (value > peak) peak = value;
    }
    if (peak <= 0.0001) return;
    final gain = (0.85 / peak).clamp(0.0, 4.0);
    for (var index = 0; index < left.length; index += 1) {
      left[index] = (left[index] * gain).clamp(-1.0, 1.0);
      right[index] = (right[index] * gain).clamp(-1.0, 1.0);
    }
  }
}
