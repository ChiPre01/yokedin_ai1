import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yoked_in/ai/characters/character_ai_service.dart';
import 'package:yoked_in/ai/characters/chat/character_chat_model.dart';
import 'package:yoked_in/ai/characters/chat/character_chat_service.dart';
import 'package:yoked_in/ai/config/ai_config.dart';

final characterMemoryServiceProvider = Provider<CharacterMemoryService>((ref) {
  return CharacterMemoryService(
    chat: ref.watch(characterChatServiceProvider),
    ai: ref.watch(characterAiServiceProvider),
  );
});

/// Folds older turns into the one stored memory summary.
///
/// Chat and voice calls both go through this service, so a fact learned in one
/// place is available in the other. Updates are compare-and-set inside a
/// Firestore transaction: a summarisation that started before a newer one (or
/// before a history clear) cannot overwrite it.
class CharacterMemoryService {
  CharacterMemoryService({
    CharacterChatService? chat,
    CharacterAiService? ai,
    FirebaseFirestore? firestore,
  })  : _chat = chat ?? CharacterChatService(),
        _ai = ai ?? CharacterAiService(),
        _firestore = firestore ?? FirebaseFirestore.instance;

  final CharacterChatService _chat;
  final CharacterAiService _ai;
  final FirebaseFirestore _firestore;

  /// Conversations with a summarisation already running in this app session.
  final Set<String> _inFlight = <String>{};

  /// Summarises at most a few batches, so a long call cannot spin forever.
  static const int _maxRounds = 3;

  Future<void> maybeSummarize({
    required String characterId,
    required String conversationId,
  }) async {
    final id = conversationId.trim();
    if (id.isEmpty || characterId.trim().isEmpty) return;
    if (!_inFlight.add(id)) return;

    try {
      for (var round = 0; round < _maxRounds; round += 1) {
        final conversation = await _chat.getConversation(id);
        if (conversation == null) return;
        if (conversation.unsummarizedCount <
            AIConfig.characterMemoryBatchSize) {
          return;
        }

        final page = await _page(
          conversationId: id,
          skip: conversation.summarizedCount,
        );
        if (page.rawCount == 0) return;

        final turns = page.messages
            .where((message) => message.text.trim().isNotEmpty)
            .map((message) => message.toPromptTurn())
            .toList();

        var summary = conversation.memorySummary;
        if (turns.isNotEmpty) {
          // Network call happens outside the transaction.
          summary = await _ai.summarizeCharacterMemory(
            characterId: characterId,
            messages: turns,
            memory: conversation.memorySummary,
          );
          if (summary.trim().isEmpty) return;
        }

        final committed = await _commit(
          conversationId: id,
          expectedSummarizedCount: conversation.summarizedCount,
          expectedMessageCount: conversation.messageCount,
          summary: summary,
          summarizedCount: conversation.summarizedCount + page.rawCount,
        );

        // Newer turns arrived or the history was cleared while the summary was
        // being generated: stop rather than overwrite newer memory.
        if (!committed) return;
      }
    } catch (error) {
      // Memory is an optimisation: a failure must never break a chat or call.
      debugPrint('Character memory update failed: $error');
    } finally {
      _inFlight.remove(id);
    }
  }

  /// The stored summary for a conversation, read fresh so a call sees memory
  /// written by chat during the same conversation.
  Future<String> memoryFor(String conversationId) async {
    final conversation = await _chat.getConversation(conversationId);
    return conversation?.memorySummary ?? '';
  }

  Future<_MessagePage> _page({
    required String conversationId,
    required int skip,
  }) async {
    final offset = skip < 0 ? 0 : skip;
    final snapshot = await _messages(conversationId)
        .orderBy('createdAt')
        .limit(offset + AIConfig.characterMemoryBatchSize)
        .get();

    // Messages are counted before filtering, so summarizedCount tracks the
    // real document count and cannot drift when a message has empty text.
    final docs = snapshot.docs.length <= offset
        ? const <QueryDocumentSnapshot<Map<String, dynamic>>>[]
        : snapshot.docs.skip(offset).toList();

    return _MessagePage(
      rawCount: docs.length,
      messages: docs.map(CharacterChatMessage.fromDoc).toList(),
    );
  }

  Future<bool> _commit({
    required String conversationId,
    required int expectedSummarizedCount,
    required int expectedMessageCount,
    required String summary,
    required int summarizedCount,
  }) {
    final reference = _conversations.doc(conversationId);

    return _firestore.runTransaction<bool>((transaction) async {
      final snapshot = await transaction.get(reference);
      if (!snapshot.exists) return false;

      final data = snapshot.data() ?? const <String, dynamic>{};
      final currentSummarized = (data['summarizedCount'] as num?)?.toInt() ?? 0;
      final currentMessages = (data['messageCount'] as num?)?.toInt() ?? 0;

      // Another summary, a new message, or a cleared history moved the
      // conversation on. Leave the newer state alone.
      if (currentSummarized != expectedSummarizedCount ||
          currentMessages != expectedMessageCount) {
        return false;
      }

      transaction.set(
        reference,
        {
          'memorySummary': summary,
          'summarizedCount': summarizedCount,
          'updatedAt': FieldValue.serverTimestamp(),
        },
        SetOptions(merge: true),
      );
      return true;
    });
  }

  CollectionReference<Map<String, dynamic>> get _conversations =>
      _firestore.collection(CharacterChatService.collectionName);

  CollectionReference<Map<String, dynamic>> _messages(String conversationId) =>
      _conversations
          .doc(conversationId)
          .collection(CharacterChatService.messagesCollectionName);
}

class _MessagePage {
  const _MessagePage({required this.rawCount, required this.messages});

  final int rawCount;
  final List<CharacterChatMessage> messages;
}
