import 'dart:typed_data';

/// One encoded video sample (a single H.264 access unit).
class Mp4VideoSample {
  const Mp4VideoSample({
    required this.bytes,
    required this.isKeyFrame,
    required this.timestampUs,
    this.durationUs = 0,
  });

  final Uint8List bytes;
  final bool isKeyFrame;
  final int timestampUs;
  final int durationUs;
}

/// One encoded audio sample (a single AAC access unit, 1024 PCM samples).
class Mp4AudioSample {
  const Mp4AudioSample({
    required this.bytes,
    required this.timestampUs,
    this.durationUs = 0,
  });

  final Uint8List bytes;
  final int timestampUs;
  final int durationUs;
}

/// Writes a progressive MP4 (ISO BMFF) from already-encoded H.264/AAC samples.
///
/// Why this exists: a browser gives WebCodecs output as raw encoded chunks with
/// no container, and the mobile FFmpeg package is not usable on the web. A
/// minimal, spec-following muxer keeps the web export a real MP4 with real
/// tracks instead of a MediaRecorder capture of the screen whose audio track
/// cannot be trusted.
///
/// Scope is deliberately narrow:
///  * one video track (AVC, `avc1`, AVCC length-prefixed samples);
///  * one optional audio track (AAC-LC, `mp4a`);
///  * `moov` before `mdat`, one sample per chunk, 32-bit offsets.
///
/// That is enough for every player that matters (browser, Photos, Gallery, VLC)
/// and it is small enough to reason about.
class Mp4Muxer {
  Mp4Muxer({
    required this.width,
    required this.height,
    required int fps,
  })  : _fps = fps <= 0 ? 24 : fps {
    _videoTimescale = _fps * videoSampleDelta;
  }

  final int width;
  final int height;
  final int _fps;
  late final int _videoTimescale;

  /// 512 ticks at 24 fps is exactly 12 288 per second, so frame timing never
  /// accumulates rounding drift the way milliseconds do.
  static const int videoSampleDelta = 512;

  /// H.264 decoder configuration record (`avcC` payload) from the encoder.
  Uint8List? _avcC;
  final List<Mp4VideoSample> _video = [];

  int _audioSampleRate = 0;
  int _audioChannels = 0;
  Uint8List? _audioConfig;
  final List<Mp4AudioSample> _audio = [];

  bool get hasVideo => _video.isNotEmpty;

  bool get hasAudio => _audio.isNotEmpty && _audioConfig != null;

  /// Sets the H.264 configuration record. Required before [build].
  void setVideoConfig(Uint8List avcC) {
    _avcC = avcC;
  }

  void addVideoSample(Mp4VideoSample sample) {
    _video.add(sample);
  }

  /// Declares the audio track. [audioSpecificConfig] is the 2-byte AAC-LC
  /// AudioSpecificConfig that WebCodecs reports as the decoder description.
  void setAudioConfig({
    required int sampleRate,
    required int channels,
    required Uint8List audioSpecificConfig,
  }) {
    _audioSampleRate = sampleRate;
    _audioChannels = channels;
    _audioConfig = audioSpecificConfig;
  }

  void addAudioSample(Mp4AudioSample sample) {
    _audio.add(sample);
  }

  /// Total audio samples (AAC frames) added so far.
  int get audioSampleCount => _audio.length;

  /// Builds the file.
  ///
  /// Throws [StateError] when there is no video at all, because a container
  /// with no picture is not a movie and must not be reported as one.
  Uint8List build() {
    if (_video.isEmpty) {
      throw StateError('There are no video frames to write.');
    }

    final avcC = _avcC;
    if (avcC == null) {
      throw StateError('The video encoder did not report its configuration.');
    }

    final videoDurations = _sampleDurations(
      samples: _video.map((sample) => sample.timestampUs).toList(),
      fallbackUs: (1000000 / _fps).round(),
    );

    final totalVideoTicks =
        videoDurations.fold<int>(0, (sum, us) => sum + _usToVideoTicks(us));

    final audioConfig = _audioConfig;
    final hasAudioTrack = _audio.isNotEmpty && audioConfig != null;

    final audioDurations = hasAudioTrack
        ? _sampleDurations(
            samples: _audio.map((sample) => sample.timestampUs).toList(),
            fallbackUs: (1024 * 1000000 / _audioSampleRate).round(),
          )
        : const <int>[];

    final audioRate = _audioSampleRate <= 0 ? 44100 : _audioSampleRate;
    final totalAudioTicks = hasAudioTrack
        ? audioDurations.fold<int>(
            0,
            (sum, us) => sum + _usToAudioTicks(us, audioRate),
          )
        : 0;

    // ---- sample data ----
    final mdatPayload = BytesBuilder(copy: false);
    final videoOffsets = <int>[];
    for (final sample in _video) {
      videoOffsets.add(mdatPayload.length);
      mdatPayload.add(sample.bytes);
    }

    final audioOffsets = <int>[];
    if (hasAudioTrack) {
      for (final sample in _audio) {
        audioOffsets.add(mdatPayload.length);
        mdatPayload.add(sample.bytes);
      }
    }

    final mdatPayloadBytes = mdatPayload.takeBytes();

    // ---- moov with placeholder offsets, then again with real ones ----
    // Building twice is cheap and keeps the offset arithmetic in one place.
    // Box sizes do not depend on the offset values (they are fixed-width
    // 32-bit fields), so the second pass has identical geometry.
    var moov = _buildMoov(
      avcC: avcC,
      videoDurations: videoDurations,
      totalVideoTicks: totalVideoTicks,
      videoOffsets: List<int>.filled(_video.length, 0),
      hasAudioTrack: hasAudioTrack,
      audioConfig: audioConfig,
      audioDurations: audioDurations,
      totalAudioTicks: totalAudioTicks,
      audioOffsets: List<int>.filled(_audio.length, 0),
    );

    final ftyp = _buildFtyp();
    final mdatHeaderSize = 8;
    final mediaStart = ftyp.length + moov.length + mdatHeaderSize;

    moov = _buildMoov(
      avcC: avcC,
      videoDurations: videoDurations,
      totalVideoTicks: totalVideoTicks,
      videoOffsets: [
        for (final offset in videoOffsets) mediaStart + offset,
      ],
      hasAudioTrack: hasAudioTrack,
      audioConfig: audioConfig,
      audioDurations: audioDurations,
      totalAudioTicks: totalAudioTicks,
      audioOffsets: [
        for (final offset in audioOffsets) mediaStart + offset,
      ],
    );

    final mdat = Uint8List(8 + mdatPayloadBytes.length);
    final view = ByteData.view(mdat.buffer);
    view.setUint32(0, mdat.length);
    mdat.setAll(4, 'mdat'.codeUnits);
    mdat.setAll(8, mdatPayloadBytes);

    final out = Uint8List(ftyp.length + moov.length + mdat.length);
    var cursor = 0;
    out.setAll(cursor, ftyp);
    cursor += ftyp.length;
    out.setAll(cursor, moov);
    cursor += moov.length;
    out.setAll(cursor, mdat);

    return out;
  }

  /// Per-sample durations in microseconds.
  ///
  /// A chunk's own `duration` is used when present; otherwise the gap to the
  /// next timestamp; the last sample uses the previous gap so the track ends
  /// cleanly instead of at zero.
  List<int> _sampleDurations({
    required List<int> samples,
    required int fallbackUs,
  }) {
    if (samples.isEmpty) return const [];
    final durations = List<int>.filled(samples.length, fallbackUs);

    for (var index = 0; index < samples.length - 1; index += 1) {
      final gap = samples[index + 1] - samples[index];
      if (gap > 0) durations[index] = gap;
    }

    if (samples.length > 1) {
      durations[durations.length - 1] = durations[durations.length - 2];
    }

    return durations;
  }

  int _usToVideoTicks(int us) {
    final ticks = (us * _videoTimescale / 1000000).round();
    return ticks <= 0 ? videoSampleDelta : ticks;
  }

  int _usToAudioTicks(int us, int sampleRate) {
    final ticks = (us * sampleRate / 1000000).round();
    return ticks <= 0 ? 1 : ticks;
  }

  // -------------------------------------------------------------------
  // Boxes
  // -------------------------------------------------------------------

  Uint8List _buildFtyp() {
    return _box('ftyp', [
      _ascii('isom'),
      _u32(512),
      _ascii('isom'),
      _ascii('iso2'),
      _ascii('avc1'),
      _ascii('mp41'),
    ]);
  }

  Uint8List _buildMoov({
    required Uint8List avcC,
    required List<int> videoDurations,
    required int totalVideoTicks,
    required List<int> videoOffsets,
    required bool hasAudioTrack,
    required Uint8List? audioConfig,
    required List<int> audioDurations,
    required int totalAudioTicks,
    required List<int> audioOffsets,
  }) {
    // Movie timescale in milliseconds so the player's scrub bar matches the
    // timeline the app showed the user.
    const movieTimescale = 1000;
    final movieDurationMs =
        (totalVideoTicks * movieTimescale / _videoTimescale).round();

    final mvhd = _fullBox('mvhd', 0, 0, () {
      final b = BytesBuilder(copy: false);
      b.add(_u32(0)); // creation time
      b.add(_u32(0)); // modification time
      b.add(_u32(movieTimescale));
      b.add(_u32(movieDurationMs));
      b.add(_u32(0x00010000)); // rate 1.0
      b.add(_u16(0x0100)); // volume 1.0
      b.add(Uint8List(10)); // reserved
      b.add(_identityMatrix());
      b.add(Uint8List(24)); // pre_defined
      b.add(_u32(hasAudioTrack ? 3 : 2)); // next track id
      return b.takeBytes();
    });

    final videoTrack = _videoTrack(
      avcC: avcC,
      durations: videoDurations,
      totalTicks: totalVideoTicks,
      offsets: videoOffsets,
      movieTimescale: movieTimescale,
      movieDurationMs: movieDurationMs,
    );

    final tracks = <Uint8List>[videoTrack];

    if (hasAudioTrack && audioConfig != null) {
      tracks.add(
        _audioTrack(
          config: audioConfig,
          durations: audioDurations,
          totalTicks: totalAudioTicks,
          offsets: audioOffsets,
          movieTimescale: movieTimescale,
          movieDurationMs: movieDurationMs,
        ),
      );
    }

    return _box('moov', [mvhd, ...tracks]);
  }

  Uint8List _videoTrack({
    required Uint8List avcC,
    required List<int> durations,
    required int totalTicks,
    required List<int> offsets,
    required int movieTimescale,
    required int movieDurationMs,
  }) {
    const trackId = 1;

    final tkhd = _fullBox('tkhd', 0, 0x000007, () {
      final b = BytesBuilder(copy: false);
      b.add(_u32(0));
      b.add(_u32(0));
      b.add(_u32(trackId));
      b.add(_u32(0)); // reserved
      b.add(_u32(movieDurationMs));
      b.add(Uint8List(8)); // reserved
      b.add(_u16(0)); // layer
      b.add(_u16(0)); // alternate group
      b.add(_u16(0)); // volume (video)
      b.add(_u16(0)); // reserved
      b.add(_identityMatrix());
      b.add(_u32(width << 16));
      b.add(_u32(height << 16));
      return b.takeBytes();
    });

    final mdhd = _mediaHeader(
      timescale: _videoTimescale,
      duration: totalTicks,
    );

    final hdlr = _box('hdlr', [
      _u32(0),
      _u32(0),
      _ascii('vide'),
      Uint8List(12),
      _ascii('VideoHandler'),
      Uint8List(1),
    ]);

    final stsd = _videoSampleDescription(avcC: avcC);

    // stts deltas are expressed in the track's media timescale, so the
    // microsecond sample gaps have to be converted before they are written.
    final sampleTable = _sampleTable(
      durations: [for (final us in durations) _usToVideoTicks(us)],
      offsets: offsets,
      sizes: [for (final sample in _video) sample.bytes.length],
      syncSamples: [
        for (var index = 0; index < _video.length; index += 1)
          if (_video[index].isKeyFrame) index + 1,
      ],
      stsd: stsd,
    );

    final minf = _box('minf', [
      _fullBox(
        'vmhd',
        0,
        1,
        () => Uint8List.fromList([0, 0, 0, 0, 0, 0, 0, 0]),
      ),
      _dinf(),
      sampleTable,
    ]);

    final mdia = _box('mdia', [mdhd, hdlr, minf]);

    return _box('trak', [tkhd, mdia]);
  }

  Uint8List _audioTrack({
    required Uint8List config,
    required List<int> durations,
    required int totalTicks,
    required List<int> offsets,
    required int movieTimescale,
    required int movieDurationMs,
  }) {
    const trackId = 2;
    final sampleRate = _audioSampleRate <= 0 ? 44100 : _audioSampleRate;

    final tkhd = _fullBox('tkhd', 0, 0x000007, () {
      final b = BytesBuilder(copy: false);
      b.add(_u32(0));
      b.add(_u32(0));
      b.add(_u32(trackId));
      b.add(_u32(0));
      b.add(_u32(movieDurationMs));
      b.add(Uint8List(8));
      b.add(_u16(0));
      b.add(_u16(1)); // alternate group: sound
      b.add(_u16(0x0100)); // volume 1.0
      b.add(_u16(0));
      b.add(_identityMatrix());
      b.add(_u32(0));
      b.add(_u32(0));
      return b.takeBytes();
    });

    final mdhd = _mediaHeader(timescale: sampleRate, duration: totalTicks);

    final hdlr = _box('hdlr', [
      _u32(0),
      _u32(0),
      _ascii('soun'),
      Uint8List(12),
      _ascii('SoundHandler'),
      Uint8List(1),
    ]);

    final smhd = _fullBox('smhd', 0, 0, () {
      final b = BytesBuilder(copy: false);
      b.add(_u16(0)); // balance
      b.add(_u16(0)); // reserved
      return b.takeBytes();
    });

    // The audio media timescale is the sample rate, so one tick is one PCM
    // sample and the microsecond gaps must be scaled by `sampleRate`.
    final sampleTable = _sampleTable(
      durations: [for (final us in durations) _usToAudioTicks(us, sampleRate)],
      offsets: offsets,
      sizes: [for (final sample in _audio) sample.bytes.length],
      syncSamples: const [],
      stsd: _audioSampleDescription(config: config, sampleRate: sampleRate),
    );

    final minf = _box('minf', [smhd, _dinf(), sampleTable]);
    final mdia = _box('mdia', [mdhd, hdlr, minf]);

    return _box('trak', [tkhd, mdia]);
  }

  Uint8List _mediaHeader({required int timescale, required int duration}) {
    return _fullBox('mdhd', 0, 0, () {
      final b = BytesBuilder(copy: false);
      b.add(_u32(0));
      b.add(_u32(0));
      b.add(_u32(timescale));
      b.add(_u32(duration));
      b.add(_u16(0x55C4)); // language: und
      b.add(_u16(0));
      return b.takeBytes();
    });
  }

  Uint8List _videoSampleDescription({required Uint8List avcC}) {
    final entry = _box('avc1', [
      Uint8List(6), // reserved
      _u16(1), // data reference index
      _u16(0),
      _u16(0),
      Uint8List(12),
      _u16(width),
      _u16(height),
      _u32(0x00480000), // 72 dpi
      _u32(0x00480000),
      _u32(0),
      _u16(1), // frame count
      Uint8List(32), // compressorname
      _u16(0x0018), // depth
      _u16(0xFFFF), // pre-defined
      _box('avcC', [avcC]),
    ]);

    return _fullBox('stsd', 0, 0, () {
      final b = BytesBuilder(copy: false);
      b.add(_u32(1));
      b.add(entry);
      return b.takeBytes();
    });
  }

  Uint8List _audioSampleDescription({
    required Uint8List config,
    required int sampleRate,
  }) {
    final channels = _audioChannels <= 0 ? 2 : _audioChannels;

    // esds: ES_Descriptor > DecoderConfigDescriptor > DecoderSpecificInfo.
    // Written by hand because it is four descriptors and no library here can
    // produce it.
    final decoderSpecific = _descriptor(0x05, config);
    final decoderConfig = _descriptor(
      0x04,
      _concat([
        Uint8List.fromList([0x40]), // AAC
        Uint8List.fromList([0x15]), // audio stream
        Uint8List.fromList([0, 0, 0]), // buffer size
        _u32(128000), // max bitrate
        _u32(128000), // avg bitrate
        decoderSpecific,
      ]),
    );
    final esDescriptor = _descriptor(
      0x03,
      _concat([
        _u16(1), // ES id
        Uint8List.fromList([0x00]), // flags
        decoderConfig,
        _descriptor(0x06, Uint8List.fromList([0x02])), // SL config
      ]),
    );

    final entry = _box('mp4a', [
      Uint8List(6),
      _u16(1),
      _u16(0),
      _u16(0),
      _u32(0),
      _u16(channels),
      _u16(16), // sample size
      _u16(0),
      _u16(0),
      _u32(sampleRate << 16),
      _fullBox('esds', 0, 0, () => esDescriptor),
    ]);

    return _fullBox('stsd', 0, 0, () {
      final b = BytesBuilder(copy: false);
      b.add(_u32(1));
      b.add(entry);
      return b.takeBytes();
    });
  }

  Uint8List _sampleTable({
    required List<int> durations,
    required List<int> offsets,
    required List<int> sizes,
    required List<int> syncSamples,
    required Uint8List stsd,
  }) {
    // stts: run-length encoded sample deltas.
    final sttsEntries = <List<int>>[];
    for (var index = 0; index < durations.length; index += 1) {
      final delta = durations[index] <= 0 ? 1 : durations[index];
      if (sttsEntries.isNotEmpty && sttsEntries.last[1] == delta) {
        sttsEntries.last[0] += 1;
      } else {
        sttsEntries.add([1, delta]);
      }
    }

    final stts = _fullBox('stts', 0, 0, () {
      final b = BytesBuilder(copy: false);
      b.add(_u32(sttsEntries.length));
      for (final entry in sttsEntries) {
        b.add(_u32(entry[0]));
        b.add(_u32(entry[1]));
      }
      return b.takeBytes();
    });

    // One sample per chunk: stsc is a single entry, and stco has one offset
    // per sample. Simple to verify, and fine at these lengths.
    final stsc = _fullBox('stsc', 0, 0, () {
      final b = BytesBuilder(copy: false);
      b.add(_u32(1));
      b.add(_u32(1)); // first chunk
      b.add(_u32(1)); // samples per chunk
      b.add(_u32(1)); // sample description index
      return b.takeBytes();
    });

    final stsz = _fullBox('stsz', 0, 0, () {
      final b = BytesBuilder(copy: false);
      b.add(_u32(0)); // sample size: per-sample
      b.add(_u32(sizes.length));
      for (final size in sizes) {
        b.add(_u32(size));
      }
      return b.takeBytes();
    });

    final stco = _fullBox('stco', 0, 0, () {
      final b = BytesBuilder(copy: false);
      b.add(_u32(offsets.length));
      for (final offset in offsets) {
        b.add(_u32(offset));
      }
      return b.takeBytes();
    });

    final boxes = <Uint8List>[stsd, stts, stsc, stsz, stco];

    if (syncSamples.isNotEmpty && syncSamples.length != sizes.length) {
      boxes.add(
        _fullBox('stss', 0, 0, () {
          final b = BytesBuilder(copy: false);
          b.add(_u32(syncSamples.length));
          for (final sample in syncSamples) {
            b.add(_u32(sample));
          }
          return b.takeBytes();
        }),
      );
    }

    return _box('stbl', boxes);
  }

  Uint8List _dinf() {
    final url = _fullBox('url ', 0, 1, () => Uint8List(0));
    final dref = _fullBox('dref', 0, 0, () {
      final b = BytesBuilder(copy: false);
      b.add(_u32(1));
      b.add(url);
      return b.takeBytes();
    });
    return _box('dinf', [dref]);
  }

  Uint8List _identityMatrix() {
    final b = BytesBuilder(copy: false);
    for (final value in const [0x00010000, 0, 0, 0, 0x00010000, 0, 0, 0, 0x40000000]) {
      b.add(_u32(value));
    }
    return b.takeBytes();
  }

  // -------------------------------------------------------------------
  // Primitives
  // -------------------------------------------------------------------

  static Uint8List _box(String type, List<Uint8List> children) {
    final payload = _concat(children);
    final out = Uint8List(8 + payload.length);
    final view = ByteData.view(out.buffer);
    view.setUint32(0, out.length);
    out.setAll(4, type.codeUnits);
    out.setAll(8, payload);
    return out;
  }

  static Uint8List _fullBox(
    String type,
    int version,
    int flags,
    Uint8List Function() payload,
  ) {
    final body = payload();
    final out = Uint8List(4 + body.length);
    out[0] = version;
    out[1] = (flags >> 16) & 0xFF;
    out[2] = (flags >> 8) & 0xFF;
    out[3] = flags & 0xFF;
    out.setAll(4, body);

    return _box(type, [out]);
  }

  static Uint8List _descriptor(int tag, Uint8List payload) {
    final header = <int>[tag];

    // MPEG-4 descriptor length: 7 bits per byte, most significant bit is a
    // continuation flag.
    var length = payload.length;
    final lengthBytes = <int>[];
    do {
      var byte = length & 0x7F;
      length >>= 7;
      if (length > 0) byte |= 0x80;
      lengthBytes.insert(0, byte);
    } while (length > 0);

    header.addAll(lengthBytes);

    final out = Uint8List(header.length + payload.length);
    out.setAll(0, header);
    out.setAll(header.length, payload);
    return out;
  }

  static Uint8List _concat(List<Uint8List> parts) {
    var total = 0;
    for (final part in parts) {
      total += part.length;
    }
    final out = Uint8List(total);
    var cursor = 0;
    for (final part in parts) {
      out.setAll(cursor, part);
      cursor += part.length;
    }
    return out;
  }

  static Uint8List _u16(int value) {
    final out = Uint8List(2);
    ByteData.view(out.buffer).setUint16(0, value & 0xFFFF);
    return out;
  }

  static Uint8List _u32(int value) {
    final out = Uint8List(4);
    ByteData.view(out.buffer).setUint32(0, value & 0xFFFFFFFF);
    return out;
  }

  static Uint8List _ascii(String value) {
    final out = Uint8List(value.length);
    for (var index = 0; index < value.length; index += 1) {
      out[index] = value.codeUnitAt(index) & 0xFF;
    }
    return out;
  }
}
