import 'package:yoked_in/ai/characters/expression/character_expression.dart';

/// One answer from a character, as returned by the Worker.
///
/// The written text and the spoken text are separate on purpose: a reply can
/// carry stage business, a parenthetical or a long explanation that reads well
/// but sounds wrong through TTS. [speech] falls back to [reply] whenever the
/// Worker did not supply a usable spoken version, which is also how replies
/// from an older Worker (only `reply`) keep working.
class CharacterReply {
  CharacterReply({
    required String reply,
    String? speech,
    this.expression = CharacterExpression.neutral,
  })  : reply = reply.trim(),
        speech = _resolveSpeech(reply, speech);

  /// What appears on screen / in the transcript.
  final String reply;

  /// What is read aloud. Never empty when [reply] is not.
  final String speech;

  final CharacterExpression expression;

  static String _resolveSpeech(String reply, String? speech) {
    final spoken = speech?.trim() ?? '';
    return spoken.isEmpty ? reply.trim() : spoken;
  }

  bool get hasDistinctSpeech => speech != reply;

  bool get isEmpty => reply.isEmpty;

  /// Parses a Worker chat response.
  ///
  /// Reads `reply` (required), `speech`, `emotion`, `action` and `intensity`.
  /// A response from the pre-expression Worker, which only has `reply`,
  /// becomes a neutral reply whose speech matches its text.
  ///
  /// Returns null when the payload carries no usable text, so callers can keep
  /// their existing "the character did not answer" error.
  static CharacterReply? tryParse(Map<String, dynamic> json) {
    final text = (json['reply'] ?? json['text'] ?? '').toString().trim();
    if (text.isEmpty) return null;

    return CharacterReply(
      reply: text,
      speech: json['speech']?.toString(),
      expression: CharacterExpression.fromJson(json),
    );
  }

  /// A reply for tests and for text-only paths.
  factory CharacterReply.plain(String text) => CharacterReply(reply: text);

  @override
  String toString() => 'CharacterReply(${reply.length} chars, $expression, '
      'distinctSpeech: $hasDistinctSpeech)';
}
