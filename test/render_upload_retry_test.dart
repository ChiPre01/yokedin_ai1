import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:yoked_in/ai/movies/delivery/movie_delivery.dart';
import 'package:yoked_in/ai/movies/encode/movie_encoder.dart';
import 'package:yoked_in/ai/movies/models/movie_model.dart';
import 'package:yoked_in/ai/movies/models/movie_scene.dart';
import 'package:yoked_in/ai/movies/services/movie_server_export_service.dart';
import 'package:yoked_in/ai/movies/services/render_save_service.dart';
import 'package:yoked_in/ai/movies/services/render_service_client.dart';
import 'package:yoked_in/ai/movies/voice/wav_audio.dart';
import 'package:yoked_in/studio/encode/studio_encoder.dart';
import 'package:yoked_in/studio/media/studio_media_cache.dart';
import 'package:yoked_in/studio/model/studio_asset.dart';
import 'package:yoked_in/studio/model/studio_project.dart';
import 'package:yoked_in/studio/services/studio_server_export_service.dart';

Uint8List _pngBytes() => Uint8List.fromList([
      0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x00, 0x00, 0x00, 0x0d,
      0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
    ]);

Uint8List _wavBytes() => WavAudio.encode(
      sampleRate: 8000,
      channels: 1,
      samples: Int16List.fromList(List<int>.filled(24000, 12000)),
    );

http.StreamedResponse _response(
  Map<String, dynamic> body, {
  int status = 200,
  Map<String, String> headers = const {},
}) {
  final bytes = utf8.encode(jsonEncode(body));
  return http.StreamedResponse(
    Stream.value(bytes),
    status,
    headers: {'content-type': 'application/json', ...headers},
    contentLength: bytes.length,
  );
}

http.StreamedResponse _mp4Response() {
  final bytes = Uint8List(1024);
  bytes.setAll(0, [
    0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70,
    0x69, 0x73, 0x6f, 0x6d, 0x00, 0x00, 0x02, 0x00,
  ]);
  return http.StreamedResponse(
    Stream.value(bytes),
    200,
    headers: {'content-type': 'video/mp4'},
    contentLength: bytes.length,
  );
}

class _RecordingHttpClient extends http.BaseClient {
  _RecordingHttpClient(this.handler);

  final Future<http.StreamedResponse> Function(http.BaseRequest request) handler;
  final List<http.BaseRequest> requests = [];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests.add(request);
    return handler(request);
  }
}

/// A test client whose 429 waits are recorded instead of slept through.
class _TestClient {
  _TestClient(
    Future<http.StreamedResponse> Function(http.BaseRequest request) handler, {
    this.forceRefreshTokens = false,
  })  : httpClient = _RecordingHttpClient(handler),
        delays = <Duration>[],
        elapsed = Duration.zero,
        refreshed = <bool>[] {
    client = RenderServiceClient(
      baseUrl: 'https://render.example',
      cloudBackend: true,
      idTokenProvider: (forceRefresh) async {
        refreshed.add(forceRefresh);
        if (forceRefreshTokens) {
          return forceRefresh ? 'token-refreshed' : 'token-initial';
        }
        return 'token-initial';
      },
      httpClient: httpClient,
      retrySleep: (delay) async {
        delays.add(delay);
        elapsed += delay;
      },
      retryElapsed: () => elapsed,
    );
  }

  final _RecordingHttpClient httpClient;
  final bool forceRefreshTokens;
  late final RenderServiceClient client;
  final List<Duration> delays;
  Duration elapsed;
  final List<bool> refreshed;
}

class _FakeMovieDelivery extends MovieDelivery {
  @override
  Future<MovieDeliveryResult> save({
    required String title,
    required String path,
    Uint8List? bytes,
    required bool hasAudio,
  }) async =>
      const MovieDeliveryResult(saved: true, label: 'Movies');
}

MovieModel _movieWithScenes(int count) => MovieModel(
      id: 'movie-1',
      ownerUid: 'owner-1',
      title: 'Long movie',
      description: '',
      idea: '',
      characterIds: const [],
      length: MovieLength.standard,
      status: MovieStatus.ready,
      scenes: [
        for (var index = 0; index < count; index += 1)
          MovieScene(
            index: index,
            title: 'Scene $index',
            description: '',
            durationMs: 2500,
            imageUrl: 'https://media.example.com/scene$index.png',
          ),
      ],
    );

StudioProject _studioProject() => StudioProject(
      id: 'studio-1',
      name: 'Storyteller burst',
      width: 640,
      height: 360,
      fps: 24,
      assets: const [
        StudioAsset(
          id: 'image-1',
          path: '/fake/image-1.png',
          kind: StudioAssetKind.image,
          name: 'image-1.png',
        ),
        StudioAsset(
          id: 'audio-1',
          path: '/fake/audio-1.wav',
          kind: StudioAssetKind.audio,
          name: 'audio-1.wav',
          hasAudio: true,
        ),
      ],
      tracks: const [
        StudioTrack(
          id: 'visual-track',
          kind: StudioTrackKind.text,
          name: 'Visuals',
          clips: [
            StudioClip(
              id: 'clip-1',
              kind: StudioClipKind.text,
              assetId: 'image-1',
              startMs: 0,
              durationMs: 3000,
            ),
          ],
        ),
        StudioTrack(
          id: 'audio-track',
          kind: StudioTrackKind.audio,
          name: 'Audio',
          clips: [
            StudioClip(
              id: 'audio-clip-1',
              kind: StudioClipKind.audio,
              assetId: 'audio-1',
              startMs: 0,
              durationMs: 3000,
            ),
          ],
        ),
      ],
    );

class _FakeStudioMedia extends StudioMediaCache {
  @override
  Future<Uint8List?> bytes(String path) async => _pngBytes();

  @override
  Future<WavAudio?> pcm(StudioAsset asset) async => WavAudio(
        sampleRate: 8000,
        channels: 1,
        samples: Int16List.fromList(List<int>.filled(24000, 12000)),
      );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');
  late io.Directory tempRoot;

  setUp(() async {
    debugDefaultTargetPlatformOverride = null;
    tempRoot = await io.Directory.systemTemp.createTemp('upload_retry_');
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

  test('429 with Retry-After waits exactly the requested delay and succeeds',
      () async {
    var calls = 0;
    final harness = _TestClient((request) async {
      calls += 1;
      if (calls == 1) {
        return _response(
          {'detail': 'Too many requests. Try again shortly.', 'code': 'RATE_LIMITED'},
          status: 429,
          headers: {'retry-after': '2'},
        );
      }
      return _response({'assetId': 'asset00000001'}, status: 201);
    });

    final assetId = await harness.client.uploadAsset(
      bytes: _pngBytes(),
      filename: 'scene0.jpg',
      contentType: 'image/jpeg',
    );
    expect(assetId, 'asset00000001');
    expect(calls, 2);
    expect(harness.delays, [const Duration(seconds: 2)]);
    expect(harness.httpClient.requests.every((r) => r.url.path == '/v1/assets'),
        isTrue);
    expect(harness.httpClient.requests
        .every((r) => r.headers['Authorization'] == 'Bearer token-initial'), isTrue);
  });

  test('429 with HTTP-date Retry-After waits the remaining time', () async {
    var calls = 0;
    final until = DateTime.now().toUtc().add(const Duration(seconds: 3));
    final httpDate =
        ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'][until.month - 1];
    final formatted = '$httpDate, ${until.day.toString().padLeft(2, '0')} '
        '${until.year} ${until.hour.toString().padLeft(2, '0')}:'
        '${until.minute.toString().padLeft(2, '0')}:'
        '${until.second.toString().padLeft(2, '0')} GMT';
    final harness = _TestClient((request) async {
      calls += 1;
      if (calls == 1) {
        return _response({'code': 'RATE_LIMITED'}, status: 429,
            headers: {'retry-after': formatted});
      }
      return _response({'assetId': 'asset00000005'}, status: 201);
    });
    expect(
      await harness.client.uploadAsset(
        bytes: _pngBytes(),
        filename: 'scene.png',
        contentType: 'image/png',
      ),
      'asset00000005',
    );
    expect(calls, 2);
    expect(harness.delays, hasLength(1));
    expect(harness.delays.single.inSeconds, inInclusiveRange(1, 3));
  });

  test('429 without Retry-After uses bounded exponential backoff with jitter',
      () async {
    var calls = 0;
    final harness = _TestClient((request) async {
      calls += 1;
      if (calls <= 2) {
        return _response({'code': 'RATE_LIMITED'}, status: 429);
      }
      return _response({'assetId': 'asset00000002'}, status: 201);
    });

    final assetId = await harness.client.uploadAsset(
      bytes: _wavBytes(),
      filename: 'dialogue.wav',
      contentType: 'audio/wav',
    );
    expect(assetId, 'asset00000002');
    expect(calls, 3);
    expect(harness.delays, hasLength(2));
    // First delay is 1s + up to 25% jitter, second is 2s + up to 25% jitter.
    expect(harness.delays[0].inMilliseconds, inInclusiveRange(1000, 1250));
    expect(harness.delays[1].inMilliseconds, inInclusiveRange(2000, 2500));
    expect(harness.delays[1], greaterThan(harness.delays[0]));
  });

  test('429 retries are capped by count and total retry duration', () async {
    var calls = 0;
    final countHarness = _TestClient((request) async {
      calls += 1;
      return _response({'code': 'RATE_LIMITED'}, status: 429);
    });
    await expectLater(
      countHarness.client.uploadAsset(
        bytes: _pngBytes(),
        filename: 'a.png',
        contentType: 'image/png',
      ),
      throwsA(
        isA<RenderServiceException>()
            .having((e) => e.statusCode, 'statusCode', 429)
            .having((e) => e.message, 'message', contains('busy')),
      ),
    );
    expect(calls, 9); // 1 initial + 8 retries
    expect(countHarness.delays, hasLength(8));
    expect(countHarness.delays.last.inMilliseconds, lessThanOrEqualTo(25000));

    var durationCalls = 0;
    final durationHarness = _TestClient((request) async {
      durationCalls += 1;
      return _response({'code': 'RATE_LIMITED'}, status: 429,
          headers: {'retry-after': '60'});
    });
    await expectLater(
      durationHarness.client.uploadAsset(
        bytes: _pngBytes(),
        filename: 'b.png',
        contentType: 'image/png',
      ),
      throwsA(
        isA<RenderServiceException>()
            .having((e) => e.statusCode, 'statusCode', 429)
            .having((e) => e.message, 'message', contains('60 seconds')),
      ),
    );
    expect(durationCalls, 3); // 60s + 60s = 120s; a third wait would exceed cap
    expect(durationHarness.delays, [
      const Duration(seconds: 60),
      const Duration(seconds: 60),
    ]);
  });

  test('permanent 400/401/403 errors are not retried; 401 still refreshes once',
      () async {
    for (final status in [400, 403]) {
      var calls = 0;
      final harness = _TestClient((request) async {
        calls += 1;
        return _response({'detail': 'Permanent failure'}, status: status);
      });
      await expectLater(
        harness.client.uploadAsset(
          bytes: _pngBytes(),
          filename: 'bad.png',
          contentType: 'image/png',
        ),
        throwsA(
          isA<RenderServiceException>()
              .having((e) => e.statusCode, 'statusCode', status)
              .having((e) => e.message, 'message', contains('Permanent failure')),
        ),
      );
      expect(calls, 1, reason: '$status must not be retried');
      expect(harness.delays, isEmpty);
    }

    var calls = 0;
    final harness = _TestClient(
      (request) async {
        calls += 1;
        expect(request.headers['Authorization'],
            calls == 1 ? 'Bearer token-initial' : 'Bearer token-refreshed');
        if (calls == 1) {
          return _response(
              {'detail': 'the Firebase token was rejected'}, status: 401);
        }
        return _response({'assetId': 'asset00000003'}, status: 201);
      },
      forceRefreshTokens: true,
    );
    expect(
      await harness.client.uploadAsset(
        bytes: _pngBytes(),
        filename: 'scene.png',
        contentType: 'image/png',
      ),
      'asset00000003',
    );
    expect(harness.refreshed, [false, true]);
    expect(calls, 2);
    expect(harness.delays, isEmpty);
  });

  test('token refresh interacts safely with 429 retry', () async {
    var calls = 0;
    final harness = _TestClient(
      (request) async {
        calls += 1;
        if (calls == 1) {
          expect(request.headers['Authorization'], 'Bearer token-initial');
          return _response({'code': 'RATE_LIMITED'}, status: 429,
              headers: {'retry-after': '1'});
        }
        if (calls == 2) {
          expect(request.headers['Authorization'], 'Bearer token-initial');
          return _response(
              {'detail': 'the Firebase token was rejected'}, status: 401);
        }
        expect(request.headers['Authorization'], 'Bearer token-refreshed');
        return _response({'assetId': 'asset00000004'}, status: 201);
      },
      forceRefreshTokens: true,
    );
    expect(
      await harness.client.uploadAsset(
        bytes: _pngBytes(),
        filename: 'scene.png',
        contentType: 'image/png',
      ),
      'asset00000004',
    );
    expect(calls, 3);
    expect(harness.refreshed, [false, true]);
    expect(harness.delays, [const Duration(seconds: 1)]);
  });

  test('duplicate or ambiguous upload responses never cause a blind retry',
      () async {
    var calls = 0;
    final ambiguous = _TestClient((request) async {
      calls += 1;
      // Server already stored the asset, but the response was lost.
      if (calls == 1) throw TimeoutException('lost response');
      return _response({'assetId': 'asset-DUPLICATE'}, status: 201);
    });
    await expectLater(
      ambiguous.client.uploadAsset(
        bytes: _pngBytes(),
        filename: 'scene.png',
        contentType: 'image/png',
      ),
      throwsA(
        isA<RenderServiceException>().having(
          (e) => e.message,
          'message',
          contains('did not answer'),
        ),
      ),
    );
    expect(calls, 1,
        reason: 'ambiguous timeouts must not create duplicate assets');
    expect(ambiguous.delays, isEmpty);

    var missingIdCalls = 0;
    final missingId = _TestClient((request) async {
      missingIdCalls += 1;
      return _response({'bytes': 10}, status: 201);
    });
    await expectLater(
      missingId.client.uploadAsset(
        bytes: _pngBytes(),
        filename: 'scene.png',
        contentType: 'image/png',
      ),
      throwsA(isA<RenderServiceException>()),
    );
    expect(missingIdCalls, 1);
  });

  test('Movie Studio 48-scene burst retries 429s and submits a complete manifest',
      () async {
    final wav = _wavBytes();
    var uploadCalls = 0;
    var submittedManifest = '';
    final harness = _TestClient((request) async {
      final path = request.url.path;
      if (path == '/health') {
        return _response({'ffmpeg': 'test', 'status': 'ok'});
      }
      if (path == '/v1/assets') {
        uploadCalls += 1;
        // Simulate hitting the per-user upload burst after a few files.
        if (uploadCalls % 10 == 0) {
          return _response({'code': 'RATE_LIMITED'}, status: 429,
              headers: {'retry-after': '1'});
        }
        return _response(
            {'assetId': 'asset${uploadCalls.toString().padLeft(8, '0')}'},
            status: 201);
      }
      if (path == '/v1/renders' && request.method == 'POST') {
        submittedManifest = (request as http.Request).body;
        return _response({
          'id': 'job-1',
          'status': 'completed',
          'progress': 100,
          'fileUrl': '/v1/renders/job-1/file',
        }, status: 202);
      }
      if (path == '/v1/renders/job-1/file') return _mp4Response();
      if (path == '/v1/renders/job-1/confirm-save') {
        return _response({'saved': true, 'deleted': true});
      }
      return _response({'detail': 'unexpected $path'}, status: 404);
    });
    final wavPath = '${tempRoot.path}/dialogue.wav';
    await io.File(wavPath).writeAsBytes(wav);

    final service = MovieServerExportService(
      client: harness.client,
      delivery: _FakeMovieDelivery(),
      mediaDownloader: (_) async => _pngBytes(),
    );
    await service.export(
      movie: _movieWithScenes(48),
      characters: const {},
      profile: MovieRenderProfile.batterySaver,
      audioWavPath: wavPath,
      hasSpeech: true,
    );

    // 48 scene images + 1 dialogue WAV, plus 5 rate-limit retries.
    expect(uploadCalls, 54);
    expect(harness.delays, hasLength(5));
    final manifest = jsonDecode(submittedManifest) as Map<String, dynamic>;
    final scenes = manifest['scenes'] as List;
    expect(scenes, hasLength(48));
    for (final scene in scenes) {
      expect((scene as Map)['imageAssetId'], isNotEmpty);
      expect(scene['imageUrl'], isEmpty);
    }
    expect((manifest['audio'] as Map)['dialogueAssetId'], isNotEmpty);
  });

  test('one failed Movie Studio upload never submits a broken manifest',
      () async {
    var uploadCalls = 0;
    var submitted = false;
    final harness = _TestClient((request) async {
      if (request.url.path == '/health') {
        return _response({'ffmpeg': 'test'});
      }
      if (request.url.path == '/v1/assets') {
        uploadCalls += 1;
        return _response({'detail': 'Bad request'}, status: 400);
      }
      if (request.url.path == '/v1/renders') submitted = true;
      return _response({'detail': 'not found'}, status: 404);
    });
    final service = MovieServerExportService(
      client: harness.client,
      delivery: _FakeMovieDelivery(),
      mediaDownloader: (_) async => _pngBytes(),
    );
    await expectLater(
      service.export(
        movie: _movieWithScenes(3),
        characters: const {},
        profile: MovieRenderProfile.batterySaver,
        audioWavPath: '',
        hasSpeech: false,
      ),
      throwsA(
        isA<MovieEncodeException>().having(
          (e) => e.message,
          'message',
          contains('could not be uploaded'),
        ),
      ),
    );
    expect(uploadCalls, 1);
    expect(submitted, isFalse);
  });

  test('Storyteller Studio uploads visual assets and mixed audio with 429 retry',
      () async {
    final uploaded = <String>[];
    var rateLimitedOnce = false;
    var submittedManifest = '';
    final harness = _TestClient((request) async {
      final path = request.url.path;
      if (path == '/health') return _response({'ffmpeg': 'test'});
      if (path == '/v1/assets') {
        if (!rateLimitedOnce) {
          rateLimitedOnce = true;
          return _response({'code': 'RATE_LIMITED'}, status: 429,
              headers: {'retry-after': '0'});
        }
        final id = 'asset${uploaded.length.toString().padLeft(8, '0')}';
        uploaded.add(id);
        return _response({'assetId': id}, status: 201);
      }
      if (path == '/v1/renders' && request.method == 'POST') {
        submittedManifest = (request as http.Request).body;
        return _response({
          'id': 'job-2',
          'status': 'completed',
          'progress': 100,
          'fileUrl': '/v1/renders/job-2/file',
        }, status: 202);
      }
      if (path == '/v1/renders/job-2/file') return _mp4Response();
      if (path == '/v1/renders/job-2/confirm-save') {
        return _response({'saved': true, 'deleted': true});
      }
      return _response({'detail': 'unexpected $path'}, status: 404);
    });
    final service = StudioServerExportService(
      client: harness.client,
      media: _FakeStudioMedia(),
      saveService: RenderSaveService(delivery: _FakeMovieDelivery()),
    );
    await service.export(project: _studioProject());

    expect(uploaded, hasLength(2));
    final manifest = jsonDecode(submittedManifest) as Map<String, dynamic>;
    expect((manifest['assets'] as Map)['image-1'], uploaded[1]);
    expect(manifest['includeAudio'], isTrue);
    expect(manifest['audioAssetId'], uploaded[0]);
  });

  test('Storyteller Studio failed upload does not submit a manifest', () async {
    var submitted = false;
    final harness = _TestClient((request) async {
      if (request.url.path == '/health') return _response({'ffmpeg': 'test'});
      if (request.url.path == '/v1/assets') {
        return _response({'detail': 'Forbidden'}, status: 403);
      }
      if (request.url.path == '/v1/renders') submitted = true;
      return _response({'detail': 'not found'}, status: 404);
    });
    final service = StudioServerExportService(
      client: harness.client,
      media: _FakeStudioMedia(),
      saveService: RenderSaveService(delivery: _FakeMovieDelivery()),
    );
    await expectLater(
      service.export(project: _studioProject()),
      throwsA(
        isA<StudioEncodeException>().having(
          (e) => e.message,
          'message',
          contains('could not be uploaded'),
        ),
      ),
    );
    expect(submitted, isFalse);
  });
}
