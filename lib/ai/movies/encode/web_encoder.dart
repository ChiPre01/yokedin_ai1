import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:flutter/foundation.dart';
import 'package:yoked_in/ai/movies/encode/movie_encoder.dart';
import 'package:yoked_in/ai/movies/encode/mp4_muxer.dart';
import 'package:yoked_in/ai/movies/models/movie_model.dart';

// ---------------------------------------------------------------------
// WebCodecs bindings
//
// Declared here rather than pulled in from another package so the encoder has
// exactly one dependency: the browser. Only the handful of members this file
// calls are declared.
// ---------------------------------------------------------------------

@JS('VideoEncoder')
extension type _VideoEncoder._(JSObject _) implements JSObject {
  external _VideoEncoder(JSObject init);
  external void configure(JSObject config);
  external void encode(JSObject frame, JSObject options);
  external JSPromise<JSAny?> flush();
  external void close();
  external int get encodeQueueSize;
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

/// Encodes H.264 in the browser with WebCodecs and writes the MP4 here in Dart.
///
/// The previous validation pass proved that Chrome 157 can encode H.264 through
/// WebCodecs but that MediaRecorder drops the audio track; this path never uses
/// MediaRecorder. Frames go straight from the renderer's canvas into
/// `VideoEncoder`, and the encoded chunks are muxed by [Mp4Muxer], so the file
/// is a real MP4 whose tracks are known exactly.
///
/// There is no audio track on the web: the browser's speech synthesis cannot be
/// captured to a file, and this export refuses to pretend otherwise. Subtitles
/// are burned into every frame by the renderer, and the UI labels the result a
/// silent export.
class WebMovieEncoder implements MovieEncoder {
  WebMovieEncoder();

  _VideoEncoder? _encoder;
  _OffscreenCanvas? _canvas;
  JSObject? _context;
  JSObject? _imageData;
  Mp4Muxer? _activeMuxer;
  int _width = 0;
  int _height = 0;
  int _fps = MovieRenderProfile.fps;
  int _framesSubmitted = 0;
  Uint8List? _avcC;

  /// Terminal errors reported by the browser encoder.
  Object? _error;

  /// Keeps the JS callbacks alive for the encoder's lifetime; a collected
  /// closure would silently stop delivering chunks.
  JSFunction? _outputCallback;
  JSFunction? _errorCallback;

  bool _started = false;
  bool _closed = false;

  @override
  String get name => 'Browser WebCodecs (H.264)';

  /// Speech cannot be captured from the browser, so this encoder never claims
  /// an audio track.
  @override
  bool get supportsAudioTrack => false;

  /// True when this browser exposes a WebCodecs video encoder.
  static bool get isSupported {
    try {
      return _globalThis.has('VideoEncoder');
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> start(MovieEncodeRequest request) async {
    if (!isSupported) {
      throw const MovieEncodeException(
        'This browser cannot encode video. Open Movie Studio in Chrome, Edge '
        'or another browser with WebCodecs support.',
      );
    }

    _width = request.profile.width;
    _height = request.profile.height;
    _fps = request.fps <= 0 ? MovieRenderProfile.fps : request.fps;

    _activeMuxer = Mp4Muxer(width: _width, height: _height, fps: _fps);
    _error = null;
    _framesSubmitted = 0;
    _avcC = null;

    final canvas = _OffscreenCanvas(_width, _height);
    final context = canvas.getContext('2d');
    if (context == null) {
      throw const MovieEncodeException(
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

    _outputCallback = ((JSAny chunk, JSAny? metadata) {
      _onChunk(chunk, metadata);
    }).toJS;

    _errorCallback = ((JSAny? error) {
      _error = error?.dartify() ?? 'unknown encoder error';
    }).toJS;

    final init = <String, Object?>{
      'output': _outputCallback,
      'error': _errorCallback,
      'latencyMode': 'quality',
    }.jsify()! as JSObject;

    final encoder = _VideoEncoder(init);

    final bitrate = (request.bitrateKbps > 0
            ? request.bitrateKbps
            : request.profile.videoKbps) *
        1000;

    final config = <String, Object?>{
      'codec': 'avc1.42E01F',
      'width': _width,
      'height': _height,
      'bitrate': bitrate,
      'framerate': _fps,
      // "avc" makes WebCodecs emit AVCC length-prefixed samples plus an
      // AVCDecoderConfigurationRecord, which is exactly what an MP4 needs.
      'avc': {'format': 'avc'},
    }.jsify()! as JSObject;

    try {
      encoder.configure(config);
    } catch (error) {
      throw MovieEncodeException(
        'This browser rejected H.264 encoding at ${_width}x$_height. '
        'Try the Battery Saver profile.',
      );
    }

    _encoder = encoder;
    _started = true;
    _closed = false;
  }

  /// Collects one encoded chunk into the muxer.
  void _onChunk(JSAny chunk, JSAny? metadata) {
    final muxer = _activeMuxer;
    if (muxer == null) return;

    try {
      // Cast once: every field below is read from the same chunk object.
      final object = chunk as JSObject;
      // The decoder configuration arrives with the first chunk and carries the
      // SPS/PPS that the MP4's avcC box needs.
      if (_avcC == null && metadata != null) {
        final config = (metadata as JSObject).getProperty<JSAny?>(
          'decoderConfig'.toJS,
        );
        if (config != null) {
          final record = (config as JSObject)
              .getProperty<JSAny?>('description'.toJS);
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

      final timestampUs =
          (object.getProperty<JSAny?>('timestamp'.toJS) as JSNumber?)
                  ?.toDartInt ??
              0;

      final durationUs =
          (object.getProperty<JSAny?>('duration'.toJS) as JSNumber?)
                  ?.toDartInt ??
              0;

      muxer.addVideoSample(
        Mp4VideoSample(
          bytes: bytes,
          isKeyFrame: type == 'key',
          timestampUs: timestampUs,
          durationUs: durationUs,
        ),
      );
    } catch (error) {
      _error = error;
    }
  }

  Uint8List? _chunkBytes(JSObject obj) {
    try {
      final length = (obj.getProperty<JSAny?>('byteLength'.toJS) as JSNumber?)
              ?.toDartInt ??
          0;
      if (length <= 0) return null;

      final out = Uint8List(length);
      obj.callMethod<JSAny?>('copyTo'.toJS, out.toJS);
      return out;
    } catch (_) {
      return null;
    }
  }

  /// Reads an ArrayBuffer or a typed-array view as bytes.
  Uint8List? _toBytes(JSAny? value) {
    if (value == null) return null;
    try {
      final obj = value as JSObject;
      if (obj.has('buffer')) {
        final buffer =
            obj.getProperty<JSArrayBuffer>('buffer'.toJS).toDart;
        final offset =
            (obj.getProperty<JSAny?>('byteOffset'.toJS) as JSNumber?)
                    ?.toDartInt ??
                0;
        final length =
            (obj.getProperty<JSAny?>('byteLength'.toJS) as JSNumber?)
                    ?.toDartInt ??
                buffer.lengthInBytes;
        return buffer.asUint8List(offset, length);
      }
      final buffer = obj as JSArrayBuffer;
      return buffer.toDart.asUint8List();
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> addFrame({
    required Uint8List rgba,
    required int timestampMs,
    required bool keyFrame,
  }) async {
    if (!_started) {
      throw const MovieEncodeException('The encoder has not been started.');
    }
    if (_error != null) {
      throw MovieEncodeException('The browser video encoder failed: $_error');
    }

    final expected = _width * _height * 4;
    if (rgba.length != expected) {
      throw MovieEncodeException(
        'Frame pixel data was ${rgba.length} bytes, expected $expected.',
      );
    }

    final context = _context;
    final imageData = _imageData;
    final canvas = _canvas;
    final encoder = _encoder;
    if (context == null || imageData == null || canvas == null ||
        encoder == null) {
      throw const MovieEncodeException('The video encoder was closed.');
    }

    // Pixels go into the canvas without any PNG round trip: putImageData is a
    // straight copy, which is the cheapest way to turn bytes into a frame.
    final data = imageData.getProperty<JSObject>('data'.toJS);
    data.callMethod<JSAny?>('set'.toJS, rgba.toJS);
    context.callMethod<JSAny?>('putImageData'.toJS, imageData, 0.toJS, 0.toJS);

    final timestampUs = timestampMs * 1000;

    final frame = _VideoFrame(
      canvas,
      <String, Object?>{
        'timestamp': timestampUs,
        'duration': (1000000 / _fps).round(),
      }.jsify()! as JSObject,
    );

    try {
      encoder.encode(
        frame,
        <String, Object?>{'keyFrame': keyFrame}.jsify()! as JSObject,
      );
    } finally {
      // A VideoFrame holds a GPU-backed buffer; not closing it stalls the
      // encoder after a few dozen frames.
      frame.close();
    }

    _framesSubmitted += 1;

    // Backpressure: the encoder's queue is the only thing that can grow
    // without bound here, so it is drained by yielding to the event loop.
    while (encoder.encodeQueueSize > 12) {
      await Future<void>.delayed(const Duration(milliseconds: 4));
      if (_error != null) break;
    }
  }

  @override
  Future<MovieEncodeResult> finish() async {
    final encoder = _encoder;
    final muxer = _activeMuxer;

    if (!_started || encoder == null || muxer == null) {
      throw const MovieEncodeException(
        'Nothing was rendered, so there is nothing to encode.',
      );
    }

    try {
      await encoder.flush().toDart;

      if (_error != null) {
        throw MovieEncodeException(
          'The browser video encoder failed: $_error',
        );
      }

      if (_avcC == null) {
        throw const MovieEncodeException(
          'The browser encoder produced no video configuration, so the file '
          'cannot be written. Try the Battery Saver profile.',
        );
      }

      final bytes = muxer.build();
      final durationMs =
          (_framesSubmitted * 1000 / _fps).round();

      return MovieEncodeResult(
        bytes: bytes,
        width: _width,
        height: _height,
        durationMs: durationMs,
        sizeBytes: bytes.length,
        // Deliberately false: this export has no audio track.
        hasAudio: false,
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
      _encoder?.close();
    } catch (error) {
      debugPrint('Web video encoder close failed: $error');
    }

    _encoder = null;
    _canvas = null;
    _context = null;
    _imageData = null;
    _outputCallback = null;
    _errorCallback = null;
    _activeMuxer = null;
  }
}
