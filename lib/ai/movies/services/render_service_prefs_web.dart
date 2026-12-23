import 'dart:js_interop';
import 'dart:js_interop_unsafe';

/// Browser storage for the renderer address.
///
/// localStorage is per-origin and holds a host name, not a credential: the
/// service token never goes here.
const String _key = 'yoked_in_render_service_url';

String _storageGet(String key) {
  // `[]` yields any JS value, but `callMethod` is an extension on JSObject,
  // so the storage object has to be narrowed before it can be called.
  final storage = globalContext['localStorage'] as JSObject?;
  if (storage == null) return '';
  try {
    final value = storage.callMethod<JSAny?>('getItem'.toJS, key.toJS);
    return (value?.dartify() ?? '').toString();
  } catch (_) {
    return '';
  }
}

void _storageSet(String key, String value) {
  final storage = globalContext['localStorage'] as JSObject?;
  if (storage == null) return;
  try {
    storage.callMethod<JSAny?>('setItem'.toJS, key.toJS, value.toJS);
  } catch (_) {
    // Private browsing can refuse storage; the field still works this session.
  }
}

Future<String> readRenderServiceUrl() async => _storageGet(_key);

Future<void> writeRenderServiceUrl(String url) async => _storageSet(_key, url);
