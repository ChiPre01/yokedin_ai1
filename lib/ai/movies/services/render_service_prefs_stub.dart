/// Platforms without storage simply keep the address for this session.
Future<String> readRenderServiceUrl() async => '';

Future<void> writeRenderServiceUrl(String url) async {}
