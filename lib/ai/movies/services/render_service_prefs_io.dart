import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// Remembers the renderer address on mobile and desktop.
///
/// A support-directory text file is enough for one short string and keeps the
/// app free of a new preferences dependency.
Future<String> readRenderServiceUrl() async {
  try {
    final directory = await getApplicationSupportDirectory();
    final file = File('${directory.path}/render_service_url.txt');
    if (!await file.exists()) return '';
    return (await file.readAsString()).trim();
  } catch (_) {
    return '';
  }
}

Future<void> writeRenderServiceUrl(String url) async {
  try {
    final directory = await getApplicationSupportDirectory();
    await directory.create(recursive: true);
    await File(
      '${directory.path}/render_service_url.txt',
    ).writeAsString(url, flush: true);
  } catch (_) {
    // Not being able to remember the address is not worth failing a render.
  }
}
