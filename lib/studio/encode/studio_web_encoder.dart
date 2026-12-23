import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:yoked_in/ai/movies/encode/mp4_muxer.dart';
import 'package:yoked_in/ai/movies/voice/wav_audio.dart';
import 'package:yoked_in/studio/encode/studio_encoder.dart';

// ---------------------------------------------------------------------------
// WebCodecs bindings
// ---------------------------------------------------------------------------

@JS('VideoEncoder')
extension type _VideoEncoder._(JSObject _) implements JSObject {
  external _VideoEncoder(JSObject init);
  external void configure(JSObject config);
  external void encode(JSObject frame, JSObject options);
  external JSPromise<JSAny?> flush();
  external void close();
  external int get encodeQueueSize;
}

@JS('AudioEncoder')
extension type _AudioEncoder._(JSObject _) implements JSObject {
  external _AudioEncoder(JSObject init);
  external void configure(JSObject config);
  external void encode(JSObject data);
  external JSPromise<JSAny?> flush();
  external void close();
  external int get encodeQueueSize;
}

@JS('AudioData')
extension type _AudioData._(JSObject _) implements JSObject {
  external _AudioData(JSObject init);
  external void close();
}

@JS('Float32Array')
extension type _Float32Array._(JSObject _) implements JSObject {
  external _Float32Array(int length);
  external void set(JSAny array);
}

@JS('VideoFrame')
extension type _VideoFrame._(JSObject _) implements JSObject {
  external _VideoFrame(JSObject source, JSObject init);
  external void close();
}

@JS('OffscreenCanvas')
extension type _OffscreenCanvas._(JSObject _) implements JSObject {
  external _OffscreenCanvas(int width, int height);
  external JSObject? getContext(String type);
}

@JS('globalThis')
external JSObject get _globalThis;

/// H.264 video and AAC audio in the browser, muxed into a real MP4 here in
/// Dart.
///
/// The audio is the important part: the old Movie Studio web export could only
/// write a silent file because browser speech cannot be captured. Studio mixes
/// its own audio in Dart (see [StudioAudioEngine]), so the browser only has to
/// encode PCM it already has, and the muxer writes one AAC track. When a
/// browser cannot encode AAC, the export says so instead of pretending.
class StudioWebEncoder implements StudioEncoder {
  _VideoEncoder? _video;
  _AudioEncoder? _audio;
  _OffscreenCanvas? _canvas;
  JSObject? _context;
  JSObject? _imageData;
  Mp4Muxer? _muxer;

  int _width = 0;
  int _height = 0;
  int _fps = 30;
  int _framesSubmitted = 0;
  int _audioChannels = 2;
  int _audioSampleRate = 44100;

  Uint8List? _avcC;
  Uint8List? _aacConfig;

  /// How many AAC packets the browser handed back, for the export log.
  int _audioPackets = 0;

  Object? _videoError;
  Object? _audioError;
  String _warning = '';

  JSFunction? _videoOutput;
  JSFunction? _videoErrorCallback;
  JSFunction? _audioOutput;
  JSFunction? _audioErrorCallback;

  bool _started = false;
  bool _closed = false;

  @override
  String get name => 'Browser WebCodecs (H.264 + AAC)';

  @override
  bool get supportsAudioTrack => true;

  @override
  String get warning => _warning;

  static bool get isSupported {
    try {
      return _globalThis.has('VideoEncoder');
    } catch (_) {
      return false;
    }
  }

  /// H.264 baseline (42E0) at the lowest level that fits the coded area.
  /// Chrome rejects a level 3.1 stream for 1080p (1920x1088 exceeds the
  /// 921,600 coded pixels a level 3.1 decoder must handle).
  static String _avcCodec(int width, int height) {
    final codedArea = width * height;
    if (codedArea <= 921600) return 'avc1.42E01F'; // level 3.1: up to 720p
    if (codedArea <= 2097152) return 'avc1.42E028'; // level 4.0: up to 1080p
    if (codedArea <= 3686400) return 'avc1.42E032'; // level 5.0: up to 1440p
    return 'avc1.42E033'; // level 5.1: 4K
  }

  @override
  Future<void> start(StudioEncodeRequest request) async {
    if (!isSupported) {
      throw const StudioEncodeException(
        'This browser cannot encode video. Open Studio in Chrome, Edge or '
        'another browser with WebCodecs support.',
      );
    }

    _width = request.width;
    _height = request.height;
    _fps = request.fps <= 0 ? 30 : request.fps;
    _framesSubmitted = 0;
    _avcC = null;
    _aacConfig = null;
    _videoError = null;
    _audioError = null;
    _warning = '';

    _muxer = Mp4Muxer(width: _width, height: _height, fps: _fps);

    final canvas = _OffscreenCanvas(_width, _height);
    final context = canvas.getContext('2d');
    if (context == null) {
      throw const StudioEncodeException(
        'This browser could not prepare the video canvas.',
      );
    }
    _canvas = canvas;
    _context = context;
    _imageData = context.callMethod<JSObject>(
      'createImageData'.toJS,
      _width.toJS,
      _height.toJS,
    );

    _videoOutput = ((JSAny chunk, JSAny? metadata) {
      _onVideoChunk(chunk, metadata);
    }).toJS;
    _videoErrorCallback = ((JSAny? error) {
      _videoError = error?.dartify() ?? 'unknown encoder error';
    }).toJS;

    final encoder = _VideoEncoder(
      <String, Object?>{
        'output': _videoOutput,
        'error': _videoErrorCallback,
        'latencyMode': 'quality',
      }.jsify()! as JSObject,
    );

    final bitrate = request.bitrateKbps * 1000;
    try {
      encoder.configure(
        <String, Object?>{
          'codec': _avcCodec(_width, _height),
          'width': _width,
          'height': _height,
          'bitrate': bitrate,
          'framerate': _fps,
          'avc': {'format': 'avc'},
        }.jsify()! as JSObject,
      );
    } catch (error) {
      throw StudioEncodeException(
        'This browser rejected H.264 encoding at ${_width}x$_height. '
        'Try a lower export size.',
      );
    }

    _video = encoder;
    _started = true;
    _closed = false;

    // Audio first: it is small, it is already mixed, and doing it up front
    // means the muxer knows whether the file has a sound track before the long
    // frame loop starts.
    final bytes = request.audioWavBytes;
    if (bytes != null && bytes.isNotEmpty) {
      await _encodeAudio(bytes, request.audioKbps);
    }
  }

  // -----------------------------------------------------------------------
  // Audio
  // -----------------------------------------------------------------------

  Future<void> _encodeAudio(Uint8List wavBytes, int audioKbps) async {
    final wav = WavAudio.tryParse(wavBytes);
    if (wav == null || wav.samples.isEmpty) {
      _warning = 'The mixed audio could not be read, so this export is silent.';
      return;
    }

    if (!_globalThis.has('AudioEncoder')) {
      _warning =
          'This browser has no audio encoder, so the MP4 was exported silent.';
      return;
    }

    _audioChannels = wav.channels.clamp(1, 2);
    _audioSampleRate = wav.sampleRate;
    debugPrint(
      'Studio encode audio: ${wav.frameCount} frames, '
      '${wav.sampleRate} Hz, ${wav.channels} ch',
    );

    _audioOutput = ((JSAny chunk, JSAny? metadata) {
      _onAudioChunk(chunk, metadata);
    }).toJS;
    _audioErrorCallback = ((JSAny? error) {
      _audioError = error?.dartify() ?? 'unknown audio encoder error';
    }).toJS;

    final encoder = _AudioEncoder(
      <String, Object?>{
        'output': _audioOutput,
        'error': _audioErrorCallback,
      }.jsify()! as JSObject,
    );

    try {
      encoder.configure(
        <String, Object?>{
          'codec': 'mp4a.40.2',
          'sampleRate': _audioSampleRate,
          'numberOfChannels': _audioChannels,
          'bitrate': math.max(64000, audioKbps * 1000),
        }.jsify()! as JSObject,
      );
    } catch (error) {
      _warning =
          'This browser cannot encode AAC audio, so the MP4 was exported '
          'silent. Chrome or Edge can include the audio track.';
      try {
        encoder.close();
      } catch (_) {}
      return;
    }

    _audio = encoder;

    const chunkFrames = 4096;
    final frames = wav.frameCount;
    final channels = _audioChannels;
    final sourceChannels = wav.channels;

    for (var start = 0; start < frames; start += chunkFrames) {
      final count = math.min(chunkFrames, frames - start);
      final planar = Float32List(count * channels);
      for (var frame = 0; frame < count; frame += 1) {
        final sourceFrame = start + frame;
        final left =
            wav.samples[sourceFrame * sourceChannels] / 32768.0;
        planar[frame] = left;
        if (channels == 2) {
          final right = sourceChannels > 1
              ? wav.samples[sourceFrame * sourceChannels + 1] / 32768.0
              : left;
          planar[count + frame] = right;
        }
      }

      final typed = _Float32Array(planar.length);
      typed.set(planar.toJS);

      final data = _AudioData(
        <String, Object?>{
          'format': 'f32-planar',
          'sampleRate': _audioSampleRate,
          'numberOfFrames': count,
          'numberOfChannels': channels,
          'timestamp': (start * 1000000 / _audioSampleRate).round(),
          'data': typed,
        }.jsify()! as JSObject,
      );

      try {
        encoder.encode(data);
      } finally {
        data.close();
      }

      while (encoder.encodeQueueSize > 24) {
        await Future<void>.delayed(const Duration(milliseconds: 4));
      }
    }

    try {
      await encoder.flush().toDart;
    } catch (error) {
      _audioError = error;
    }

    if (_audioError != null) {
      _warning = 'The browser audio encoder failed, so the MP4 is silent.';
      _audio = null;
      return;
    }

    final muxer = _muxer;
    if (muxer == null) return;

    debugPrint('Studio encode audio: $_audioPackets AAC packet(s) muxed');

    final config = _aacConfig ?? _fallbackAudioConfig();
    if (config == null) {
      _warning =
          'The browser did not report its AAC configuration, so the MP4 was '
          'exported silent.';
      return;
    }

    muxer.setAudioConfig(
      sampleRate: _audioSampleRate,
      channels: _audioChannels,
      audioSpecificConfig: config,
    );
  }

  /// AAC-LC AudioSpecificConfig, used when the browser omits the description.
  Uint8List? _fallbackAudioConfig() {
    const rates = [
      96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000,
      11025, 8000, 7350,
    ];
    final index = rates.indexOf(_audioSampleRate);
    if (index < 0) return null;

    return Uint8List.fromList([
      (2 << 3) | ((index >> 1) & 0x07),
      ((index & 0x01) << 7) | ((_audioChannels & 0x0F) << 3),
    ]);
  }

  void _onAudioChunk(JSAny chunk, JSAny? metadata) {
    final muxer = _muxer;
    if (muxer == null) return;

    try {
      final object = chunk as JSObject;

      if (_aacConfig == null && metadata != null) {
        final config =
            (metadata as JSObject).getProperty<JSAny?>('decoderConfig'.toJS);
        if (config != null) {
          final description =
              (config as JSObject).getProperty<JSAny?>('description'.toJS);
          final bytes = _toBytes(description);
          if (bytes != null && bytes.isNotEmpty) _aacConfig = bytes;
        }
      }

      final bytes = _chunkBytes(object);
      if (bytes == null || bytes.isEmpty) return;

      final timestamp =
          (object.getProperty<JSAny?>('timestamp'.toJS) as JSNumber?)
                  ?.toDartInt ??
              0;
      final duration =
          (object.getProperty<JSAny?>('duration'.toJS) as JSNumber?)
                  ?.toDartInt ??
              0;

      muxer.addAudioSample(
        Mp4AudioSample(
          bytes: bytes,
          timestampUs: math.max(0, timestamp),
          durationUs: duration,
        ),
      );
      _audioPackets += 1;
    } catch (error) {
      _audioError = error;
    }
  }

  // -----------------------------------------------------------------------
  // Video
  // -----------------------------------------------------------------------

  void _onVideoChunk(JSAny chunk, JSAny? metadata) {
    final muxer = _muxer;
    if (muxer == null) return;

    try {
      final object = chunk as JSObject;

      if (_avcC == null && metadata != null) {
        final config =
            (metadata as JSObject).getProperty<JSAny?>('decoderConfig'.toJS);
        if (config != null) {
          final record =
              (config as JSObject).getProperty<JSAny?>('description'.toJS);
          final bytes = _toBytes(record);
          if (bytes != null && bytes.isNotEmpty) {
            _avcC = bytes;
            muxer.setVideoConfig(bytes);
          }
        }
      }

      final bytes = _chunkBytes(object);
      if (bytes == null || bytes.isEmpty) return;

      final type =
          object.getProperty<JSAny?>('type'.toJS)?.dartify()?.toString();
      final timestamp =
          (object.getProperty<JSAny?>('timestamp'.toJS) as JSNumber?)
                  ?.toDartInt ??
              0;
      final duration =
          (object.getProperty<JSAny?>('duration'.toJS) as JSNumber?)
                  ?.toDartInt ??
              0;

      muxer.addVideoSample(
        Mp4VideoSample(
          bytes: bytes,
          isKeyFrame: type == 'key',
          timestampUs: timestamp,
          durationUs: duration,
        ),
      );
    } catch (error) {
      _videoError = error;
    }
  }

  @override
  Future<void> addFrame({
    required Uint8List rgba,
    required int timestampMs,
    required bool keyFrame,
  }) async {
    if (!_started) {
      throw const StudioEncodeException('The encoder has not been started.');
    }
    if (_videoError != null) {
      throw StudioEncodeException('The browser video encoder failed: $_videoError');
    }

    final expected = _width * _height * 4;
    if (rgba.length != expected) {
      throw StudioEncodeException(
        'Frame pixel data was ${rgba.length} bytes, expected $expected.',
      );
    }

    final context = _context;
    final imageData = _imageData;
    final canvas = _canvas;
    final encoder = _video;

    if (context == null ||
        imageData == null ||
        canvas == null ||
        encoder == null) {
      throw const StudioEncodeException('The video encoder was closed.');
    }

    final data = imageData.getProperty<JSObject>('data'.toJS);
    data.callMethod<JSAny?>('set'.toJS, rgba.toJS);
    context.callMethod<JSAny?>('putImageData'.toJS, imageData, 0.toJS, 0.toJS);

    final frame = _VideoFrame(
      canvas,
      <String, Object?>{
        'timestamp': timestampMs * 1000,
        'duration': (1000000 / _fps).round(),
      }.jsify()! as JSObject,
    );

    try {
      encoder.encode(
        frame,
        <String, Object?>{'keyFrame': keyFrame}.jsify()! as JSObject,
      );
    } finally {
      frame.close();
    }

    _framesSubmitted += 1;

    while (encoder.encodeQueueSize > 12) {
      await Future<void>.delayed(const Duration(milliseconds: 4));
      if (_videoError != null) break;
    }
  }

  @override
  Future<StudioEncodeResult> finish() async {
    final encoder = _video;
    final muxer = _muxer;

    if (!_started || encoder == null || muxer == null) {
      throw const StudioEncodeException(
        'Nothing was rendered, so there is nothing to encode.',
      );
    }

    try {
      await encoder.flush().toDart;

      if (_videoError != null) {
        throw StudioEncodeException(
          'The browser video encoder failed: $_videoError',
        );
      }
      if (_avcC == null) {
        throw const StudioEncodeException(
          'The browser encoder produced no video configuration, so the file '
          'cannot be written. Try another export size.',
        );
      }

      final bytes = muxer.build();
      return StudioEncodeResult(
        bytes: bytes,
        width: _width,
        height: _height,
        durationMs: (_framesSubmitted * 1000 / _fps).round(),
        sizeBytes: bytes.length,
        hasAudio: muxer.hasAudio,
        container: 'mp4',
      );
    } finally {
      _close();
    }
  }

  @override
  Future<void> cancel() async {
    _close();
  }

  @override
  void dispose() {
    _close();
  }

  void _close() {
    if (_closed) return;
    _closed = true;
    _started = false;

    try {
      _video?.close();
    } catch (error) {
      debugPrint('Studio web video close failed: $error');
    }
    try {
      _audio?.close();
    } catch (error) {
      debugPrint('Studio web audio close failed: $error');
    }

    _video = null;
    _audio = null;
    _canvas = null;
    _context = null;
    _imageData = null;
    _videoOutput = null;
    _videoErrorCallback = null;
    _audioOutput = null;
    _audioErrorCallback = null;
    _muxer = null;
  }

  Uint8List? _chunkBytes(JSObject object) {
    try {
      final length =
          (object.getProperty<JSAny?>('byteLength'.toJS) as JSNumber?)
                  ?.toDartInt ??
              0;
      if (length <= 0) return null;
      final out = Uint8List(length);
      object.callMethod<JSAny?>('copyTo'.toJS, out.toJS);
      return out;
    } catch (_) {
      return null;
    }
  }

  Uint8List? _toBytes(JSAny? value) {
    if (value == null) return null;
    try {
      final object = value as JSObject;
      if (object.has('buffer')) {
        final buffer =
            object.getProperty<JSArrayBuffer>('buffer'.toJS).toDart;
        final offset =
            (object.getProperty<JSAny?>('byteOffset'.toJS) as JSNumber?)
                    ?.toDartInt ??
                0;
        final length =
            (object.getProperty<JSAny?>('byteLength'.toJS) as JSNumber?)
                    ?.toDartInt ??
                buffer.lengthInBytes;
        return buffer.asUint8List(offset, length);
      }
      final buffer = object as JSArrayBuffer;
      return buffer.toDart.asUint8List();
    } catch (_) {
      return null;
    }
  }
}
