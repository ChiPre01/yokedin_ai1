import 'package:flutter/foundation.dart';
import 'package:record/record.dart';
import 'package:yoked_in/studio/media/studio_media_source.dart';

/// Records a voiceover with the device microphone.
///
/// Audio only, written to a local file, never uploaded. The recording becomes a
/// normal audio clip, so it can be trimmed, faded and mixed like anything else.
class StudioVoiceRecorder {
  StudioVoiceRecorder({StudioMediaPlatform? platform})
      : platform = platform ?? createStudioMediaPlatform();

  final StudioMediaPlatform platform;
  final AudioRecorder _recorder = AudioRecorder();

  bool _recording = false;
  String _path = '';

  bool get isRecording => _recording;

  /// The web build can record, but the result is a blob URL rather than a file;
  /// Studio keeps voiceover recording to the mobile builds where the file is
  /// durable and mixable by the native decoder.
  bool get isSupported => !kIsWeb;

  /// Starts recording and returns false when the microphone is unavailable.
  Future<bool> start() async {
    if (!isSupported || _recording) return false;
    try {
      if (!await _recorder.hasPermission()) return false;
      final directory = await platform.workDirectory();
      if (directory.isEmpty) return false;
      _path = '$directory/voiceover_${DateTime.now().millisecondsSinceEpoch}.wav';
      await _recorder.start(
        const RecordConfig(
          encoder: AudioEncoder.wav,
          sampleRate: 44100,
          numChannels: 1,
          bitRate: 128000,
        ),
        path: _path,
      );
      _recording = true;
      return true;
    } catch (error) {
      debugPrint('Studio voiceover could not start: $error');
      return false;
    }
  }

  /// Stops and returns the recorded file path, or null when nothing was made.
  Future<String?> stop() async {
    if (!_recording) return null;
    _recording = false;
    try {
      final path = await _recorder.stop();
      return path ?? (_path.isEmpty ? null : _path);
    } catch (error) {
      debugPrint('Studio voiceover could not stop: $error');
      return null;
    }
  }

  Future<void> dispose() async {
    if (_recording) {
      try {
        await _recorder.stop();
      } catch (_) {}
      _recording = false;
    }
    await _recorder.dispose();
  }
}
