import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:http/http.dart' as http;
import 'package:yoked_in/ai/movies/services/render_download.dart';
import 'package:yoked_in/ai/movies/services/render_limits.dart';
import 'package:yoked_in/ai/movies/services/render_service_config.dart';

/// Returns the signed-in user's Firebase ID token. `forceRefresh` is passed to
/// Firebase only after a 401 so an expired cached token recovers once.
typedef RenderIdTokenProvider = Future<String?> Function(bool forceRefresh);

/// A rendering job as the service reports it.
class RenderServiceJob {
  const RenderServiceJob({
    required this.id,
    required this.status,
    required this.phase,
    required this.progress,
    this.error = '',
    this.warnings = const [],
    this.title = '',
    this.movieId = '',
    this.width = 0,
    this.height = 0,
    this.fps = 0,
    this.durationMs = 0,
    this.framesDone = 0,
    this.totalFrames = 0,
    this.sizeBytes = 0,
    this.hasAudio = false,
    this.fileUrl = '',
    this.completedAt = 0,
    this.expiresAt = 0,
    this.videoState = '',
    this.downloadState = '',
  });

  /// queued | starting | downloading | rendering | finalizing | completed |
  /// failed | cancelled
  final String id;
  final String status;
  final String phase;

  /// 0..100.
  final double progress;

  final String error;
  final List<String> warnings;
  final String title;
  final String movieId;
  final int width;
  final int height;
  final int fps;
  final int durationMs;
  final int framesDone;
  final int totalFrames;
  final int sizeBytes;
  final bool hasAudio;
  final String fileUrl;

  /// Cloud job metadata. Zero/empty on the local Docker service.
  final int completedAt;
  final int expiresAt;
  final String videoState;
  final String downloadState;

  bool get isFinished =>
      status == 'completed' || status == 'failed' || status == 'cancelled';

  bool get isCompleted => status == 'completed';

  bool get isCancelled => status == 'cancelled';

  /// True when the cloud MP4 is no longer downloadable because it expired or
  /// was already deleted.
  bool get isCloudVideoUnavailable =>
      videoState == 'expired' || videoState == 'deleted';

  String get cloudUnavailableMessage {
    if (videoState == 'deleted') {
      return 'This video was already removed from the cloud after it was saved. '
          'Render it again to make a new copy.';
    }
    return 'This video expired and was removed from the cloud after two hours. '
        'Render it again to make a new copy.';
  }

  factory RenderServiceJob.fromJson(Map<String, dynamic> json) {
    return RenderServiceJob(
      id: (json['id'] ?? '').toString(),
      status: (json['status'] ?? '').toString(),
      phase: (json['phase'] ?? '').toString(),
      progress: _double(json['progress']),
      error: (json['error'] ?? '').toString(),
      warnings: json['warnings'] is List
          ? (json['warnings'] as List).map((item) => item.toString()).toList()
          : const [],
      title: (json['title'] ?? '').toString(),
      movieId: (json['movieId'] ?? '').toString(),
      width: _int(json['width']),
      height: _int(json['height']),
      fps: _int(json['fps']),
      durationMs: _int(json['durationMs']),
      framesDone: _int(json['framesDone']),
      totalFrames: _int(json['totalFrames']),
      sizeBytes: _int(json['sizeBytes']),
      hasAudio: json['hasAudio'] == true,
      fileUrl: (json['fileUrl'] ?? '').toString(),
      completedAt: _int(json['completedAt']),
      expiresAt: _int(json['expiresAt']),
      videoState: (json['videoState'] ?? '').toString(),
      downloadState: (json['downloadState'] ?? '').toString(),
    );
  }

  static int _int(Object? value) {
    if (value is int) return value;
    if (value is num) return value.round();
    return int.tryParse(value?.toString() ?? '') ?? 0;
  }

  static double _double(Object? value) {
    if (value is num) return value.toDouble();
    return double.tryParse(value?.toString() ?? '') ?? 0;
  }
}

/// Anything the render service refused, or the network broke.
class RenderServiceException implements Exception {
  const RenderServiceException(
    this.message, {
    this.statusCode = 0,
    this.isConnectionError = false,
  });

  final String message;
  final int statusCode;
  final bool isConnectionError;

  @override
  String toString() => message;
}

/// A short-lived signed URL for a cloud browser download.
class RenderDownloadLink {
  const RenderDownloadLink({
    required this.url,
    required this.filename,
    this.expiresAt = 0,
    this.expiresInSeconds = 0,
  });

  final String url;
  final String filename;
  final int expiresAt;
  final int expiresInSeconds;
}

/// Talks to the render service: local Docker by default, or the cloud
/// `yokedin-render-api` Worker when [cloudBackend] is true.
///
/// Cloud mode never sends a UID as proof of identity and never embeds a shared
/// secret. It sends `Authorization: Bearer <Firebase ID token>` on every call,
/// derives identity from the verified token on the Worker, and refreshes the
/// token once on a 401. Local mode keeps the existing `X-Render-Owner` and
/// optional static token headers so the Docker fallback keeps working.
class RenderServiceClient {
  RenderServiceClient({
    required String baseUrl,
    String apiToken = '',
    String ownerUid = '',
    bool cloudBackend = false,
    RenderIdTokenProvider? idTokenProvider,
    http.Client? httpClient,
    Future<void> Function(Duration)? retrySleep,
    Duration Function()? retryElapsed,
  })  : baseUrl = _normalise(baseUrl),
        _token = apiToken.trim(),
        _owner = ownerUid.trim(),
        _cloudBackend = cloudBackend,
        _idTokenProvider = idTokenProvider,
        _http = httpClient ?? http.Client(),
        _retrySleep = retrySleep,
        _retryElapsed = retryElapsed;

  /// Builds a client from the current [RenderServiceConfig]. Cloud builds use
  /// Firebase auth; local builds keep the Docker headers.
  factory RenderServiceClient.fromConfig({
    required RenderServiceConfig config,
    required String ownerUid,
    RenderIdTokenProvider? idTokenProvider,
    http.Client? httpClient,
  }) {
    return RenderServiceClient(
      baseUrl: config.normalisedBaseUrl,
      apiToken: config.isCloud ? '' : config.apiToken,
      ownerUid: config.isCloud ? '' : ownerUid,
      cloudBackend: config.isCloud,
      idTokenProvider: idTokenProvider,
      httpClient: httpClient,
    );
  }

  final String baseUrl;
  final String _token;
  final String _owner;
  final bool _cloudBackend;
  final RenderIdTokenProvider? _idTokenProvider;
  final http.Client _http;
  final Future<void> Function(Duration)? _retrySleep;
  final Duration Function()? _retryElapsed;

  bool get isCloudBackend => _cloudBackend;

  static const Duration _shortTimeout = Duration(seconds: 15);
  static const Duration _uploadTimeout = Duration(minutes: 4);
  static const Duration _downloadTimeout = Duration(minutes: 30);
  static const int _maxRateLimitRetries = 8;
  static const Duration _maxRateLimitRetryWindow = Duration(minutes: 2);
  static const Duration _rateLimitBaseDelay = Duration(seconds: 1);
  static const Duration _rateLimitMaxDelay = Duration(seconds: 20);

  static String _normalise(String value) {
    var url = value.trim();
    while (url.endsWith('/')) {
      url = url.substring(0, url.length - 1);
    }
    return url;
  }

  Uri _uri(String path) => Uri.parse('$baseUrl$path');

  Future<String> _firebaseToken(bool forceRefresh) async {
    try {
      if (_idTokenProvider != null) {
        final token = await _idTokenProvider(forceRefresh);
        if (token == null || token.isEmpty) {
          throw const RenderServiceException(
            'Unable to get your sign-in token. Please sign in again.',
            statusCode: 401,
          );
        }
        return token;
      }
      final user = FirebaseAuth.instance.currentUser;
      if (user == null) {
        throw const RenderServiceException(
          'Sign in before rendering in the cloud.',
          statusCode: 401,
        );
      }
      final token = await user.getIdToken(forceRefresh);
      if (token == null || token.isEmpty) {
        throw const RenderServiceException(
          'Unable to get your sign-in token. Please sign in again.',
          statusCode: 401,
        );
      }
      return token;
    } on RenderServiceException {
      rethrow;
    } catch (error) {
      throw RenderServiceException(
        'Could not get your sign-in token. Please sign in again. ($error)',
        statusCode: 401,
      );
    }
  }

  Future<Map<String, String>> _requestHeaders(
      {bool forceRefresh = false}) async {
    final headers = <String, String>{'Accept': 'application/json'};
    if (_cloudBackend) {
      final token = await _firebaseToken(forceRefresh);
      headers['Authorization'] = 'Bearer $token';
    } else {
      if (_owner.isNotEmpty) headers['X-Render-Owner'] = _owner;
      if (_token.isNotEmpty) headers['Authorization'] = 'Bearer $_token';
    }
    return headers;
  }

  String _timeoutMessage(String what) => _cloudBackend
      ? 'The cloud render service did not answer while trying to $what. '
          'Check your internet connection and try again.'
      : 'The render service did not answer while trying to $what. '
          'Check that the Docker container is running.';

  RenderServiceException _connection(http.ClientException error) {
    if (_cloudBackend) {
      return const RenderServiceException(
        'The cloud render service could not be reached. Check your internet '
        'connection and try again.',
        isConnectionError: true,
      );
    }
    return RenderServiceException(
      'The render service could not be reached at $baseUrl. '
      'Start it with "docker compose up -d" in the rendering folder, then '
      'check the address. On a phone, use the computer\'s LAN address, not '
      '127.0.0.1.',
      isConnectionError: true,
    );
  }

  /// Sends an authenticated request, retrying once with a refreshed Firebase
  /// ID token when the Worker answers 401, and backing off on 429 rate limits.
  Future<http.Response> _sendAuthorized(
    Future<http.Response> Function(Map<String, String> headers) send, {
    Duration timeout = _shortTimeout,
    required String what,
    bool retryOnRateLimit = true,
  }) async {
    final maxAuthAttempts = _cloudBackend ? 2 : 1;
    final stopwatch = Stopwatch()..start();
    Duration elapsed() => _retryElapsed?.call() ?? stopwatch.elapsed;
    var rateLimitRetries = 0;
    var forceRefresh = false;
    var refreshedAfter401 = false;

    Map<String, String>? headers;
    for (var authAttempt = 0; authAttempt < maxAuthAttempts; authAttempt += 1) {
      headers ??= await _requestHeaders(forceRefresh: forceRefresh);
      forceRefresh = false;
      late http.Response response;
      try {
        response = await send(headers).timeout(timeout);
      } on TimeoutException {
        throw RenderServiceException(_timeoutMessage(what));
      } on http.ClientException catch (error) {
        throw _connection(error);
      }

      if (response.statusCode == 401 && _cloudBackend && !refreshedAfter401) {
        refreshedAfter401 = true;
        forceRefresh = true;
        headers = null;
        continue;
      }

      if (response.statusCode == 429 && retryOnRateLimit) {
        final retryAfter = _retryAfterDelay(response);
        final delay = retryAfter ?? _rateLimitBackoff(rateLimitRetries + 1);
        // A 429 is a clear rejection before work is accepted, so retrying is
        // safe even for POST uploads. Ambiguous non-429 failures are not retried.
        final canRetry = rateLimitRetries < _maxRateLimitRetries &&
            elapsed() + delay <= _maxRateLimitRetryWindow;
        if (canRetry) {
          rateLimitRetries += 1;
          await _waitForRetry(delay);
          // Keep the same auth-attempt slot; do not burn the 401 refresh.
          authAttempt -= 1;
          continue;
        }
        throw RenderServiceException(
          _detail(response) ?? _rateLimitMessage(what, retryAfter: retryAfter),
          statusCode: 429,
        );
      }

      if (response.statusCode >= 200 && response.statusCode < 300) {
        return response;
      }
      throw RenderServiceException(
        _detail(response) ?? 'The render service could not $what.',
        statusCode: response.statusCode,
      );
    }
    throw const RenderServiceException(
      'The render service refused this account.',
      statusCode: 401,
    );
  }

  /// True when the service answers and reports itself healthy.
  Future<Map<String, dynamic>> health() async {
    final response = await _sendAuthorized(
      (headers) => _http.get(_uri('/health'), headers: headers),
      timeout: const Duration(seconds: 8),
      what: 'check the render service',
    );
    return _json(response);
  }

  static final RegExp _retryAfterSeconds = RegExp(r'^\s*(\d+)\s*$');
  static final RegExp _retryAfterHttpDate = RegExp(
    r'^[A-Za-z]{3},\s*(\d{1,2})\s+([A-Za-z]{3})\s+(\d{4})\s+'
    r'(\d{2}):(\d{2}):(\d{2})\s+(GMT|UTC)$',
  );
  static const Map<String, int> _months = {
    'Jan': 1, 'Feb': 2, 'Mar': 3, 'Apr': 4, 'May': 5, 'Jun': 6,
    'Jul': 7, 'Aug': 8, 'Sep': 9, 'Oct': 10, 'Nov': 11, 'Dec': 12,
  };
  static final math.Random _retryRandom = math.Random();

  Duration? _retryAfterDelay(http.BaseResponse response) {
    final raw = response.headers['retry-after'];
    if (raw == null) return null;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final seconds = int.tryParse(_retryAfterSeconds.firstMatch(trimmed)?.group(1) ?? '');
    if (seconds != null) {
      if (seconds <= 0) return Duration.zero;
      return Duration(seconds: seconds);
    }
    final match = _retryAfterHttpDate.firstMatch(trimmed);
    if (match != null) {
      final month = _months[match.group(2)];
      if (month == null) return null;
      final date = DateTime.utc(
        int.parse(match.group(3)!),
        month,
        int.parse(match.group(1)!),
        int.parse(match.group(4)!),
        int.parse(match.group(5)!),
        int.parse(match.group(6)!),
      );
      final delta = date.difference(DateTime.now().toUtc());
      return delta.isNegative ? Duration.zero : delta;
    }
    return null;
  }

  Duration _rateLimitBackoff(int retryNumber) {
    final exponent = math.max(0, retryNumber - 1);
    final maxMs = _rateLimitMaxDelay.inMilliseconds;
    final baseMs = _rateLimitBaseDelay.inMilliseconds;
    final factor = 1 << math.min(exponent, 10);
    final unclamped = baseMs * factor;
    final capMs = unclamped > maxMs ? maxMs : unclamped;
    final jitterMs = _retryRandom.nextInt((capMs ~/ 4) + 1);
    return Duration(milliseconds: capMs + jitterMs);
  }

  String _rateLimitMessage(String what, {Duration? retryAfter}) {
    final wait = retryAfter;
    final waitHint = wait != null && wait.inSeconds > 0
        ? ' Please wait about ${wait.inSeconds} seconds and try again.'
        : ' Please try again in a moment.';
    return 'The render service is busy right now while trying to $what.$waitHint';
  }

  Future<void> _waitForRetry(Duration delay) async {
    if (delay <= Duration.zero) return;
    final sleep = _retrySleep;
    if (sleep != null) {
      await sleep(delay);
      return;
    }
    await Future<void>.delayed(delay);
  }

  /// Uploads a WAV, image or video and returns the asset id the manifest
  /// should reference.
  ///
  /// Cloud uploads retry on HTTP 429 (rate-limited) with `Retry-After` or
  /// exponential backoff + jitter, bounded by count and total time. 429 is a
  /// clear rejection before the upload is accepted, so retrying does not
  /// duplicate assets. Ambiguous failures (timeouts/connection drops after the
  /// request was sent) are not retried automatically because the server may
  /// have already stored the asset.
  Future<String> uploadAsset({
    required Uint8List bytes,
    required String filename,
    required String contentType,
  }) async {
    if (bytes.isEmpty) {
      throw const RenderServiceException('There was no media to upload.');
    }

    final maxAuthAttempts = _cloudBackend ? 2 : 1;
    final stopwatch = Stopwatch()..start();
    Duration elapsed() => _retryElapsed?.call() ?? stopwatch.elapsed;
    var rateLimitRetries = 0;
    var forceRefresh = false;
    var refreshedAfter401 = false;

    Map<String, String>? headers;
    for (var authAttempt = 0; authAttempt < maxAuthAttempts; authAttempt += 1) {
      headers ??= await _requestHeaders(forceRefresh: forceRefresh);
      forceRefresh = false;
      final request = http.MultipartRequest('POST', _uri('/v1/assets'))
        ..headers.addAll(headers)
        ..files.add(
          http.MultipartFile.fromBytes('file', bytes, filename: filename),
        );

      late http.StreamedResponse streamed;
      try {
        streamed = await _http.send(request).timeout(_uploadTimeout);
      } on TimeoutException {
        throw RenderServiceException(_timeoutMessage('upload the media'));
      } on http.ClientException catch (error) {
        throw _connection(error);
      }

      final response = await http.Response.fromStream(streamed);

      if (response.statusCode == 401 && _cloudBackend && !refreshedAfter401) {
        refreshedAfter401 = true;
        forceRefresh = true;
        headers = null;
        continue;
      }

      if (response.statusCode == 429) {
        final retryAfter = _retryAfterDelay(response);
        final delay = retryAfter ?? _rateLimitBackoff(rateLimitRetries + 1);
        final canRetry = rateLimitRetries < _maxRateLimitRetries &&
            elapsed() + delay <= _maxRateLimitRetryWindow;
        if (canRetry) {
          rateLimitRetries += 1;
          await _waitForRetry(delay);
          // Keep auth-attempt slot so a later 401 can still refresh once.
          authAttempt -= 1;
          continue;
        }
        throw RenderServiceException(
          _detail(response) ?? _rateLimitMessage('upload the media', retryAfter: retryAfter),
          statusCode: 429,
        );
      }

      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw RenderServiceException(
          _detail(response) ?? 'The render service did not accept the media.',
          statusCode: response.statusCode,
        );
      }
      final body = _json(response);
      final assetId = (body['assetId'] ?? '').toString();
      if (assetId.isEmpty) {
        throw const RenderServiceException(
          'The render service did not accept the media file.',
        );
      }
      return assetId;
    }
    throw const RenderServiceException(
      'The render service refused this account.',
      statusCode: 401,
    );
  }

  Future<RenderServiceJob> submit(Map<String, dynamic> manifest) async {
    final response = await _sendAuthorized(
      (headers) => _http.post(
        _uri('/v1/renders'),
        headers: {...headers, 'Content-Type': 'application/json'},
        body: jsonEncode(manifest),
      ),
      timeout: const Duration(seconds: 30),
      what: 'start the render',
    );
    return RenderServiceJob.fromJson(_json(response));
  }

  Future<RenderServiceJob> job(String id) async {
    final response = await _sendAuthorized(
      (headers) => _http.get(_uri('/v1/renders/$id'), headers: headers),
      what: 'check the render',
    );
    return RenderServiceJob.fromJson(_json(response));
  }

  Future<RenderServiceJob> cancel(String id) async {
    final response = await _sendAuthorized(
      (headers) => _http.delete(_uri('/v1/renders/$id'), headers: headers),
      what: 'cancel the render',
    );
    return RenderServiceJob.fromJson(_json(response));
  }

  /// Cloud only: gets a short-lived, job/uid-scoped signed URL for the browser
  /// to download the MP4 directly.
  Future<RenderDownloadLink> requestDownloadUrl(String jobId) async {
    if (!_cloudBackend) {
      throw const RenderServiceException(
        'Signed download links are only available from the cloud service.',
      );
    }
    final response = await _sendAuthorized(
      (headers) => _http.post(
        _uri('/v1/renders/$jobId/download-url'),
        headers: headers,
      ),
      what: 'prepare the download',
    );
    final body = _json(response);
    final url = (body['url'] ?? '').toString();
    if (url.isEmpty) {
      throw const RenderServiceException(
        'The render service did not return a download link.',
      );
    }
    return RenderDownloadLink(
      url: url,
      filename: (body['filename'] ?? 'yoked_in_movie.mp4').toString(),
      expiresAt: RenderServiceJob._int(body['expiresAt']),
      expiresInSeconds: RenderServiceJob._int(body['expiresInSeconds']),
    );
  }

  /// Cloud only: confirms that the user saved the video on the device (or
  /// explicitly confirmed the browser download). The Worker verifies ownership
  /// and deletes the R2 MP4. Repeated calls are idempotent.
  Future<Map<String, dynamic>> confirmSaved(String jobId) async {
    if (!_cloudBackend) {
      throw const RenderServiceException(
        'Cloud save confirmation is not used with the local Docker renderer.',
      );
    }
    final response = await _sendAuthorized(
      (headers) => _http.post(
        _uri('/v1/renders/$jobId/confirm-save'),
        headers: headers,
      ),
      what: 'confirm the saved video',
    );
    return _json(response);
  }

  /// Opens a streaming download response for the finished MP4. The response
  /// body is not read into memory here; callers stream it to disk.
  Future<http.StreamedResponse> streamDownload(String jobId) async {
    final attempts = _cloudBackend ? 2 : 1;
    for (var attempt = 0; attempt < attempts; attempt += 1) {
      final headers = await _requestHeaders(forceRefresh: attempt > 0);
      final request = http.Request(
        'GET',
        _uri('/v1/renders/$jobId/file'),
      )..headers.addAll(headers);

      late http.StreamedResponse streamed;
      try {
        streamed = await _http.send(request).timeout(_downloadTimeout);
      } on TimeoutException {
        throw RenderServiceException(_timeoutMessage('download the movie'));
      } on http.ClientException catch (error) {
        throw _connection(error);
      }

      if (streamed.statusCode == 401 && _cloudBackend && attempt == 0) {
        await streamed.stream.drain<void>().catchError((_) {});
        continue;
      }
      if (streamed.statusCode >= 200 && streamed.statusCode < 300) {
        return streamed;
      }
      final response = await http.Response.fromStream(streamed);
      throw RenderServiceException(
        _detail(response) ?? 'The render service could not download the movie.',
        statusCode: response.statusCode,
      );
    }
    throw const RenderServiceException(
      'The render service refused this account.',
      statusCode: 401,
    );
  }

  /// Streams the finished MP4 into [path] in small chunks. Supports files
  /// larger than 64 MB without loading the whole video into memory; a partial
  /// file is removed if the download fails or is cancelled.
  Future<DownloadedRender> downloadToFile(
    String jobId,
    String path, {
    void Function(int received, int? total)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final streamed = await streamDownload(jobId);
    return saveDownloadStream(
      stream: streamed.stream,
      path: path,
      expectedBytes: streamed.contentLength,
      onProgress: onProgress,
      isCancelled: isCancelled,
    );
  }

  /// Downloads the finished MP4 into memory. Only used by the local Docker Web
  /// fallback; cloud Web uses the signed browser download flow instead. There
  /// is no 64 MB cap here; mobile and cloud downloads stream to a temp file.
  Future<Uint8List> download(String jobId) async {
    final response = await _sendAuthorized(
      (headers) => _http.get(
        _uri('/v1/renders/$jobId/file'),
        headers: headers,
      ),
      timeout: _downloadTimeout,
      what: 'download the movie',
    );

    final bytes = response.bodyBytes;
    if (bytes.isEmpty) {
      throw const RenderServiceException(
        'The render service returned an empty video file.',
      );
    }
    if (bytes.length < 1024 || !_looksLikeMp4(bytes)) {
      throw const RenderServiceException(
        'The downloaded file is not a playable MP4. Please render again.',
      );
    }
    return bytes;
  }

  void close() => _http.close();

  // -- internals ----------------------------------------------------------

  static bool _looksLikeMp4(Uint8List bytes) {
    if (bytes.length < 12) return false;
    return bytes[4] == 0x66 && // f
        bytes[5] == 0x74 && // t
        bytes[6] == 0x79 && // y
        bytes[7] == 0x70; // p
  }

  Map<String, dynamic> _json(http.Response response) {
    final body = response.body.trim();
    if (body.isEmpty) return const {};
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map<String, dynamic>) return decoded;
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {
      // Fall through to a readable error.
    }
    throw const RenderServiceException(
      'The render service returned a response this app could not read.',
    );
  }

  String? _detail(http.Response response) {
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is Map && decoded['detail'] != null) {
        return decoded['detail'].toString();
      }
    } catch (_) {
      // Not JSON: fall back to the status code below.
    }
    if (response.statusCode == 401 || response.statusCode == 403) {
      return 'The render service refused this account.';
    }
    if (response.statusCode == 404) {
      return 'The render service no longer has this job.';
    }
    if (response.statusCode == 410) {
      return 'This video expired and was removed from the cloud after two hours. '
          'Render it again to make a new copy.';
    }
    return null;
  }
}

/// Kept for source compatibility with any code that referenced this duration.
const Duration renderServiceSharedMaxWait = RenderLimits.maxRenderWait;
