import 'package:yoked_in/ai/movies/delivery/movie_delivery.dart';
import 'package:yoked_in/ai/movies/delivery/movie_files.dart';
import 'package:yoked_in/ai/movies/services/render_download.dart';
import 'package:yoked_in/ai/movies/services/render_service_client.dart';

/// A clear, user-facing save/download failure. No cloud deletion is triggered.
class RenderSaveException implements Exception {
  const RenderSaveException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Result of the download + platform save + optional cloud-confirmation step.
class RenderSaveOutcome {
  const RenderSaveOutcome({
    required this.saved,
    required this.savedTo,
    this.deliveryError = '',
    this.path = '',
    this.sizeBytes = 0,
    this.awaitingWebConfirmation = false,
    this.confirmationJobId = '',
    this.confirmationMessage = '',
    this.confirmationWarning = '',
    this.cloudDeleted = false,
  });

  /// True only after the platform reported that the file was saved (mobile),
  /// or after the user confirmed a browser download (cloud web).
  final bool saved;
  final String savedTo;
  final String deliveryError;
  final String path;
  final int sizeBytes;

  /// Cloud Web only: the browser download was started and the cloud copy waits
  /// for the explicit "I've saved my video" confirmation.
  final bool awaitingWebConfirmation;
  final String confirmationJobId;
  final String confirmationMessage;
  final String confirmationWarning;
  final bool cloudDeleted;
}

/// Platform save and cloud-confirmation flow shared by both editors.
///
/// Android/iOS: stream the MP4 to a temporary file, save through [MovieDelivery]
/// (gallery or file dialog), and call the authenticated confirmation endpoint
/// only after the platform reports success. A failed download or save leaves
/// the R2 object untouched for another attempt until the two-hour expiry.
///
/// Cloud Web: request a short-lived signed URL and start a normal browser
/// download. The browser cannot reliably report when the file reached the
/// download folder, so the UI asks the user to confirm explicitly. No
/// confirmation is sent merely because the URL was opened.
class RenderSaveService {
  const RenderSaveService({MovieDelivery? delivery})
      : _delivery = delivery ?? const MovieDelivery();

  final MovieDelivery _delivery;

  Future<RenderSaveOutcome> saveToDevice({
    required RenderServiceClient client,
    required String jobId,
    required String title,
    required String workDirectory,
    required String filenamePrefix,
    required bool hasAudio,
    void Function(int received, int? total)? onDownloadProgress,
    bool Function()? isCancelled,
  }) async {
    if (workDirectory.trim().isEmpty) {
      throw const RenderSaveException(
        'This device has no temporary folder to download the video into.',
      );
    }
    final dir = workDirectory.replaceAll(RegExp(r'[/\\]+$'), '');
    final path =
        '$dir/${filenamePrefix}_${DateTime.now().millisecondsSinceEpoch}.mp4';

    final DownloadedRender downloaded;
    try {
      downloaded = await client.downloadToFile(
        jobId,
        path,
        onProgress: onDownloadProgress,
        isCancelled: isCancelled,
      );
    } on RenderDownloadCancelled {
      throw const RenderSaveException('The export was cancelled.');
    } on RenderDownloadException catch (error) {
      throw RenderSaveException(
        client.isCloudBackend
            ? '${error.message} The cloud video is still available for '
                'another attempt until it expires.'
            : error.message,
      );
    } on RenderServiceException catch (error) {
      throw RenderSaveException(
        client.isCloudBackend
            ? '${error.message} The cloud video is still available for '
                'another attempt until it expires.'
            : error.message,
      );
    }

    final delivery = await _delivery.save(
      title: title,
      path: path,
      bytes: null,
      hasAudio: hasAudio,
    );

    if (!delivery.saved) {
      // Keep the temp file for "Try saving again" and keep the cloud copy.
      return RenderSaveOutcome(
        saved: false,
        savedTo: delivery.label,
        deliveryError: delivery.error.isNotEmpty
            ? delivery.error
            : 'The video could not be saved to this device.',
        path: path,
        sizeBytes: downloaded.bytes,
        confirmationJobId: client.isCloudBackend ? jobId : '',
      );
    }

    var cloudDeleted = false;
    var warning = '';
    if (client.isCloudBackend) {
      try {
        await client.confirmSaved(jobId);
        cloudDeleted = true;
      } on RenderServiceException catch (error) {
        warning = 'Saved to ${delivery.label}. The cloud copy could not be '
            'removed now (${error.message}) and will be deleted automatically '
            'within two hours.';
      }
    }

    // The platform save already succeeded; the temp copy is no longer needed.
    await MovieFiles.delete(path);

    return RenderSaveOutcome(
      saved: true,
      savedTo: delivery.label,
      path: path,
      sizeBytes: downloaded.bytes,
      confirmationJobId: client.isCloudBackend ? jobId : '',
      confirmationWarning: warning,
      cloudDeleted: cloudDeleted,
    );
  }

  /// Cloud Web: start a user-initiated browser download via a signed URL.
  Future<RenderSaveOutcome> startWebCloudDownload({
    required RenderServiceClient client,
    required String jobId,
    required String title,
  }) async {
    final RenderDownloadLink link;
    try {
      link = await client.requestDownloadUrl(jobId);
    } on RenderServiceException catch (error) {
      throw RenderSaveException(error.message);
    }

    final opened = await _delivery.openSignedDownload(
      url: link.url,
      filename: link.filename,
    );
    if (!opened) {
      throw const RenderSaveException(
        'The browser could not start the download. The cloud video is still '
        'available; try again.',
      );
    }

    return RenderSaveOutcome(
      saved: false,
      savedTo: '',
      awaitingWebConfirmation: true,
      confirmationJobId: jobId,
      confirmationMessage:
          'Your browser download has started. Wait for the browser to finish '
          'saving the video, then tap "I\'ve saved my video". The browser '
          'cannot tell this app when the download has actually finished, so '
          'the cloud copy is only removed after you confirm.',
    );
  }

  /// Called only after the platform save succeeded on a failed-status retry.
  Future<RenderSaveOutcome> confirmAfterLocalSave({
    required RenderServiceClient client,
    required String jobId,
    required String title,
    required String savedTo,
    required String path,
    required int sizeBytes,
  }) async {
    var cloudDeleted = false;
    var warning = '';
    try {
      await client.confirmSaved(jobId);
      cloudDeleted = true;
    } on RenderServiceException catch (error) {
      warning = 'Saved to $savedTo. The cloud copy could not be removed now '
          '(${error.message}) and will be deleted automatically within two '
          'hours.';
    }
    await MovieFiles.delete(path);
    return RenderSaveOutcome(
      saved: true,
      savedTo: savedTo,
      path: path,
      sizeBytes: sizeBytes,
      confirmationJobId: jobId,
      confirmationWarning: warning,
      cloudDeleted: cloudDeleted,
    );
  }
}
