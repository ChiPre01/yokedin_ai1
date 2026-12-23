/// A piece of media referenced by a project.
///
/// The bytes stay where the user put them: a local file on Android and iOS, or
/// a browser object URL on the web. Nothing here is ever uploaded. [path] is
/// the only handle, so an asset can go [missing] when the OS or browser drops
/// it and be relinked without touching the edit.
class StudioAsset {
  const StudioAsset({
    required this.id,
    required this.path,
    required this.kind,
    required this.name,
    this.durationMs = 0,
    this.width = 0,
    this.height = 0,
    this.hasAudio = false,
    this.thumbnailPath = '',
    this.missing = false,
  });

  final String id;

  /// Local file path or browser object URL. Never a server URL.
  final String path;
  final StudioAssetKind kind;
  final String name;
  final int durationMs;
  final int width;
  final int height;
  final bool hasAudio;

  /// A local thumbnail file, when one has been generated.
  final String thumbnailPath;

  /// True when the file could not be reached at load time.
  final bool missing;

  bool get isVisual => kind != StudioAssetKind.audio;

  bool get isVideo => kind == StudioAssetKind.video;

  /// Default clip length for a still, in milliseconds.
  static const int stillDurationMs = 4000;

  int get defaultClipDurationMs => kind == StudioAssetKind.image
      ? stillDurationMs
      : durationMs <= 0
          ? stillDurationMs
          : durationMs;

  StudioAsset copyWith({
    String? id,
    String? path,
    StudioAssetKind? kind,
    String? name,
    int? durationMs,
    int? width,
    int? height,
    bool? hasAudio,
    String? thumbnailPath,
    bool? missing,
  }) {
    return StudioAsset(
      id: id ?? this.id,
      path: path ?? this.path,
      kind: kind ?? this.kind,
      name: name ?? this.name,
      durationMs: durationMs ?? this.durationMs,
      width: width ?? this.width,
      height: height ?? this.height,
      hasAudio: hasAudio ?? this.hasAudio,
      thumbnailPath: thumbnailPath ?? this.thumbnailPath,
      missing: missing ?? this.missing,
    );
  }

  Map<String, dynamic> toMap() => {
        'id': id,
        'path': path,
        'kind': kind.id,
        'name': name,
        'durationMs': durationMs,
        'width': width,
        'height': height,
        'hasAudio': hasAudio,
        'thumbnailPath': thumbnailPath,
        'missing': missing,
      };

  factory StudioAsset.fromMap(Object? raw) {
    if (raw is! Map) {
      return const StudioAsset(
        id: '',
        path: '',
        kind: StudioAssetKind.image,
        name: '',
      );
    }
    final map = Map<String, dynamic>.from(raw);
    return StudioAsset(
      id: (map['id'] ?? '').toString(),
      path: (map['path'] ?? '').toString(),
      kind: StudioAssetKind.fromId(map['kind']),
      name: (map['name'] ?? '').toString(),
      durationMs: _assetInt(map['durationMs']),
      width: _assetInt(map['width']),
      height: _assetInt(map['height']),
      hasAudio: map['hasAudio'] == true,
      thumbnailPath: (map['thumbnailPath'] ?? '').toString(),
      missing: map['missing'] == true,
    );
  }
}

enum StudioAssetKind {
  video('video', 'Video'),
  image('image', 'Picture'),
  audio('audio', 'Audio');

  const StudioAssetKind(this.id, this.label);

  final String id;
  final String label;

  static StudioAssetKind fromId(Object? value) {
    final raw = value?.toString() ?? '';
    for (final kind in values) {
      if (kind.id == raw) return kind;
    }
    return StudioAssetKind.video;
  }

  static StudioAssetKind fromExtension(String name) {
    final dot = name.lastIndexOf('.');
    final extension = dot < 0 ? '' : name.substring(dot + 1).toLowerCase();
    switch (extension) {
      case 'mp4':
      case 'mov':
      case 'm4v':
      case 'webm':
      case 'mkv':
      case 'avi':
      case '3gp':
        return StudioAssetKind.video;
      case 'mp3':
      case 'm4a':
      case 'aac':
      case 'wav':
      case 'ogg':
      case 'opus':
      case 'flac':
        return StudioAssetKind.audio;
      default:
        return StudioAssetKind.image;
    }
  }
}

int _assetInt(Object? value) {
  if (value is int) return value;
  if (value is num) return value.round();
  return int.tryParse(value?.toString() ?? '') ?? 0;
}

/// What the platform could learn about a media file.
class StudioMediaInfo {
  const StudioMediaInfo({
    this.durationMs = 0,
    this.width = 0,
    this.height = 0,
    this.hasAudio = false,
  });

  final int durationMs;
  final int width;
  final int height;
  final bool hasAudio;
}
