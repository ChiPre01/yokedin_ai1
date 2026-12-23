import 'package:yoked_in/ai/movies/services/render_service_prefs_stub.dart'
    if (dart.library.io) 'package:yoked_in/ai/movies/services/render_service_prefs_io.dart'
    if (dart.library.js_interop) 'package:yoked_in/ai/movies/services/render_service_prefs_web.dart';

/// Which rendering backend the app talks to.
///
/// Local Docker is the default so existing builds and the fallback renderer
/// keep working. Cloud rendering is an explicit opt-in build:
///
///   flutter run \
///     --dart-define=RENDER_BACKEND=cloud \
///     --dart-define=RENDER_CLOUD_URL=https://<your-worker>.workers.dev
///
/// No shared secret belongs in Flutter. Cloud mode authenticates with the
/// signed-in user's Firebase ID token through the existing firebase_auth SDK.
enum RenderBackend { local, cloud }

/// Where the rendering service lives, and how to reach it.
///
/// Nothing here is a secret and nothing is hard-coded to a particular machine:
/// the default is the local Docker service on loopback, which is correct for
/// Chrome on the same computer, and an Android phone needs the computer's LAN
/// address entered in the export screen (and remembered on that device).
class RenderServiceConfig {
  const RenderServiceConfig({
    required this.baseUrl,
    this.apiToken = '',
    this.backend = RenderBackend.local,
  });

  /// Compile-time default for local Docker, so a build can point somewhere else
  /// without code changes:
  ///
  ///   flutter run --dart-define=RENDER_SERVICE_URL=http://192.168.0.5:8080
  static const String defaultBaseUrl = String.fromEnvironment(
    'RENDER_SERVICE_URL',
    defaultValue: 'http://127.0.0.1:8080',
  );

  /// Only needed when the local Docker server runs with `RENDER_AUTH_MODE=token`.
  static const String compileTimeToken = String.fromEnvironment(
    'RENDER_API_TOKEN',
    defaultValue: '',
  );

  /// Cloud is opt-in. Any value other than `cloud` keeps local Docker.
  static const String backendName = String.fromEnvironment(
    'RENDER_BACKEND',
    defaultValue: 'local',
  );

  static const bool isCloudBuild = backendName == 'cloud';

  /// The deployed `yokedin-render-api` Worker URL, for example
  /// `https://yokedin-render-api.<account>.workers.dev`. Required in cloud
  /// builds; there is no secret in it.
  static const String cloudBaseUrl = String.fromEnvironment(
    'RENDER_CLOUD_URL',
    defaultValue: '',
  );

  static const RenderBackend compileTimeBackend =
      isCloudBuild ? RenderBackend.cloud : RenderBackend.local;

  final String baseUrl;
  final String apiToken;
  final RenderBackend backend;

  bool get isCloud => backend == RenderBackend.cloud;

  /// The URL actually used by the client.
  String get effectiveBaseUrl => isCloud ? cloudBaseUrl : baseUrl;

  /// A URL the HTTP client can actually use, or an empty string.
  String get normalisedBaseUrl => normaliseUrl(effectiveBaseUrl);

  bool get isConfigured => normalisedBaseUrl.isNotEmpty;

  RenderServiceConfig copyWith({
    String? baseUrl,
    String? apiToken,
    RenderBackend? backend,
  }) {
    return RenderServiceConfig(
      baseUrl: baseUrl ?? this.baseUrl,
      apiToken: apiToken ?? this.apiToken,
      backend: backend ?? this.backend,
    );
  }

  /// Accepts `192.168.0.5:8080`, `http://host:8080/`, or a full URL.
  static String normaliseUrl(String raw) {
    var value = raw.trim();
    if (value.isEmpty) return '';
    if (!value.contains('://')) value = 'http://$value';
    while (value.endsWith('/')) {
      value = value.substring(0, value.length - 1);
    }
    final uri = Uri.tryParse(value);
    if (uri == null || uri.host.isEmpty) return '';
    if (uri.scheme != 'http' && uri.scheme != 'https') return '';
    return value;
  }

  static const RenderServiceConfig defaults = RenderServiceConfig(
    baseUrl: defaultBaseUrl,
    apiToken: compileTimeToken,
    backend: compileTimeBackend,
  );

  /// The last local URL entered on this device, or the compile-time default.
  /// Cloud builds ignore the stored local address and use RENDER_CLOUD_URL.
  static Future<RenderServiceConfig> load() async {
    final stored = await readRenderServiceUrl();
    final url = normaliseUrl(stored);
    return RenderServiceConfig(
      baseUrl: url.isEmpty ? defaultBaseUrl : url,
      apiToken: compileTimeToken,
      backend: compileTimeBackend,
    );
  }

  static Future<void> saveBaseUrl(String raw) async {
    final url = normaliseUrl(raw);
    if (url.isEmpty) return;
    await writeRenderServiceUrl(url);
  }
}
