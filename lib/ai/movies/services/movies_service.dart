import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yoked_in/ai/movies/models/movie_model.dart';

final moviesServiceProvider = Provider<MoviesService>((ref) {
  return MoviesService();
});

/// The signed-in user's movies, newest first.
final moviesStreamProvider = StreamProvider<List<MovieModel>>((ref) {
  return ref.watch(moviesServiceProvider).watchMovies();
});

/// One movie, kept live so a render's status changes appear immediately.
final movieStreamProvider =
    StreamProvider.family<MovieModel?, String>((ref, movieId) {
  return ref.watch(moviesServiceProvider).watchMovie(movieId);
});

/// Firestore persistence for movies.
///
/// Movies live in an owner-scoped subcollection:
/// `users/{uid}/ai_movies/{movieId}`. The database rules restrict each user to
/// their own subtree, so the uid in the path is not the security boundary: the
/// rules are.
///
/// Nothing big is stored here: scenes reference R2 keys, and the finished MP4
/// stays on the device. Frame sequences are never written at all.
class MoviesService {
  MoviesService({FirebaseFirestore? firestore})
      : _firestore = firestore ?? FirebaseFirestore.instance;

  static const String collectionName = 'ai_movies';

  final FirebaseFirestore _firestore;

  String get _uid => FirebaseAuth.instance.currentUser?.uid ?? '';

  CollectionReference<Map<String, dynamic>>? get _movies {
    final uid = _uid;
    if (uid.isEmpty) return null;
    return _firestore
        .collection('users')
        .doc(uid)
        .collection(collectionName);
  }

  Stream<List<MovieModel>> watchMovies() {
    final movies = _movies;
    final uid = _uid;
    if (movies == null) return Stream.value(const <MovieModel>[]);

    // Sorted on the client so this needs no composite index.
    return movies.snapshots().map((snapshot) {
      final list = snapshot.docs
          .map((doc) => MovieModel.fromDoc(doc, ownerUid: uid))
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
      return list;
    });
  }

  Stream<MovieModel?> watchMovie(String movieId) {
    final movies = _movies;
    final uid = _uid;
    if (movies == null || movieId.trim().isEmpty) return Stream.value(null);

    return movies.doc(movieId.trim()).snapshots().map((doc) {
      if (!doc.exists) return null;
      return MovieModel.fromDoc(doc, ownerUid: uid);
    });
  }

  /// An id before the document exists, so the movie's R2 prefix can be built
  /// while the screenplay is still being generated.
  String newMovieId() {
    final movies = _movies;
    if (movies == null) {
      throw StateError('Please sign in again to create a movie.');
    }
    return movies.doc().id;
  }

  Future<void> create(MovieModel movie) async {
    final movies = _movies;
    if (movies == null) {
      throw StateError('Please sign in again to create a movie.');
    }
    await movies.doc(movie.id).set(movie.toMap());
  }

  /// Writes only the fields that changed, so two screens working on the same
  /// movie (storyboard and export) do not overwrite each other's scenes.
  Future<void> update(String movieId, Map<String, dynamic> fields) async {
    final movies = _movies;
    if (movies == null) return;

    await movies.doc(movieId).set(
      {
        ...fields,
        'updatedAt': FieldValue.serverTimestamp(),
      },
      SetOptions(merge: true),
    );
  }

  /// Persists a whole movie document (used when a large part changed at once).
  Future<void> save(MovieModel movie) async {
    final movies = _movies;
    if (movies == null) return;

    await movies.doc(movie.id).set(
      movie.toMap(),
      SetOptions(merge: true),
    );
  }

  Future<void> deleteMovie(String movieId) async {
    final movies = _movies;
    if (movies == null) return;
    await movies.doc(movieId).delete();
  }
}
