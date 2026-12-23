import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yoked_in/ai/characters/character_model.dart';

final charactersServiceProvider = Provider<CharactersService>((ref) {
  return CharactersService();
});

/// The signed-in user's characters, newest first.
final charactersStreamProvider = StreamProvider<List<AiCharacter>>((ref) {
  return ref.watch(charactersServiceProvider).watchCharacters();
});

/// Characters other creators have chosen to share, for the Discover feed.
final discoverCharactersProvider = StreamProvider<List<AiCharacter>>((ref) {
  return ref.watch(charactersServiceProvider).watchDiscover();
});

/// One character, kept live so an edit or a new portrait appears immediately.
final characterStreamProvider =
    StreamProvider.family<AiCharacter?, String>((ref, characterId) {
  return ref.watch(charactersServiceProvider).watchCharacter(characterId);
});

/// Firestore persistence for AI characters.
///
/// Mirrors the meeting-minutes service: owner-scoped collection, streaming
/// provider, and client-side sorting so no composite index is required.
class CharactersService {
  CharactersService({FirebaseFirestore? firestore})
      : _firestore = firestore ?? FirebaseFirestore.instance;

  static const String collectionName = 'ai_characters';

  final FirebaseFirestore _firestore;

  CollectionReference<Map<String, dynamic>> get _characters =>
      _firestore.collection(collectionName);

  Stream<List<AiCharacter>> watchCharacters() {
    final uid = FirebaseAuth.instance.currentUser?.uid ?? '';
    if (uid.isEmpty) return Stream.value(const <AiCharacter>[]);

    return _characters.where('ownerUid', isEqualTo: uid).snapshots().map(
      (snapshot) {
        final characters = snapshot.docs.map(AiCharacter.fromDoc).toList()
          ..sort((a, b) {
            final aTime = a.updatedAt ??
                a.createdAt ??
                DateTime.fromMillisecondsSinceEpoch(0);
            final bTime = b.updatedAt ??
                b.createdAt ??
                DateTime.fromMillisecondsSinceEpoch(0);
            return bTime.compareTo(aTime);
          });
        return characters;
      },
    );
  }

  /// Every character any creator has marked public.
  ///
  /// The query filters on one field and sorting happens here, so no composite
  /// index is needed. A document without a `visibility` field is private and
  /// never appears here, which is why old characters stay hidden until their
  /// owner shares them.
  Stream<List<AiCharacter>> watchDiscover() {
    final uid = FirebaseAuth.instance.currentUser?.uid ?? '';
    if (uid.isEmpty) return Stream.value(const <AiCharacter>[]);

    return _characters.where('visibility', isEqualTo: 'public').snapshots().map(
      (snapshot) {
        final characters = snapshot.docs
            .map(AiCharacter.fromDoc)
            // A shared character is only useful if it still has an identity to
            // show; skip half-written documents instead of blank cards.
            .where((character) => character.name.trim().isNotEmpty)
            .toList()
          ..sort((a, b) {
            final aTime = a.updatedAt ??
                a.createdAt ??
                DateTime.fromMillisecondsSinceEpoch(0);
            final bTime = b.updatedAt ??
                b.createdAt ??
                DateTime.fromMillisecondsSinceEpoch(0);
            return bTime.compareTo(aTime);
          });
        return characters;
      },
    );
  }

  /// Shares a character to Discover, or takes it back.
  ///
  /// Only the owner can do this: Firestore rules keep other creators out of
  /// the document, and the UI only offers it on the owner's own screen.
  Future<void> setVisibility(String characterId, bool shared) {
    return updateCharacter(characterId, {
      'visibility': shared ? 'public' : 'private',
      'sharedAt': shared ? FieldValue.serverTimestamp() : FieldValue.delete(),
    });
  }

  /// Copies a shared character into the signed-in creator's own collection.
  ///
  /// The copy is private, owned by the current user, and starts without the
  /// original owner's reference photos: the portrait is reused through its
  /// existing URL, but the private source pictures are not copied.
  Future<String> addFromDiscover(AiCharacter source) async {
    final uid = FirebaseAuth.instance.currentUser?.uid ?? '';
    if (uid.isEmpty) {
      throw StateError('Sign in to add a character to your collection.');
    }

    final doc = _characters.doc();
    final data = Map<String, dynamic>.from(source.toMap())
      ..['ownerUid'] = uid
      ..['visibility'] = 'private'
      ..['referenceKeys'] = const <String>[]
      ..['portraitReferenceKeys'] = const <String>[]
      ..['sharedFromCharacterId'] = source.id
      ..['sharedFromUid'] = source.ownerUid
      ..['createdAt'] = FieldValue.serverTimestamp()
      ..['updatedAt'] = FieldValue.serverTimestamp();

    await doc.set(data);
    return doc.id;
  }

  Stream<AiCharacter?> watchCharacter(String characterId) {
    if (characterId.trim().isEmpty) return Stream.value(null);

    return _characters
        .doc(characterId.trim())
        .snapshots()
        .map((doc) => doc.exists ? AiCharacter.fromDoc(doc) : null);
  }

  /// An id for a character that has not been written yet.
  ///
  /// Reference photos upload to a path that contains the character id, so the
  /// id has to exist before the document does.
  String newCharacterId() => _characters.doc().id;

  Future<String> addCharacter(AiCharacter character, {String? id}) async {
    final doc = id == null ? _characters.doc() : _characters.doc(id);
    await doc.set(character.toMap());
    return doc.id;
  }

  Future<void> updateCharacter(
    String characterId,
    Map<String, dynamic> fields,
  ) async {
    await _characters.doc(characterId).set(
      {
        ...fields,
        'updatedAt': FieldValue.serverTimestamp(),
      },
      SetOptions(merge: true),
    );
  }

  Future<void> deleteCharacter(String characterId) async {
    await _characters.doc(characterId).delete();
  }
}
