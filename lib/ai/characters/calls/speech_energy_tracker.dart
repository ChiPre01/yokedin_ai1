import 'dart:math' as math;

import 'package:flutter/foundation.dart';

/// Estimated speech energy for the portrait's mouth shading.
///
/// Tier A: this is not lip-sync. On platforms that report TTS word progress the
/// tracker follows the spoken offsets; everywhere else (notably web) it falls
/// back to a time-estimated envelope derived from the text's length and
/// syllable count. Both paths produce a 0..1 value the animator samples per
/// frame, so a missing progress callback never freezes the mouth.
///
/// The tracker owns no timers or tickers: [value] is computed from an injected
/// clock, which makes completion, interruption and error reset behaviour
/// testable without pumping frames.
class SpeechEnergyTracker extends ChangeNotifier {
  SpeechEnergyTracker({DateTime Function()? clock})
      : _clock = clock ?? DateTime.now;

  /// A mouth that has finished speaking must settle to exactly zero.
  static const double silence = 0;

  static const Duration minDuration = Duration(milliseconds: 700);
  static const Duration maxDuration = Duration(seconds: 40);

  /// Roughly the pace of a calm TTS voice at the default rate.
  static const Duration perWord = Duration(milliseconds: 330);

  final DateTime Function() _clock;

  DateTime? _startedAt;
  Duration? _expected;
  String _text = '';
  int _textLength = 0;
  int? _endOffset;
  bool _complete = true;

  /// True between [begin] and [finish].
  bool get isActive => _startedAt != null;

  /// The utterance currently being spoken, empty when idle.
  String get text => _text;

  /// Whether a real progress callback has been seen for this utterance.
  bool get hasProgress => _endOffset != null;

  /// Current energy, 0..1, evaluated against the clock.
  double get value => valueAt(_clock());

  /// Starts tracking [text]. Any previous utterance is discarded, so a new
  /// reply can never inherit the last one's progress.
  void begin(String text, {Duration? expectedDuration}) {
    final trimmed = text.trim();
    _text = trimmed;
    _textLength = trimmed.length;
    _endOffset = null;
    _complete = trimmed.isEmpty;
    _startedAt = _complete ? null : _clock();
    _expected = expectedDuration ?? estimateDuration(trimmed);
    notifyListeners();
  }

  /// Feeds a platform progress callback. Offsets are character indexes into the
  /// utterance; anything inconsistent with [begin]'s text is ignored rather
  /// than trusted, since a stale callback from a cancelled utterance can
  /// arrive late.
  void onProgress({
    required int startOffset,
    required int endOffset,
  }) {
    if (_startedAt == null || _textLength <= 0) return;
    if (startOffset < 0 || endOffset <= startOffset) return;
    if (endOffset > _textLength) return;

    _endOffset = endOffset;
    notifyListeners();
  }

  /// Completion, error, interruption, cancellation or call teardown all land
  /// here: the mouth closes immediately and the next reply starts clean.
  void finish() {
    if (_startedAt == null && _text.isEmpty && _endOffset == null) return;

    _startedAt = null;
    _expected = null;
    _endOffset = null;
    _text = '';
    _textLength = 0;
    _complete = true;
    notifyListeners();
  }

  /// Energy at a given instant. Exposed so tests (and the animator) can sample
  /// without advancing any animation.
  double valueAt(DateTime now) {
    final startedAt = _startedAt;
    final expected = _expected;
    if (startedAt == null || expected == null || _complete) return silence;

    final expectedMs = expected.inMilliseconds;
    if (expectedMs <= 0) return silence;

    final elapsedMs = now.difference(startedAt).inMilliseconds;
    if (elapsedMs < 0 || elapsedMs >= expectedMs) return silence;

    final estimatedProgress = elapsedMs / expectedMs;
    final progress = _endOffset != null && _textLength > 0
        ? (_endOffset! / _textLength).clamp(0.0, 1.0)
        : estimatedProgress;

    return envelope(progress: progress, syllables: syllableCount(_text));
  }

  /// A spoken duration estimate for [text].
  static Duration estimateDuration(String text) {
    final words = text
        .trim()
        .split(RegExp(r'\s+'))
        .where((word) => word.isNotEmpty)
        .length;

    final ms = words * perWord.inMilliseconds;
    final bounded =
        ms.clamp(minDuration.inMilliseconds, maxDuration.inMilliseconds);
    return Duration(milliseconds: bounded);
  }

  /// Approximate syllable groups, used only to give the envelope a rhythm.
  static int syllableCount(String text) {
    final matches =
        RegExp(r'[aeiouyAEIOUY]+').allMatches(text.toLowerCase()).length;
    // A very short word can produce one group; punctuation-only text none.
    return matches.clamp(1, 90);
  }

  /// The fallback envelope: a fade in, a syllable-paced pulse, a fade out.
  ///
  /// Values stay within 0..1 and reach exactly 0 at both ends, so starting and
  /// finishing never pops.
  static double envelope({required double progress, required int syllables}) {
    final p = progress.clamp(0.0, 1.0);
    if (p <= 0 || p >= 1) return silence;

    final fadeIn = (p / 0.06).clamp(0.0, 1.0);
    final fadeOut = ((1 - p) / 0.08).clamp(0.0, 1.0);
    final fade = math.min(fadeIn, fadeOut);

    final groups = syllables.clamp(1, 90);
    final pulse = math.pow(math.sin(math.pi * p * groups), 2).toDouble();

    return (fade * (0.28 + 0.72 * pulse)).clamp(0.0, 1.0);
  }
}
