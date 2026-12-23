import 'package:yoked_in/studio/model/studio_project.dart';

/// The JSON the render service needs to draw a Studio project.
///
/// It is the project itself (tracks and clips already serialise themselves for
/// the project store) plus the mapping from local asset ids to uploaded asset
/// ids, and one pre-mixed audio track. The container never sees a device path.
class StudioRenderManifest {
  const StudioRenderManifest._();

  /// Every media file the picture needs.
  ///
  /// Audio clips are not listed: the device mixes the whole timeline into one
  /// WAV, which the service uses directly. Hidden tracks are skipped because
  /// the renderer skips them too.
  static Set<String> requiredAssetIds(StudioProject project) {
    final ids = <String>{};
    for (final track in project.tracks) {
      if (track.isAudio || !track.visible) continue;
      for (final clip in track.clips) {
        if (!clip.kind.isVisual) continue;
        final assetId = clip.assetId.trim();
        if (assetId.isEmpty) continue;
        if (project.assetFor(assetId) == null) continue;
        ids.add(assetId);
      }
    }
    return ids;
  }

  static Map<String, dynamic> build({
    required StudioProject project,
    required Map<String, String> assetIds,
    required String audioAssetId,
    required bool includeAudio,
  }) {
    final settings = project.exportSettings;
    return {
      'kind': 'studio',
      'schemaVersion': 1,
      'title': project.name,
      'width': _even(settings.width),
      'height': _even(settings.height),
      'fps': settings.fps,
      'durationMs': project.durationMs,
      'videoKbps': settings.videoKbps,
      'audioKbps': settings.audioKbps,
      'includeAudio': includeAudio,
      'backgroundColor': project.backgroundColor,
      'assets': Map<String, String>.from(assetIds),
      'audioAssetId': audioAssetId,
      'tracks': [
        for (final track in project.tracks)
          {
            'kind': track.kind.id,
            'visible': track.visible,
            'clips': [for (final clip in track.clips) clip.toMap()],
          },
      ],
    };
  }

  /// H.264 4:2:0 cannot store an odd width or height, and the render service
  /// refuses one, so the manifest never sends it.
  static int _even(int value) => value.isEven ? value : value - 1;
}
