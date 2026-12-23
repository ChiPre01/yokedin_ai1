/// Shared rendering limits for every client and backend.
///
/// The renderer's `RENDER_MAX_SECONDS` default, the Studio manifest cap and the
/// Worker validation all use 30 minutes. Waiters allow five extra minutes for
/// queueing, container startup, media upload and MP4 download.
class RenderLimits {
  const RenderLimits._();

  static const int maxRenderDurationMs = 30 * 60 * 1000;
  static const int maxRenderSeconds = 1800;

  /// Shared polling deadline used by both Storyteller and Creator Editor.
  static const Duration maxRenderWait = Duration(minutes: 35);

  /// Cloud MP4 retention after completion (matches the Worker and D1 cleanup).
  static const Duration cloudRetention = Duration(hours: 2);

  /// Signed browser download URL lifetime (matches the Worker).
  static const Duration signedDownloadTtl = Duration(minutes: 5);

  /// Maximum size of an input asset uploaded for a render (matches Worker).
  static const int maxUploadBytes = 64 * 1024 * 1024;
}
