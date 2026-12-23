import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:yoked_in/ai/movies/models/movie_scene.dart';

/// How long the user asked the movie to be.
enum MovieLength {
  short('short', 'Short', 'About 15 seconds', 15, 3),
  standard('standard', 'Standard', 'About 30 seconds', 30, 6),
  extended('extended', 'Extended', 'About 60 seconds', 60, 10);

  const MovieLength(this.id, this.label, this.description, this.seconds,
      this.maxScenes);

  final String id;
  final String label;
  final String description;
  final int seconds;

  /// Hard ceiling on scenes for this length. The Worker enforces the same
  /// number, so a crafted request cannot ask for unlimited scenes.
  final int maxScenes;

  int get targetMs => seconds * 1000;

  static MovieLength fromId(Object? value) {
    final raw = value?.toString().trim().toLowerCase() ?? '';
    for (final length in values) {
      if (length.id == raw) return length;
    }
    return MovieLength.standard;
  }
}

/// Where a movie is in its life cycle.
///
/// The order matches the user's journey, so the UI can show it as a stepper and
/// a resumed movie can be opened at the right screen.
enum MovieStatus {
  draft('draft', 'Draft'),
  script('script', 'Screenplay ready'),
  scenes('scenes', 'Scenes'),
  voices('voices', 'Voices'),
  ready('ready', 'Ready to export'),
  rendering('rendering', 'Rendering'),
  done('done', 'Finished'),
  failed('failed', 'Failed');

  const MovieStatus(this.id, this.label);

  final String id;
  final String label;

  /// The screen a resumed movie should open at.
  int get step {
    switch (this) {
      case MovieStatus.draft:
        return 1;
      case MovieStatus.script:
        return 2;
      case MovieStatus.scenes:
      case MovieStatus.voices:
        return 3;
      case MovieStatus.ready:
      case MovieStatus.rendering:
      case MovieStatus.failed:
        return 4;
      case MovieStatus.done:
        return 5;
    }
  }

  static MovieStatus fromId(Object? value) {
    final raw = value?.toString().trim().toLowerCase() ?? '';
    for (final status in values) {
      if (status.id == raw) return status;
    }
    return MovieStatus.draft;
  }
}

/// The three export profiles.
///
/// The numbers are deliberately conservative and are read from [width] and
/// [height] everywhere, so they can be tuned after real-device testing without
/// touching the renderer or encoder.
enum MovieRenderProfile {
  high('high', 'High', 1280, 720, 4200, 12, 18, 1024),
  balanced('balanced', 'Balanced', 960, 540, 2600, 12, 14, 900),
  batterySaver('battery', 'Battery Saver', 640, 360, 1300, 12, 12, 700);

  const MovieRenderProfile(
    this.id,
    this.label,
    this.width,
    this.height,
    this.videoKbps,
    this.poseSamplesPerSecond,
    this.framesPerBatch,
    this.characterTextureWidth,
  );

  final String id;
  final String label;
  final int width;
  final int height;

  /// Target H.264 bitrate.
  final int videoKbps;

  /// How often character pose maths is evaluated. Output frames between samples
  /// interpolate, so the picture stays at 24 fps while expensive work happens
  /// less often.
  final int poseSamplesPerSecond;

  /// Frames rendered before handing a batch to the encoder, which is what keeps
  /// memory flat.
  final int framesPerBatch;

  /// Characters are decoded at this width instead of full portrait size. A
  /// portrait is 1080 px tall, so this alone removes most of the per-frame cost.
  final int characterTextureWidth;

  /// Output frame rate. Fixed at 24: the profiles change resolution rather than
  /// smoothness, because 12 fps motion reads as broken rather than cheaper.
  static const int fps = 24;

  String get resolutionLabel => '$width × $height';

  /// Rough output size, used for the storage estimate before rendering.
  ///
  /// Audio is negligible next to video at these lengths, so it is folded into
  /// the bitrate instead of modelled separately.
  int estimatedBytes(int durationMs) {
    final seconds = (durationMs / 1000).clamp(1, 600);
    return (seconds * videoKbps * 1000 / 8).round() + 64 * 1024;
  }

  static MovieRenderProfile fromId(Object? value) {
    final raw = value?.toString().trim().toLowerCase() ?? '';
    for (final profile in values) {
      if (profile.id == raw) return profile;
    }
    return MovieRenderProfile.balanced;
  }
}

/// What an export produced, kept so the library can replay and re-save it
/// without re-rendering.
class MovieExport {
  const MovieExport({
    this.path = '',
    this.hasAudio = false,
    this.width = 0,
    this.height = 0,
    this.durationMs = 0,
    this.sizeBytes = 0,
    this.savedTo = '',
    this.finishedAt,
  });

  /// Local file path. Never uploaded to R2.
  final String path;

  /// Whether the file actually contains a speech track. False means the user is
  /// told the export is silent.
  final bool hasAudio;

  final int width;
  final int height;
  final int durationMs;
  final int sizeBytes;

  /// Gallery album, Photos, or "Downloads" once delivery succeeded.
  final String savedTo;

  final DateTime? finishedAt;

  bool get exists => path.trim().isNotEmpty;

  Map<String, dynamic> toMap() => {
        'path': path,
        'hasAudio': hasAudio,
        'width': width,
        'height': height,
        'durationMs': durationMs,
        'sizeBytes': sizeBytes,
        'savedTo': savedTo,
        if (finishedAt != null) 'finishedAt': Timestamp.fromDate(finishedAt!),
      };

  factory MovieExport.fromMap(Object? raw) {
    if (raw is! Map) return const MovieExport();
    final map = Map<String, dynamic>.from(raw);
    final finished = map['finishedAt'];

    return MovieExport(
      path: (map['path'] ?? '').toString(),
      hasAudio: map['hasAudio'] == true,
      width: _int(map['width']),
      height: _int(map['height']),
      durationMs: _int(map['durationMs']),
      sizeBytes: _int(map['sizeBytes']),
      savedTo: (map['savedTo'] ?? '').toString(),
      finishedAt: finished is Timestamp
          ? finished.toDate()
          : finished is DateTime
              ? finished
              : null,
    );
  }

  static int _int(Object? value) {
    if (value is int) return value;
    if (value is num) return value.round();
    return int.tryParse(value?.toString() ?? '') ?? 0;
  }
}

/// A saved movie.
///
/// One document per movie under `users/{uid}/ai_movies/{id}`. Frame sequences
/// and the finished MP4 are never stored here: only the screenplay, scene
/// references to R2 and the local export path.
class MovieModel {
  const MovieModel({
    required this.id,
    required this.ownerUid,
    required this.title,
    required this.description,
    required this.idea,
    required this.characterIds,
    required this.length,
    required this.status,
    this.scenes = const [],
    this.posterKey = '',
    this.posterUrl = '',
    this.profile = MovieRenderProfile.balanced,
    this.createdAt,
    this.updatedAt,
    this.export = const MovieExport(),
    this.error = '',
    this.retryCount = 0,
  });

  final String id;
  final String ownerUid;
  final String title;
  final String description;

  /// What the user typed, kept so the screenplay can be regenerated without
  /// retyping it.
  final String idea;

  final List<String> characterIds;
  final MovieLength length;
  final MovieStatus status;
  final List<MovieScene> scenes;

  /// R2 key for the movie's poster, when one has been generated.
  final String posterKey;
  final String posterUrl;

  final MovieRenderProfile profile;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final MovieExport export;

  /// Last failure, shown on the movie card and on the export screen.
  final String error;
  final int retryCount;

  bool get hasScreenplay => scenes.isNotEmpty;

  bool get allScenesReady =>
      scenes.isNotEmpty &&
      scenes.every((scene) => scene.imageStatus == SceneImageStatus.ready);

  int get readySceneCount =>
      scenes.where((scene) => scene.imageStatus == SceneImageStatus.ready).length;

  int get failedSceneCount =>
      scenes.where((scene) => scene.imageStatus == SceneImageStatus.failed).length;

  /// Scenes that still need a picture, in movie order.
  List<int> get pendingSceneIndexes {
    final pending = <int>[];
    for (final scene in scenes) {
      if (scene.imageStatus != SceneImageStatus.ready) pending.add(scene.index);
    }
    return pending;
  }

  bool get hasSpeech => scenes.any((scene) => scene.hasSpeech);

  /// Total length once dialogue timing is applied.
  int get durationMs {
    if (scenes.isEmpty) return 0;
    return scenes.fold<int>(
      0,
      (total, scene) => total + scene.resolvedDurationMs,
    );
  }

  /// The movie's thumbnail: the poster, or the first scene with a picture.
  String get thumbnailUrl {
    if (posterUrl.trim().isNotEmpty) return posterUrl;
    for (final scene in scenes) {
      if (scene.imageUrl.trim().isNotEmpty) return scene.imageUrl;
    }
    return '';
  }

  MovieScene? sceneByIndex(int index) {
    for (final scene in scenes) {
      if (scene.index == index) return scene;
    }
    return null;
  }

  MovieModel copyWith({
    String? title,
    String? description,
    List<String>? characterIds,
    MovieLength? length,
    MovieStatus? status,
    List<MovieScene>? scenes,
    String? posterKey,
    String? posterUrl,
    MovieRenderProfile? profile,
    MovieExport? export,
    String? error,
    int? retryCount,
  }) {
    return MovieModel(
      id: id,
      ownerUid: ownerUid,
      title: title ?? this.title,
      description: description ?? this.description,
      idea: idea,
      characterIds: characterIds ?? this.characterIds,
      length: length ?? this.length,
      status: status ?? this.status,
      scenes: scenes ?? this.scenes,
      posterKey: posterKey ?? this.posterKey,
      posterUrl: posterUrl ?? this.posterUrl,
      profile: profile ?? this.profile,
      createdAt: createdAt,
      updatedAt: updatedAt,
      export: export ?? this.export,
      error: error ?? this.error,
      retryCount: retryCount ?? this.retryCount,
    );
  }

  /// Replaces one scene, keeping the list ordered.
  MovieModel withScene(MovieScene scene) {
    final next = <MovieScene>[];
    var replaced = false;
    for (final existing in scenes) {
      if (existing.index == scene.index) {
        next.add(scene);
        replaced = true;
      } else {
        next.add(existing);
      }
    }
    if (!replaced) next.add(scene);
    next.sort((a, b) => a.index.compareTo(b.index));
    return copyWith(scenes: next);
  }

  /// Derives the status that matches the current scene state, so a resumed movie
  /// lands on the right screen without the caller guessing.
  MovieModel withDerivedStatus() {
    if (status == MovieStatus.rendering || status == MovieStatus.done) {
      return this;
    }
    if (scenes.isEmpty) return copyWith(status: MovieStatus.draft);

    if (allScenesReady) {
      return copyWith(
        status: hasSpeech ? MovieStatus.voices : MovieStatus.ready,
      );
    }

    final anyPicture =
        scenes.any((scene) => scene.imageStatus == SceneImageStatus.ready);
    return copyWith(status: anyPicture ? MovieStatus.scenes : MovieStatus.script);
  }

  factory MovieModel.fromDoc(
    DocumentSnapshot<Map<String, dynamic>> doc, {
    required String ownerUid,
  }) {
    final data = doc.data() ?? const <String, dynamic>{};
    final rawScenes = data['scenes'];
    final rawCharacters = data['characterIds'];

    final scenes = rawScenes is List
        ? rawScenes
            .asMap()
            .entries
            .map((entry) => MovieScene.fromMap(entry.value, entry.key))
            .toList()
        : <MovieScene>[];
    scenes.sort((a, b) => a.index.compareTo(b.index));

    return MovieModel(
      id: doc.id,
      ownerUid: (data['ownerUid'] ?? ownerUid).toString(),
      title: (data['title'] ?? 'Untitled movie').toString(),
      description: (data['description'] ?? '').toString(),
      idea: (data['idea'] ?? '').toString(),
      characterIds: rawCharacters is List
          ? rawCharacters
              .map((item) => item.toString().trim())
              .where((item) => item.isNotEmpty)
              .toList()
          : const [],
      length: MovieLength.fromId(data['length']),
      status: MovieStatus.fromId(data['status']),
      scenes: scenes,
      posterKey: (data['posterKey'] ?? '').toString(),
      posterUrl: (data['posterUrl'] ?? '').toString(),
      profile: MovieRenderProfile.fromId(data['profile']),
      createdAt: _date(data['createdAt']),
      updatedAt: _date(data['updatedAt']),
      export: MovieExport.fromMap(data['export']),
      error: (data['error'] ?? '').toString(),
      retryCount: data['retryCount'] is num
          ? (data['retryCount'] as num).toInt()
          : 0,
    );
  }

  /// Only the persisted fields: `updatedAt` is always a server timestamp.
  Map<String, dynamic> toMap() {
    return {
      'ownerUid': ownerUid,
      'title': title,
      'description': description,
      'idea': idea,
      'characterIds': characterIds,
      'length': length.id,
      'status': status.id,
      'scenes': scenes.map((scene) => scene.toMap()).toList(),
      'posterKey': posterKey,
      'posterUrl': posterUrl,
      'profile': profile.id,
      'export': export.toMap(),
      'error': error,
      'retryCount': retryCount,
      'createdAt': createdAt == null
          ? FieldValue.serverTimestamp()
          : Timestamp.fromDate(createdAt!),
      'updatedAt': FieldValue.serverTimestamp(),
    };
  }

  static DateTime? _date(Object? value) {
    if (value is Timestamp) return value.toDate();
    if (value is DateTime) return value;
    if (value is int) return DateTime.fromMillisecondsSinceEpoch(value);
    return null;
  }
}
