import 'package:flutter_test/flutter_test.dart';
import 'package:yoked_in/ai/characters/calls/speech_energy_tracker.dart';

/// A clock the test owns, so speech timing never depends on wall time.
class FakeClock {
  DateTime now = DateTime(2026, 11, 19, 12);

  DateTime call() => now;

  void advance(Duration duration) {
    now = now.add(duration);
  }
}

void main() {
  group('duration estimate', () {
    test('scales with word count', () {
      expect(
        SpeechEnergyTracker.estimateDuration('one two three four'),
        const Duration(milliseconds: 4 * 330),
      );
      expect(
        SpeechEnergyTracker.estimateDuration('one two three four five six'),
        const Duration(milliseconds: 6 * 330),
      );
    });

    test('is bounded at both ends', () {
      expect(
        SpeechEnergyTracker.estimateDuration(''),
        SpeechEnergyTracker.minDuration,
      );
      expect(
        SpeechEnergyTracker.estimateDuration('hello'),
        SpeechEnergyTracker.minDuration,
      );

      final veryLong = List.filled(500, 'word').join(' ');
      expect(
        SpeechEnergyTracker.estimateDuration(veryLong),
        SpeechEnergyTracker.maxDuration,
      );
    });
  });

  group('fallback envelope', () {
    test('is silent at both ends and never exceeds 1', () {
      expect(SpeechEnergyTracker.envelope(progress: 0, syllables: 12), 0);
      expect(SpeechEnergyTracker.envelope(progress: 1, syllables: 12), 0);
      expect(
        SpeechEnergyTracker.envelope(progress: -0.5, syllables: 12),
        0,
      );
      expect(SpeechEnergyTracker.envelope(progress: 2, syllables: 12), 0);
    });

    test('is positive mid-utterance and bounded', () {
      for (var step = 1; step < 20; step += 1) {
        final value = SpeechEnergyTracker.envelope(
          progress: step / 20,
          syllables: 9,
        );
        expect(value, greaterThan(0));
        expect(value, lessThanOrEqualTo(1));
      }
    });

    test('syllable count is never zero', () {
      expect(SpeechEnergyTracker.syllableCount(''), greaterThan(0));
      expect(SpeechEnergyTracker.syllableCount('rhythm'), greaterThan(0));
    });
  });

  group('tracking a spoken reply', () {
    test('is silent before begin and after the estimate runs out', () {
      final clock = FakeClock();
      final tracker = SpeechEnergyTracker(clock: clock.call);

      expect(tracker.isActive, isFalse);
      expect(tracker.value, 0);

      tracker.begin('Hello there, it is good to hear from you.');
      expect(tracker.isActive, isTrue);
      expect(tracker.value, 0, reason: 'progress is zero at the first frame');

      clock.advance(const Duration(milliseconds: 400));
      expect(tracker.value, greaterThan(0));

      clock.advance(const Duration(seconds: 30));
      expect(tracker.value, 0, reason: 'past the estimated end');
    });

    test('follows real word offsets when a platform reports them', () {
      final clock = FakeClock();
      final tracker = SpeechEnergyTracker(clock: clock.call);
      const text = 'This is a reasonably long spoken sentence for testing.';

      tracker.begin(text);
      clock.advance(const Duration(milliseconds: 200));

      final beforeProgress = tracker.value;
      tracker.onProgress(startOffset: 0, endOffset: text.length ~/ 2);

      expect(tracker.hasProgress, isTrue);
      expect(
        tracker.value,
        closeTo(
          SpeechEnergyTracker.envelope(
            progress: 0.5,
            syllables: SpeechEnergyTracker.syllableCount(text),
          ),
          1e-9,
        ),
      );
      expect(tracker.value, isNot(closeTo(beforeProgress, 1e-9)));
    });

    test('ignores impossible offsets from a stale callback', () {
      final clock = FakeClock();
      final tracker = SpeechEnergyTracker(clock: clock.call);

      tracker.begin('Short reply.');
      clock.advance(const Duration(milliseconds: 100));

      tracker.onProgress(startOffset: 5, endOffset: 2);
      expect(tracker.hasProgress, isFalse);

      tracker.onProgress(startOffset: 0, endOffset: 9999);
      expect(tracker.hasProgress, isFalse);

      tracker.onProgress(startOffset: -1, endOffset: 4);
      expect(tracker.hasProgress, isFalse);
    });

    test('ignores progress that arrives after the utterance finished', () {
      final clock = FakeClock();
      final tracker = SpeechEnergyTracker(clock: clock.call);

      tracker.begin('Done already.');
      tracker.finish();

      // A late platform callback must not resurrect a closed mouth.
      tracker.onProgress(startOffset: 0, endOffset: 5);
      expect(tracker.hasProgress, isFalse);
      expect(tracker.value, 0);
    });
  });

  group('reset paths', () {
    test('completion closes the mouth immediately', () {
      final clock = FakeClock();
      final tracker = SpeechEnergyTracker(clock: clock.call);

      tracker.begin('A sentence that is being spoken right now.');
      clock.advance(const Duration(milliseconds: 600));
      expect(tracker.value, greaterThan(0));

      tracker.finish();

      expect(tracker.isActive, isFalse);
      expect(tracker.value, 0);
      expect(tracker.text, isEmpty);
    });

    test('an error or interruption after progress still closes the mouth', () {
      final clock = FakeClock();
      final tracker = SpeechEnergyTracker(clock: clock.call);

      tracker.begin('Some words.');
      tracker.onProgress(startOffset: 0, endOffset: 4);
      clock.advance(const Duration(milliseconds: 300));
      expect(tracker.value, greaterThan(0));

      tracker.finish();
      expect(tracker.value, 0);
      expect(tracker.hasProgress, isFalse);
    });

    test('finishing twice is harmless', () {
      final tracker = SpeechEnergyTracker(clock: FakeClock().call);

      tracker.begin('Hello.');
      tracker.finish();
      tracker.finish();

      expect(tracker.isActive, isFalse);
      expect(tracker.value, 0);
    });

    test('a new reply never inherits the previous progress', () {
      final clock = FakeClock();
      final tracker = SpeechEnergyTracker(clock: clock.call);

      tracker.begin('The first, longer utterance that was interrupted.');
      tracker.onProgress(startOffset: 0, endOffset: 40);
      clock.advance(const Duration(milliseconds: 500));

      tracker.begin('Second.');

      expect(tracker.text, 'Second.');
      expect(tracker.hasProgress, isFalse);
      expect(tracker.value, 0);
    });

    test('empty text never starts the mouth', () {
      final clock = FakeClock();
      final tracker = SpeechEnergyTracker(clock: clock.call);

      tracker.begin('   ');
      clock.advance(const Duration(milliseconds: 100));

      expect(tracker.isActive, isFalse);
      expect(tracker.value, 0);
    });
  });
}
