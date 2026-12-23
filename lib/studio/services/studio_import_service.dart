import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:yoked_in/ai/movies/models/movie_model.dart';
import 'package:yoked_in/ai/movies/models/movie_scene.dart';
import 'package:yoked_in/services/cloudflare_media_service.dart';
import 'package:yoked_in/studio/engine/studio_audio_engine.dart';
import 'package:yoked_in/studio/engine/studio_editing.dart';
import 'package:yoked_in/studio/media/studio_media_source.dart';
import 'package:yoked_in/studio/model/studio_asset.dart';
import 'package:yoked_in/studio/model/studio_catalog.dart';
import 'package:yoked_in/studio/model/studio_project.dart';

/// Gets the user's own media into a project, without uploading any of it.
///
/// Android and iOS copy the picked file into the app's documents directory so
/// the project survives the picker's cache being cleared. The web keeps a blob
/// URL for the session and asks for a relink after a reload, which the editor
/// handles explicitly rather than hiding.
class StudioImportService {
  StudioImportService({StudioMediaPlatform? platform})
      : platform = platform ?? createStudioMediaPlatform();

  final StudioMediaPlatform platform;

  static const List<String> videoExtensions = [
    'mp4', 'mov', 'm4v', 'webm', 'mkv', '3gp', 'avi',
  ];

  static const List<String> imageExtensions = [
    'jpg', 'jpeg', 'png', 'webp', 'heic', 'heif', 'bmp', 'gif',
  ];

  static const List<String> audioExtensions = [
    'mp3', 'm4a', 'aac', 'wav', 'ogg', 'opus', 'flac',
  ];

  Future<List<StudioAsset>> pickVisuals() async {
    final files = await FilePicker.platform.pickFiles(
      allowMultiple: true,
      type: FileType.custom,
      allowedExtensions: [...videoExtensions, ...imageExtensions],
      withData: kIsWeb,
    );
    return _importFiles(files?.files ?? const []);
  }

  Future<List<StudioAsset>> pickAudio() async {
    final files = await FilePicker.platform.pickFiles(
      allowMultiple: true,
      type: FileType.custom,
      allowedExtensions: audioExtensions,
      withData: kIsWeb,
    );
    return _importFiles(files?.files ?? const []);
  }

  Future<List<StudioAsset>> _importFiles(List<PlatformFile> files) async {
    final assets = <StudioAsset>[];
    for (final file in files) {
      final asset = await _importPicked(file);
      if (asset != null) assets.add(asset);
    }
    return assets;
  }

  Future<StudioAsset?> _importPicked(PlatformFile file) async {
    try {
      final kind = StudioAssetKind.fromExtension(file.name);
      var path = '';

      if (kIsWeb) {
        final bytes = file.bytes;
        if (bytes != null && bytes.isNotEmpty) {
          path = await platform.importBytes(bytes, file.name);
        }
        path = path.isEmpty ? (file.path ?? '') : path;
      } else {
        final source = file.path;
        if (source == null || source.isEmpty) return null;
        path = await platform.importPath(source, file.name);
      }

      if (path.isEmpty) return null;
      return await createAsset(path: path, name: file.name, kind: kind);
    } catch (error) {
      debugPrint('Studio media import failed: $error');
      return null;
    }
  }

  /// Probes a file and builds an asset from it.
  Future<StudioAsset?> createAsset({
    required String path,
    required String name,
    required StudioAssetKind kind,
  }) async {
    var width = 0;
    var height = 0;
    var durationMs = 0;
    var hasAudio = kind == StudioAssetKind.audio;

    if (kind == StudioAssetKind.image) {
      final size = await _imageSize(path);
      width = size.$1;
      height = size.$2;
    } else {
      final info = await platform.probe(path, kind);
      width = info.width;
      height = info.height;
      durationMs = info.durationMs;
      hasAudio = kind == StudioAssetKind.audio ? true : info.hasAudio;
      if (durationMs <= 0 && kind == StudioAssetKind.audio) {
        final bytes = await platform.readBytes(path);
        if (bytes != null) {
          durationMs = await _wavDuration(bytes);
        }
      }
    }

    return StudioAsset(
      id: StudioEditing.newId('asset'),
      path: path,
      kind: kind,
      name: name,
      durationMs: durationMs,
      width: width,
      height: height,
      hasAudio: hasAudio,
    );
  }

  Future<(int, int)> _imageSize(String path) async {
    final bytes = await platform.readBytes(path);
    if (bytes == null) return (0, 0);
    try {
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      final width = frame.image.width;
      final height = frame.image.height;
      frame.image.dispose();
      codec.dispose();
      return (width, height);
    } catch (error) {
      debugPrint('Studio picture size could not be read: $error');
      return (0, 0);
    }
  }

  Future<int> _wavDuration(List<int> bytes) async {
    // Only WAV can be measured without a full decode; other formats rely on the
    // platform probe. This is used by the browser, where a generated WAV has no
    // media container to ask for its length.
    if (bytes.length < 44) return 0;
    final data = ByteData.sublistView(Uint8List.fromList(bytes));

    String tag(int offset) => String.fromCharCodes(
          bytes.sublist(offset, offset + 4),
        );

    if (tag(0) != 'RIFF' || tag(8) != 'WAVE') return 0;

    var byteRate = 0;
    var offset = 12;
    while (offset + 8 <= bytes.length) {
      final id = tag(offset);
      final size = data.getUint32(offset + 4, Endian.little);
      final payload = offset + 8;

      if (id == 'fmt ' && payload + 12 <= bytes.length) {
        byteRate = data.getUint32(payload + 8, Endian.little);
      } else if (id == 'data') {
        if (byteRate <= 0) return 0;
        final available = bytes.length - payload;
        final length = size <= 0 || size > available ? available : size;
        return (length / byteRate * 1000).round();
      }

      offset = payload + (size == 0 ? 0 : size + (size.isOdd ? 1 : 0));
      if (size <= 0) break;
    }
    return 0;
  }

  /// Adds a generated library track to the project as a normal audio asset.
  Future<StudioAsset?> createSound(StudioSoundTrack sound) async {
    try {
      final wav = StudioSoundGenerator.generateWav(sound);
      final name = '${sound.name}.wav';
      final path = await platform.importBytes(wav, name);
      if (path.isEmpty) return null;
      return StudioAsset(
        id: StudioEditing.newId('asset'),
        path: path,
        kind: StudioAssetKind.audio,
        name: sound.name,
        durationMs: sound.durationMs,
        hasAudio: true,
      );
    } catch (error) {
      debugPrint('Studio sound generation failed: $error');
      return null;
    }
  }

  /// Downloads one AI Movie Studio scene picture into local storage.
  ///
  /// This is the only network read in the whole Studio feature, and it only
  /// fetches images the user's own Movie Studio generated. Nothing is sent.
  Future<StudioAsset?> importRemoteImage({
    required String url,
    required String name,
  }) async {
    try {
      final bytes = await CloudflareMediaService.instance.downloadMedia(url);
      if (bytes.isEmpty) return null;
      final path = await platform.importBytes(bytes, name);
      if (path.isEmpty) return null;
      return await createAsset(
        path: path,
        name: name,
        kind: StudioAssetKind.image,
      );
    } catch (error) {
      debugPrint('Studio scene picture could not be imported: $error');
      return null;
    }
  }

  /// Re-links a missing asset to a new file, keeping every edit intact.
  Future<StudioAsset?> relink(StudioAsset asset) async {
    final files = await FilePicker.platform.pickFiles(
      allowMultiple: false,
      type: FileType.any,
      withData: kIsWeb,
    );
    final file = files?.files.firstOrNull;
    if (file == null) return null;

    try {
      var path = '';
      if (kIsWeb) {
        final bytes = file.bytes;
        if (bytes != null && bytes.isNotEmpty) {
          path = await platform.importBytes(bytes, file.name);
        }
      } else if (file.path != null) {
        path = await platform.importPath(file.path!, file.name);
      }
      if (path.isEmpty) return null;

      final replaced = await createAsset(
        path: path,
        name: file.name.isEmpty ? asset.name : file.name,
        kind: asset.kind,
      );
      if (replaced == null) return null;
      return asset.copyWith(
        path: replaced.path,
        name: replaced.name,
        durationMs: replaced.durationMs,
        width: replaced.width,
        height: replaced.height,
        hasAudio: replaced.hasAudio,
        missing: false,
      );
    } catch (error) {
      debugPrint('Studio media relink failed: $error');
      return null;
    }
  }

  Future<List<StudioAsset>> checkMissing(List<StudioAsset> assets) async {
    final checked = <StudioAsset>[];
    for (final asset in assets) {
      final exists = await platform.exists(asset.path);
      checked.add(asset.copyWith(missing: !exists));
    }
    return checked;
  }
}

/// Hands AI Movie Studio's finished scenes to the editor.
///
/// The pictures are the ones the user already generated; the scene durations,
/// transitions and character dialogue timing are carried across so the first
/// edit in Studio matches the movie they just made. Everything remains editable
/// afterwards: this creates clips, not a flattened video.
class StudioMovieBridge {
  const StudioMovieBridge._();

  static Future<StudioProject> createProject({
    required MovieModel movie,
    required StudioImportService importer,
  }) async {
    final readyScenes = movie.scenes
        .where((scene) => scene.imageStatus == SceneImageStatus.ready)
        .toList()
      ..sort((a, b) => a.index.compareTo(b.index));

    if (readyScenes.isEmpty) {
      throw StateError(
        'This movie has no finished scenes to edit yet. Illustrate the '
        'scenes in Movie Studio first.',
      );
    }

    var project = StudioEditing.newProject(
      name: movie.title.trim().isEmpty ? 'Movie edit' : movie.title,
      width: movie.profile.width,
      height: movie.profile.height,
      fps: 24,
      sourceMovieId: movie.id,
    );

    final visualTrack = project.tracks.firstWhere(
      (track) => track.kind == StudioTrackKind.video,
    );
    final audioTrack = project.tracks.firstWhere(
      (track) => track.kind == StudioTrackKind.audio,
    );

    var cursor = 0;
    for (final scene in readyScenes) {
      StudioAsset? picture;
      if (scene.imageUrl.trim().isNotEmpty) {
        picture = await importer.importRemoteImage(
          url: scene.imageUrl,
          name: 'Scene ${scene.index + 1}.png',
        );
      }

      final duration = scene.resolvedDurationMs.clamp(1200, 30000);
      if (picture != null) {
        project = StudioEditing.addAsset(
          project,
          picture,
          trackId: visualTrack.id,
          startMs: cursor,
          durationMs: duration,
        );

        final clip = project.trackById(visualTrack.id)!.clips.last;
        project = StudioEditing.replaceClip(
          project,
          clip.copyWith(
            name: scene.title,
            transitionIn: StudioTransition(
              type: _transitionFor(scene.transition),
              durationMs: 550,
            ),
          ),
        );
      }

      // Character speech that was already exported on this device becomes a
      // normal audio clip, so it can be trimmed, moved or replaced like any
      // other sound.
      for (final line in scene.dialogue) {
        if (!line.hasAudio) continue;
        final exists = await importer.platform.exists(line.audioPath);
        if (!exists) continue;

        final imported = await importer.platform.importPath(
          line.audioPath,
          '${scene.index + 1}_${line.characterName}.wav',
        );
        if (imported.isEmpty) continue;

        final asset = StudioAsset(
          id: StudioEditing.newId('asset'),
          path: imported,
          kind: StudioAssetKind.audio,
          name: '${line.characterName}: ${line.text}',
          durationMs: line.durationMs,
          hasAudio: true,
        );
        project = StudioEditing.addGeneratedClip(
          project,
          asset,
          StudioClipKind.audio,
          trackId: audioTrack.id,
          startMs: cursor + line.startMs,
          durationMs: line.durationMs.clamp(200, 30000),
        );
      }

      cursor += duration;
    }

    return project.copyWith(version: project.version + 1);
  }

  static StudioTransitionType _transitionFor(MovieTransition transition) {
    switch (transition) {
      case MovieTransition.cut:
        return StudioTransitionType.cut;
      case MovieTransition.fade:
        return StudioTransitionType.fade;
      case MovieTransition.dissolve:
        return StudioTransitionType.dissolve;
      case MovieTransition.slide:
        return StudioTransitionType.slide;
    }
  }
}
