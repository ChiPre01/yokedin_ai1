import 'dart:typed_data';

/// A 16-bit PCM WAV file in memory.
///
/// The device speech engines write PCM WAV, and this app needs four things from
/// those files that no player API gives directly: the real duration (so
/// subtitles stay on the clock), the samples (so several lines can be mixed
/// into one track), the sample rate (so lines from different voices line up) and
/// the channel count.
///
/// A file that cannot be read as 16-bit PCM is not guessed at: [tryParse]
/// returns null and the caller falls back to an estimated duration.
class WavAudio {
  const WavAudio({
    required this.sampleRate,
    required this.channels,
    required this.samples,
  });

  final int sampleRate;
  final int channels;

  /// Interleaved signed 16-bit samples.
  final Int16List samples;

  int get frameCount => channels <= 0 ? 0 : samples.length ~/ channels;

  int get durationMs =>
      sampleRate <= 0 ? 0 : (frameCount * 1000 / sampleRate).round();

  bool get isEmpty => samples.isEmpty;

  /// Reads [bytes] as a WAV file, or returns null when it is not 16-bit PCM.
  static WavAudio? tryParse(Uint8List bytes) {
    if (bytes.length < 44) return null;
    if (!_tag(bytes, 0, 'RIFF') || !_tag(bytes, 8, 'WAVE')) return null;

    final view =
        ByteData.view(bytes.buffer, bytes.offsetInBytes, bytes.length);

    var offset = 12;
    int? sampleRate;
    int? channels;
    int? bitsPerSample;
    int? dataOffset;
    int? dataLength;

    while (offset + 8 <= bytes.length) {
      final id = String.fromCharCodes(bytes.sublist(offset, offset + 4));
      var size = view.getUint32(offset + 4, Endian.little);
      final payload = offset + 8;

      if (id == 'fmt ' && payload + 16 <= bytes.length) {
        channels = view.getUint16(payload + 2, Endian.little);
        sampleRate = view.getUint32(payload + 4, Endian.little);
        bitsPerSample = view.getUint16(payload + 14, Endian.little);
      } else if (id == 'data') {
        dataOffset = payload;
        // Some writers leave a size of 0 or an oversized value; trust the file
        // length instead of reading past the end.
        final available = bytes.length - payload;
        dataLength = size <= 0 || size > available ? available : size;
        break;
      }

      // Chunks are word-aligned.
      if (size.isOdd) size += 1;
      offset = payload + size;
      if (size <= 0) break;
    }

    if (channels == null ||
        sampleRate == null ||
        bitsPerSample != 16 ||
        dataOffset == null ||
        dataLength == null ||
        channels <= 0 ||
        sampleRate <= 0 ||
        dataLength < 2) {
      return null;
    }

    final usable = dataLength - (dataLength % (2 * channels));
    if (usable <= 0) return null;

    final samples = Int16List(usable ~/ 2);
    for (var index = 0; index < samples.length; index += 1) {
      samples[index] = view.getInt16(dataOffset + index * 2, Endian.little);
    }

    return WavAudio(
      sampleRate: sampleRate,
      channels: channels,
      samples: samples,
    );
  }

  /// Writes a 16-bit PCM WAV file.
  static Uint8List encode({
    required int sampleRate,
    required int channels,
    required Int16List samples,
  }) {
    final dataBytes = samples.length * 2;
    final out = Uint8List(44 + dataBytes);
    final view = ByteData.view(out.buffer);

    void tag(int at, String value) {
      for (var index = 0; index < value.length; index += 1) {
        out[at + index] = value.codeUnitAt(index);
      }
    }

    tag(0, 'RIFF');
    view.setUint32(4, 36 + dataBytes, Endian.little);
    tag(8, 'WAVE');
    tag(12, 'fmt ');
    view.setUint32(16, 16, Endian.little);
    view.setUint16(20, 1, Endian.little); // PCM
    view.setUint16(22, channels, Endian.little);
    view.setUint32(24, sampleRate, Endian.little);
    view.setUint32(28, sampleRate * channels * 2, Endian.little);
    view.setUint16(32, channels * 2, Endian.little);
    view.setUint16(34, 16, Endian.little);
    tag(36, 'data');
    view.setUint32(40, dataBytes, Endian.little);

    for (var index = 0; index < samples.length; index += 1) {
      view.setInt16(44 + index * 2, samples[index], Endian.little);
    }

    return out;
  }

  static bool _tag(Uint8List bytes, int offset, String value) {
    if (offset + value.length > bytes.length) return false;
    for (var index = 0; index < value.length; index += 1) {
      if (bytes[offset + index] != value.codeUnitAt(index)) return false;
    }
    return true;
  }
}
