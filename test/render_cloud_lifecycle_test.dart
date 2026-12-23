import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:yoked_in/ai/characters/character_model.dart';
import 'package:yoked_in/ai/movies/delivery/movie_delivery.dart';
import 'package:yoked_in/ai/movies/encode/movie_encoder.dart';
import 'package:yoked_in/ai/movies/models/movie_model.dart';
import 'package:yoked_in/ai/movies/models/movie_scene.dart';
import 'package:yoked_in/ai/movies/services/movie_server_export_service.dart';
import 'package:yoked_in/ai/movies/services/render_download.dart';
import 'package:yoked_in/ai/movies/services/render_limits.dart';
import 'package:yoked_in/ai/movies/services/render_save_service.dart';
import 'package:yoked_in/ai/movies/services/render_service_client.dart';
import 'package:yoked_in/ai/movies/services/render_service_config.dart';
import 'package:yoked_in/studio/encode/studio_encoder.dart';
import 'package:yoked_in/studio/media/studio_media_cache.dart';
import 'package:yoked_in/studio/model/studio_project.dart';
import 'package:yoked_in/studio/services/studio_server_export_service.dart';

Uint8List _mp4([int size = 2048]) {
  final bytes = Uint8List(size);
  bytes[0] = 0x00;
  bytes[1] = 0x00;
  bytes[2] = 0x00;
  bytes[3] = 0x18;
  bytes[4] = 0x66;
  bytes[5] = 0x74;
  bytes[6] = 0x79;
  bytes[7] = 0x70;
  bytes[8] = 0x69;
  bytes[9] = 0x73;
  bytes[10] = 0x6f;
  bytes[11] = 0x6d;
  return bytes;
}

MovieModel _movie() => const MovieModel(
      id: 'movie-1',
      ownerUid: 'owner-1',
      title: 'Rooftop',
      description: '',
      idea: '',
      characterIds: [],
      length: MovieLength.standard,
      status: MovieStatus.ready,
      scenes: [
        MovieScene(
          index: 0,
          title: 'Rooftop',
          description: '',
          durationMs: 3000,
        ),
      ],
    );

StudioProject _project() => StudioProject(
      id: 'studio-1',
      name: 'Studio test',
      width: 640,
      height: 360,
      fps: 24,
      tracks: const [
        StudioTrack(
          id: 'text-track',
          kind: StudioTrackKind.text,
          name: 'Text',
          clips: [
            StudioClip(
              id: 'clip-1',
              kind: StudioClipKind.text,
              startMs: 0,
              durationMs: 3000,
            ),
          ],
        ),
      ],
    );

class _FakeMovieDelivery extends MovieDelivery {
  _FakeMovieDelivery({
    this.saved = true,
    this.label = 'Movies · Yoked In',
    this.error = '',
    this.webOpens = true,
  });

  final bool saved;
  final String label;
  final String error;
  final bool webOpens;
  final List<String> savedPaths = [];
  final List<String> openedUrls = [];

  @override
  Future<MovieDeliveryResult> save({
    required String title,
    required String path,
    Uint8List? bytes,
    required bool hasAudio,
  }) async {
    savedPaths.add(path);
    if (!saved) {
      return MovieDeliveryResult(saved: false, label: '', error: error);
    }
    return MovieDeliveryResult(saved: true, label: label);
  }

  @override
  Future<bool> openSignedDownload({
    required String url,
    required String filename,
  }) async {
    openedUrls.add(url);
    return webOpens;
  }
}

class _FakeRenderClient extends RenderServiceClient {
  _FakeRenderClient({
    this.cloud = true,
    this.jobVideoState = 'available',
    this.failDownload = false,
  }) : super(
          baseUrl: 'https://render.example',
          cloudBackend: cloud,
          idTokenProvider: (forceRefresh) async => 'firebase-token',
        );

  final bool cloud;
  final String jobStatus = 'completed';
  String jobVideoState;
  bool failDownload;
  bool failConfirm = false;
  Uint8List? downloadBytes;
  final List<String> confirmCalls = [];
  final List<String> downloadFileCalls = [];
  String? lastManifestJson;

  @override
  bool get isCloudBackend => cloud;

  @override
  Future<Map<String, dynamic>> health() async => {'ffmpeg': 'test'};

  @override
  Future<String> uploadAsset({
    required Uint8List bytes,
    required String filename,
    required String contentType,
  }) async =>
      'asset${filename.hashCode.abs()}';

  @override
  Future<RenderServiceJob> submit(Map<String, dynamic> manifest) async {
    lastManifestJson = jsonEncode(manifest);
    return RenderServiceJob(
      id: 'job-1',
      status: jobStatus,
      phase: jobStatus,
      progress: jobStatus == 'completed' ? 100 : 0,
      title: 'Test',
      width: 640,
      height: 360,
      fps: 24,
      durationMs: 3000,
      framesDone: 72,
      totalFrames: 72,
      sizeBytes: 2048,
      hasAudio: false,
      fileUrl: jobStatus == 'completed' ? '/v1/renders/job-1/file' : '',
      videoState: jobVideoState,
      expiresAt: DateTime.now().millisecondsSinceEpoch + 7200000,
    );
  }

  @override
  Future<RenderServiceJob> job(String id) async => submit({});

  @override
  Future<RenderServiceJob> cancel(String id) async => RenderServiceJob(
      id: id, status: 'cancelled', phase: 'cancelled', progress: 0);

  @override
  Future<DownloadedRender> downloadToFile(
    String jobId,
    String path, {
    void Function(int received, int? total)? onProgress,
    bool Function()? isCancelled,
  }) async {
    downloadFileCalls.add(path);
    if (failDownload) {
      throw const RenderDownloadException('network interrupted');
    }
    if (isCancelled?.call() ?? false) {
      throw const RenderDownloadCancelled();
    }
    final file = io.File(path);
    await file.parent.create(recursive: true);
    final bytes = downloadBytes ?? _mp4();
    await file.writeAsBytes(bytes, flush: true);
    onProgress?.call(bytes.length, bytes.length);
    return DownloadedRender(path: path, bytes: bytes.length);
  }

  @override
  Future<Uint8List> download(String jobId) async {
    if (failDownload) {
      throw const RenderServiceException('download failed');
    }
    return downloadBytes ?? _mp4();
  }

  @override
  Future<RenderDownloadLink> requestDownloadUrl(String jobId) async {
    return const RenderDownloadLink(
      url: 'https://render.example/v1/renders/job-1/file?downloadToken=signed',
      filename: 'Rooftop.mp4',
      expiresInSeconds: 300,
    );
  }

  @override
  Future<Map<String, dynamic>> confirmSaved(String jobId) async {
    confirmCalls.add(jobId);
    if (failConfirm) {
      throw const RenderServiceException('cloud delete failed');
    }
    return {'saved': true, 'deleted': true};
  }

  @override
  void close() {}
}

/// Minimal streaming HTTP client used to check real header and stream behaviour.
class _RecordingHttpClient extends http.BaseClient {
  _RecordingHttpClient(this.handler);

  final Future<http.StreamedResponse> Function(http.BaseRequest request)
      handler;
  final List<http.BaseRequest> requests = [];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    requests.add(request);
    return handler(request);
  }
}

http.StreamedResponse _jsonResponse(
  Map<String, dynamic> body, {
  int status = 200,
}) {
  final bytes = utf8.encode(jsonEncode(body));
  return http.StreamedResponse(
    Stream.value(bytes),
    status,
    headers: {'content-type': 'application/json'},
    contentLength: bytes.length,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');
  late io.Directory tempRoot;

  setUp(() async {
    debugDefaultTargetPlatformOverride = null;
    tempRoot = await io.Directory.systemTemp.createTemp('render_paths_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, (call) async {
      return tempRoot.path;
    });
  });

  tearDown(() async {
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, null);
    if (await tempRoot.exists()) await tempRoot.delete(recursive: true);
  });

  test('shared limits align renderer, manifests and both editors', () {
    expect(RenderLimits.maxRenderDurationMs, 30 * 60 * 1000);
    expect(RenderLimits.maxRenderSeconds, 1800);
    expect(MovieServerExportService.maxWait, RenderLimits.maxRenderWait);
    expect(StudioServerExportService.maxWait, RenderLimits.maxRenderWait);
    expect(RenderLimits.maxRenderWait, const Duration(minutes: 35));
    expect(RenderLimits.cloudRetention, const Duration(hours: 2));
  });

  test('local Docker remains the default config and sends owner/static headers',
      () async {
    expect(RenderServiceConfig.compileTimeBackend, RenderBackend.local);
    expect(RenderServiceConfig.defaults.isCloud, isFalse);
    final client = _RecordingHttpClient((request) async {
      expect(request.headers['X-Render-Owner'], 'owner-1');
      expect(request.headers['Authorization'], 'Bearer local-token');
      return _jsonResponse({'status': 'ok', 'ffmpeg': 'ffmpeg test'});
    });
    final render = RenderServiceClient(
      baseUrl: 'http://127.0.0.1:8080',
      apiToken: 'local-token',
      ownerUid: 'owner-1',
      httpClient: client,
    );
    expect(render.isCloudBackend, isFalse);
    final health = await render.health();
    expect(health['status'], 'ok');
    expect(client.requests.single.url.path, '/health');
    expect(
      () => render.confirmSaved('job-1'),
      throwsA(isA<RenderServiceException>()),
    );
    render.close();
  });

  test(
      'cloud client sends Firebase Bearer token, no owner header, refreshes on 401',
      () async {
    final refreshed = <bool>[];
    var calls = 0;
    final httpClient = _RecordingHttpClient((request) async {
      calls += 1;
      expect(request.headers.containsKey('X-Render-Owner'), isFalse);
      expect(request.headers['Authorization'], 'Bearer token-$calls');
      if (calls == 1) {
        return _jsonResponse({'detail': 'token expired'}, status: 401);
      }
      return _jsonResponse({'status': 'ok', 'ffmpeg': 'cloud'});
    });
    final client = RenderServiceClient(
      baseUrl: 'https://render.example',
      cloudBackend: true,
      idTokenProvider: (forceRefresh) async {
        refreshed.add(forceRefresh);
        return calls == 0 ? 'token-1' : 'token-2';
      },
      httpClient: httpClient,
    );
    final health = await client.health();
    expect(health['status'], 'ok');
    expect(refreshed, [false, true]);
    expect(calls, 2);
    client.close();
  });

  test(
      'cloud client signs uploads/renders/download-url/confirm with Firebase token',
      () async {
    final httpClient = _RecordingHttpClient((request) async {
      expect(request.headers['Authorization'], 'Bearer id-token');
      expect(request.headers.containsKey('X-Render-Owner'), isFalse);
      final path = request.url.path;
      if (path == '/v1/renders') {
        return _jsonResponse({
          'id': 'job-1',
          'status': 'queued',
          'phase': 'queued',
          'progress': 0,
        }, status: 202);
      }
      if (path == '/v1/renders/job-1/download-url') {
        return _jsonResponse({
          'url': 'https://render.example/v1/renders/job-1/file?downloadToken=t',
          'filename': 'Rooftop.mp4',
          'expiresAt': 1800000000000,
          'expiresInSeconds': 300,
        });
      }
      if (path == '/v1/renders/job-1/confirm-save') {
        return _jsonResponse({'saved': true, 'deleted': true});
      }
      if (path == '/v1/assets') {
        return _jsonResponse({
          'assetId': 'asset12345678',
          'extension': '.png',
          'bytes': 10,
        }, status: 201);
      }
      return _jsonResponse({'detail': 'not found'}, status: 404);
    });
    final client = RenderServiceClient(
      baseUrl: 'https://render.example',
      cloudBackend: true,
      idTokenProvider: (_) async => 'id-token',
      httpClient: httpClient,
    );
    final assetId = await client.uploadAsset(
      bytes: _mp4(),
      filename: 'scene.png',
      contentType: 'image/png',
    );
    expect(assetId, 'asset12345678');
    final job = await client.submit({'schemaVersion': 1});
    expect(job.id, 'job-1');
    final link = await client.requestDownloadUrl(job.id);
    expect(link.expiresInSeconds, 300);
    expect(link.url, contains('downloadToken='));
    final confirmed = await client.confirmSaved(job.id);
    expect(confirmed['deleted'], true);
    expect(
      httpClient.requests.map((request) => request.url.path).toList(),
      [
        '/v1/assets',
        '/v1/renders',
        '/v1/renders/job-1/download-url',
        '/v1/renders/job-1/confirm-save',
      ],
    );
    client.close();
  });

  test(
      'Storyteller export still works: Android save success confirms cloud deletion',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final work = await io.Directory.systemTemp.createTemp('render_android_');
    final delivery = _FakeMovieDelivery(label: 'Movies · Yoked In');
    final client = _FakeRenderClient();
    final service = MovieServerExportService(
      client: client,
      saveService: RenderSaveService(delivery: delivery),
    );
    final outcome = await service.export(
      movie: _movie(),
      characters: const <String, AiCharacter>{},
      profile: MovieRenderProfile.batterySaver,
      audioWavPath: '',
      hasSpeech: false,
    );
    expect(outcome.saved, isTrue);
    expect(outcome.savedTo, 'Movies · Yoked In');
    expect(outcome.cloudDeleted, isTrue);
    expect(client.confirmCalls, ['job-1']);
    expect(delivery.savedPaths, hasLength(1));
    expect(await io.File(delivery.savedPaths.single).exists(), isFalse);
    expect(client.lastManifestJson, contains('"schemaVersion":1'));
    await work.delete(recursive: true);
  });

  test('Android save failure does not confirm or delete the cloud copy',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final delivery = _FakeMovieDelivery(
      saved: false,
      error: 'The movie could not be saved to this device.',
    );
    final client = _FakeRenderClient();
    final service = MovieServerExportService(
      client: client,
      saveService: RenderSaveService(delivery: delivery),
    );
    final outcome = await service.export(
      movie: _movie(),
      characters: const <String, AiCharacter>{},
      profile: MovieRenderProfile.batterySaver,
      audioWavPath: '',
      hasSpeech: false,
    );
    expect(outcome.saved, isFalse);
    expect(outcome.deliveryError, contains('could not be saved'));
    expect(client.confirmCalls, isEmpty);
    // The temp file is kept so "Try saving again" works without re-downloading.
    expect(delivery.savedPaths, hasLength(1));
    expect(await io.File(delivery.savedPaths.single).exists(), isTrue);
    await io.File(delivery.savedPaths.single).delete();
  });

  test('iOS save success confirms cloud deletion', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final delivery = _FakeMovieDelivery(label: 'Photos · Yoked In');
    final client = _FakeRenderClient();
    final service = MovieServerExportService(
      client: client,
      saveService: RenderSaveService(delivery: delivery),
    );
    final outcome = await service.export(
      movie: _movie(),
      characters: const <String, AiCharacter>{},
      profile: MovieRenderProfile.batterySaver,
      audioWavPath: '',
      hasSpeech: false,
    );
    expect(outcome.saved, isTrue);
    expect(outcome.savedTo, 'Photos · Yoked In');
    expect(client.confirmCalls, ['job-1']);
  });

  test('iOS save failure does not trigger deletion and keeps cloud video',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final delivery = _FakeMovieDelivery(
      saved: false,
      error: 'Save to Photos failed.',
    );
    final client = _FakeRenderClient();
    final service = MovieServerExportService(
      client: client,
      saveService: RenderSaveService(delivery: delivery),
    );
    final outcome = await service.export(
      movie: _movie(),
      characters: const <String, AiCharacter>{},
      profile: MovieRenderProfile.batterySaver,
      audioWavPath: '',
      hasSpeech: false,
    );
    expect(outcome.saved, isFalse);
    expect(client.confirmCalls, isEmpty);
    await io.File(delivery.savedPaths.single).delete();
  });

  test('failed download does not confirm or delete the cloud copy', () async {
    final delivery = _FakeMovieDelivery();
    final client = _FakeRenderClient(failDownload: true);
    final service = MovieServerExportService(
      client: client,
      saveService: RenderSaveService(delivery: delivery),
    );
    await expectLater(
      service.export(
        movie: _movie(),
        characters: const <String, AiCharacter>{},
        profile: MovieRenderProfile.batterySaver,
        audioWavPath: '',
        hasSpeech: false,
      ),
      throwsA(
        isA<MovieEncodeException>().having(
          (error) => error.message,
          'message',
          allOf(contains('network interrupted'), contains('still available')),
        ),
      ),
    );
    expect(client.confirmCalls, isEmpty);
    expect(delivery.savedPaths, isEmpty);
  });

  test('Creator Editor export still works and confirms after save', () async {
    final delivery = _FakeMovieDelivery(label: 'Saved file');
    final client = _FakeRenderClient();
    final service = StudioServerExportService(
      client: client,
      media: StudioMediaCache(),
      saveService: RenderSaveService(delivery: delivery),
    );
    final outcome = await service.export(project: _project());
    expect(outcome.saved, isTrue);
    expect(outcome.savedTo, 'Saved file');
    expect(outcome.cloudDeleted, isTrue);
    expect(client.confirmCalls, ['job-1']);
    expect(client.lastManifestJson, contains('"kind":"studio"'));
  });

  test('Creator Editor failed save keeps the cloud copy and allows retry',
      () async {
    final delivery = _FakeMovieDelivery(
      saved: false,
      error: 'Could not write to gallery.',
    );
    final client = _FakeRenderClient();
    final service = StudioServerExportService(
      client: client,
      media: StudioMediaCache(),
      saveService: RenderSaveService(delivery: delivery),
    );
    final outcome = await service.export(project: _project());
    expect(outcome.saved, isFalse);
    expect(outcome.deliveryError, contains('Could not write'));
    expect(client.confirmCalls, isEmpty);
    expect(outcome.result.path, isNotEmpty);
    await io.File(outcome.result.path).delete();
  });

  test('local Docker fallback export works without cloud confirmation',
      () async {
    final delivery = _FakeMovieDelivery(label: 'Movies · Yoked In');
    final client = _FakeRenderClient(cloud: false);
    final service = MovieServerExportService(
      client: client,
      saveService: RenderSaveService(delivery: delivery),
    );
    final outcome = await service.export(
      movie: _movie(),
      characters: const <String, AiCharacter>{},
      profile: MovieRenderProfile.batterySaver,
      audioWavPath: '',
      hasSpeech: false,
    );
    expect(outcome.saved, isTrue);
    expect(client.confirmCalls, isEmpty);
  });

  test('Web cloud download starts signed URL, waits for explicit confirmation',
      () async {
    final delivery = _FakeMovieDelivery();
    final client = _FakeRenderClient();
    final save = RenderSaveService(delivery: delivery);
    final outcome = await save.startWebCloudDownload(
      client: client,
      jobId: 'job-1',
      title: 'Rooftop',
    );
    expect(delivery.openedUrls, [
      'https://render.example/v1/renders/job-1/file?downloadToken=signed',
    ]);
    expect(outcome.awaitingWebConfirmation, isTrue);
    expect(outcome.saved, isFalse);
    expect(outcome.confirmationJobId, 'job-1');
    expect(outcome.confirmationMessage, contains('browser'));
    expect(outcome.confirmationMessage, contains('I\'ve saved my video'));
    // Opening the URL alone must never call confirm-save.
    expect(client.confirmCalls, isEmpty);

    // Only the explicit user action confirms and deletes the cloud copy.
    await client.confirmSaved(outcome.confirmationJobId);
    expect(client.confirmCalls, ['job-1']);
  });

  test('Web download blocked by browser and missing confirmation never delete',
      () async {
    final blockedDelivery = _FakeMovieDelivery(webOpens: false);
    final client = _FakeRenderClient();
    final save = RenderSaveService(delivery: blockedDelivery);
    await expectLater(
      save.startWebCloudDownload(client: client, jobId: 'job-1', title: 'T'),
      throwsA(isA<RenderSaveException>()),
    );
    expect(client.confirmCalls, isEmpty);

    // A started download where the user never confirms has no app-side delete.
    final pendingDelivery = _FakeMovieDelivery();
    final pending = await RenderSaveService(delivery: pendingDelivery)
        .startWebCloudDownload(client: client, jobId: 'job-1', title: 'T');
    expect(pending.awaitingWebConfirmation, isTrue);
    expect(client.confirmCalls, isEmpty);
  });

  test('expired cloud video shows a clear message instead of downloading',
      () async {
    final delivery = _FakeMovieDelivery();
    final client = _FakeRenderClient(jobVideoState: 'expired');
    final service = MovieServerExportService(
      client: client,
      saveService: RenderSaveService(delivery: delivery),
    );
    await expectLater(
      service.export(
        movie: _movie(),
        characters: const <String, AiCharacter>{},
        profile: MovieRenderProfile.batterySaver,
        audioWavPath: '',
        hasSpeech: false,
      ),
      throwsA(
        isA<MovieEncodeException>().having(
          (error) => error.message,
          'message',
          allOf(contains('expired'), contains('two hours')),
        ),
      ),
    );
    expect(client.downloadFileCalls, isEmpty);
    expect(client.confirmCalls, isEmpty);

    final studioClient = _FakeRenderClient(jobVideoState: 'expired');
    final studio = StudioServerExportService(
      client: studioClient,
      media: StudioMediaCache(),
      saveService: RenderSaveService(delivery: delivery),
    );
    await expectLater(
      studio.export(project: _project()),
      throwsA(
        isA<StudioEncodeException>().having(
          (error) => error.message,
          'message',
          allOf(contains('expired'), contains('two hours')),
        ),
      ),
    );
    expect(studioClient.confirmCalls, isEmpty);
  });

  test('large MP4 streams to disk above 64 MB without an in-memory cap',
      () async {
    final dir = await io.Directory.systemTemp.createTemp('render_large_');
    final path = '${dir.path}/large.mp4';
    const header = 2048;
    const chunk = 1024 * 1024;
    const chunks = 66; // 66 MiB + header, above the old 64 MB limit
    final expected = header + chunks * chunk;
    final first = Uint8List(header);
    first.setRange(0, 12, _mp4(12));
    final zeroChunk = Uint8List(chunk);
    var sent = 0;
    Stream<List<int>> body() async* {
      yield first;
      sent += header;
      for (var i = 0; i < chunks; i += 1) {
        yield zeroChunk;
        sent += chunk;
      }
    }

    final httpClient = _RecordingHttpClient((request) async {
      expect(request.headers['Authorization'], 'Bearer id-token');
      return http.StreamedResponse(
        body(),
        200,
        headers: {
          'content-type': 'video/mp4',
          'content-disposition': 'attachment; filename="large.mp4"',
        },
        contentLength: expected,
      );
    });
    final client = RenderServiceClient(
      baseUrl: 'https://render.example',
      cloudBackend: true,
      idTokenProvider: (_) async => 'id-token',
      httpClient: httpClient,
    );
    final progress = <int>[];
    final downloaded = await client.downloadToFile(
      'job-large',
      path,
      onProgress: (received, total) => progress.add(received),
    );
    expect(downloaded.bytes, expected);
    expect(downloaded.bytes, greaterThan(64 * 1024 * 1024));
    expect(sent, expected);
    expect(await io.File(path).length(), expected);
    expect(progress.last, expected);
    await dir.delete(recursive: true);
  });

  test(
      'cancelled streaming download removes the partial file and keeps cloud copy',
      () async {
    final dir = await io.Directory.systemTemp.createTemp('render_cancel_');
    final path = '${dir.path}/cancelled.mp4';
    var released = 0;
    final header = _mp4(2048);
    final chunk = Uint8List(1024 * 1024);
    Stream<List<int>> body() async* {
      yield header;
      yield chunk;
      released += 1;
      yield chunk;
    }

    final httpClient = _RecordingHttpClient((_) async {
      return http.StreamedResponse(
        body(),
        200,
        headers: {'content-type': 'video/mp4'},
        contentLength: header.length + chunk.length * 2,
      );
    });
    final client = RenderServiceClient(
      baseUrl: 'https://render.example',
      cloudBackend: true,
      idTokenProvider: (_) async => 'id-token',
      httpClient: httpClient,
    );
    await expectLater(
      client.downloadToFile(
        'job-cancel',
        path,
        isCancelled: () => released >= 1,
      ),
      throwsA(isA<RenderDownloadCancelled>()),
    );
    expect(await io.File(path).exists(), isFalse);
    await dir.delete(recursive: true);
  });

  test('save retry after failure confirms only after the save succeeds',
      () async {
    final dir = await io.Directory.systemTemp.createTemp('render_retry_');
    final path = '${dir.path}/retry.mp4';
    await io.File(path).writeAsBytes(_mp4());
    final client = _RecordingHttpClient((request) async {
      if (request.url.path == '/v1/renders/job-1/confirm-save') {
        return _jsonResponse({'saved': true, 'deleted': true});
      }
      return _jsonResponse({'detail': 'not found'}, status: 404);
    });
    final render = RenderServiceClient(
      baseUrl: 'https://render.example',
      cloudBackend: true,
      idTokenProvider: (_) async => 'id-token',
      httpClient: client,
    );
    final save = RenderSaveService(delivery: _FakeMovieDelivery());
    final confirmed = await save.confirmAfterLocalSave(
      client: render,
      jobId: 'job-1',
      title: 'Test',
      savedTo: 'Movies · Yoked In',
      path: path,
      sizeBytes: 2048,
    );
    expect(confirmed.saved, isTrue);
    expect(confirmed.cloudDeleted, isTrue);
    expect(client.requests.single.url.path, '/v1/renders/job-1/confirm-save');
    expect(await io.File(path).exists(), isFalse);
    render.close();
    await dir.delete(recursive: true);
  });

  test('Movie server export uses shared 35-minute wait and 30-minute limit',
      () {
    expect(MovieServerExportService.maxWait.inMinutes, 35);
    expect(StudioServerExportService.maxWait.inMinutes, 35);
    expect(RenderLimits.maxRenderDurationMs, 30 * 60 * 1000);
  });
}
