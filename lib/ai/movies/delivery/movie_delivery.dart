import 'package:file_saver/file_saver.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:yoked_in/ai/movies/models/movie_model.dart';
import 'package:yoked_in/ai/movies/services/render_web_download_stub.dart'
    if (dart.library.js_interop) 'package:yoked_in/ai/movies/services/render_web_download_web.dart';

/// Result of handing the finished file to the system.
class MovieDeliveryResult {
  const MovieDeliveryResult({
    required this.saved,
    required this.label,
    this.error = '',
  });

  final bool saved;

  /// Where it went, in the user's terms: "Movies/Yoked In", "Photos",
  /// "Downloads".
  final String label;

  final String error;
}

/// Saves the finished MP4 where the user can find it, and never deletes the
/// only copy before that has succeeded.
///
/// Android: `Movies/Yoked In` through MediaStore (the gallery album), falling
/// back to the system save dialog.
/// iOS: the Photos library with the app's album, falling back to the Files
/// document picker.
/// Web: a normal browser download.
class MovieDelivery {
  const MovieDelivery({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel('yoked_in/movie_encoder');

  final MethodChannel _channel;

  static const String album = 'Yoked In';

  /// Free bytes on the device, or null when the platform cannot report it.
  Future<int?> freeBytes() async {
    if (kIsWeb) return null;
    try {
      final value = await _channel.invokeMethod<int>('freeBytes');
      return value;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    } catch (_) {
      return null;
    }
  }

  /// True when this platform has a photo/gallery library to save into.
  bool get canSaveToGallery =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  /// Whether the platform offers a system save dialog or download.
  bool get canSaveFile => true;

  /// Saves [bytes] (web) or the file at [path] (mobile).
  ///
  /// [hasAudio] is only used to describe the file to the user; it never changes
  /// the bytes.
  Future<MovieDeliveryResult> save({
    required String title,
    required String path,
    Uint8List? bytes,
    required bool hasAudio,
  }) async {
    final name = _safeName(title);

    if (kIsWeb) {
      try {
        await FileSaver.instance.saveAs(
          name: name,
          bytes: bytes,
          fileExtension: 'mp4',
          mimeType: MimeType.mp4Video,
        );
        return const MovieDeliveryResult(
          saved: true,
          label: 'Downloads',
        );
      } catch (error) {
        debugPrint('Movie download failed: $error');
        return MovieDeliveryResult(
          saved: false,
          label: '',
          error: 'The browser could not download the movie. '
              'Please try again.',
        );
      }
    }

    // Gallery first: it is where the user expects a finished movie, and it is
    // the only route that makes the file openable outside the app on Android.
    if (canSaveToGallery) {
      try {
        await FileSaver.instance.saveToGallery(
          name: name,
          filePath: path,
          fileExtension: 'mp4',
          mimeType: MimeType.mp4Video,
          album: album,
        );
        return MovieDeliveryResult(
          saved: true,
          label: defaultTargetPlatform == TargetPlatform.iOS
              ? 'Photos · $album'
              : 'Movies · $album',
        );
      } catch (error) {
        debugPrint('Gallery save failed, falling back to the file dialog: '
            '$error');
      }
    }

    try {
      await FileSaver.instance.saveAs(
        name: name,
        filePath: path,
        fileExtension: 'mp4',
        mimeType: MimeType.mp4Video,
      );
      return const MovieDeliveryResult(saved: true, label: 'Saved file');
    } catch (error) {
      debugPrint('Movie file save failed: $error');
      return MovieDeliveryResult(
        saved: false,
        label: '',
        error: 'The movie could not be saved to this device. The file is still '
            'in the app and you can try saving it again.',
      );
    }
  }

  /// Starts a browser download from a short-lived signed URL.
  ///
  /// Returns false when the browser bridge is unavailable. This only starts
  /// the download; it cannot verify that the browser finished saving the file.
  Future<bool> openSignedDownload({
    required String url,
    required String filename,
  }) async {
    if (!kIsWeb) return false;
    return openSignedDownloadInBrowser(url, filename);
  }

  /// A short storage warning for the export screen, or null when there is room.
  ///
  /// The check only warns; it never blocks an export, because free space can
  /// change and an estimate is not a measurement.
  static String? storageWarning({
    required int? freeBytes,
    required int requiredBytes,
  }) {
    if (freeBytes == null) return null;
    if (freeBytes >= requiredBytes) return null;

    final neededMb = (requiredBytes / (1024 * 1024)).ceil();
    final freeMb = (freeBytes / (1024 * 1024)).floor();
    return 'This profile needs about $neededMb MB and the device reports '
        '$freeMb MB free. Choose a lower profile or free up space first.';
  }

  /// Estimated output size for a profile and a movie length.
  static int estimatedBytes(MovieRenderProfile profile, int durationMs) =>
      profile.estimatedBytes(durationMs);

  static String _safeName(String title) {
    final trimmed = title.trim().replaceAll(RegExp(r'[^\w\s-]'), '');
    final collapsed = trimmed.replaceAll(RegExp(r'\s+'), '_');
    if (collapsed.isEmpty) {
      return 'yoked_in_movie';
    }
    return collapsed.length > 60 ? collapsed.substring(0, 60) : collapsed;
  }
}
