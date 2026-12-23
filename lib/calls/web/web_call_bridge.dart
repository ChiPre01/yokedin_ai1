import 'dart:convert';

import 'web_call_bridge_stub.dart'
    if (dart.library.js_interop) 'web_call_bridge_web.dart' as platform;

/// One person to call from the browser.
class WebCallee {
  const WebCallee({required this.id, required this.name});

  final String id;
  final String name;

  Map<String, dynamic> toJson() => {'userID': id, 'userName': name};
}

/// Outcome of a browser call action.
///
/// The native call buttons report through ZEGO's own callback; the browser
/// reports through this, so the screens can show the same kind of message for
/// a failed invitation instead of leaving the button looking dead.
class WebCallResult {
  const WebCallResult({
    required this.ok,
    this.error,
    this.failedUserIds = const <String>[],
  });

  final bool ok;
  final String? error;

  /// Invitees ZEGO could not reach, when at least one of them was reached.
  final List<String> failedUserIds;

  /// Reads the JSON reply of the JavaScript bridge, tolerating an empty or
  /// malformed reply instead of throwing across the platform boundary.
  factory WebCallResult.fromJsonString(String? text) {
    if (text == null || text.trim().isEmpty) {
      return const WebCallResult(
        ok: false,
        error: 'The calling library did not respond. Reload the page and try again.',
      );
    }

    try {
      final decoded = jsonDecode(text);
      if (decoded is! Map) {
        return const WebCallResult(
          ok: false,
          error: 'The calling library returned an unexpected reply.',
        );
      }

      final failed = decoded['failedUserIds'];
      return WebCallResult(
        ok: decoded['ok'] == true,
        error: decoded['error'] is String ? decoded['error'] as String : null,
        failedUserIds: failed is List
            ? failed.whereType<String>().toList(growable: false)
            : const <String>[],
      );
    } catch (error) {
      return const WebCallResult(
        ok: false,
        error: 'The calling library returned an unexpected reply.',
      );
    }
  }
}

/// The browser side of calling.
///
/// Only the web build talks to the ZEGO Web Call Kit; everywhere else this is
/// the stub, which reports that browser calling is unavailable and does
/// nothing. That keeps the call screens free of platform checks.
abstract class WebCallBridge {
  bool get isAvailable;
  String? get unavailableReason;
  bool get isSignedIn;

  void initialize({required int appId, required String tokenUrl});

  Future<WebCallResult> signIn({
    required String idToken,
    required String userId,
    required String userName,
  });

  Future<WebCallResult> refresh({
    required String idToken,
    required String userId,
    required String userName,
  });

  Future<WebCallResult> startCall({
    required String roomId,
    required List<WebCallee> callees,
    required bool isVideo,
    required String title,
    required String message,
    required String customData,
  });

  Future<String> requestNotificationPermission();

  void signOut();
}

WebCallBridge createWebCallBridge() => platform.createWebCallBridge();
