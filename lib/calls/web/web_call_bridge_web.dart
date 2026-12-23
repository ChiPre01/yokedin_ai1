import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:flutter/foundation.dart';
import 'package:yoked_in/calls/web/web_call_bridge.dart';

/// Talks to `web/zego_call_bridge.js`.
///
/// Every call passes JSON text in and out, so the Dart side never has to build
/// JavaScript objects and the bridge stays readable as plain JavaScript.
class _ZegoWebCallBridge implements WebCallBridge {
  JSObject? get _bridge {
    try {
      final JSAny? value = globalContext['yokedInCalls'];
      return value as JSObject?;
    } catch (error) {
      return null;
    }
  }

  String _callSync(String method, String payload) {
    final bridge = _bridge;
    if (bridge == null) return '';

    try {
      final JSAny? result = bridge.callMethod(method.toJS, payload.toJS);
      return (result as JSString?)?.toDart ?? '';
    } catch (error) {
      debugPrint('Web calls: $method failed: $error');
      return '';
    }
  }

  Future<String> _callAsync(String method, String payload) async {
    final bridge = _bridge;
    if (bridge == null) return '';

    try {
      final JSAny? result = bridge.callMethod(method.toJS, payload.toJS);
      if (result == null) return '';

      final JSPromise<JSAny?> promise = result as JSPromise<JSAny?>;
      final JSAny? value = await promise.toDart;
      return (value as JSString?)?.toDart ?? '';
    } catch (error) {
      debugPrint('Web calls: $method failed: $error');
      return '';
    }
  }

  Map<String, dynamic> _status() {
    final text = _callSync('status', '{}');
    if (text.isEmpty) return const <String, dynamic>{};

    try {
      final decoded = jsonDecode(text);
      return decoded is Map<String, dynamic>
          ? decoded
          : const <String, dynamic>{};
    } catch (error) {
      return const <String, dynamic>{};
    }
  }

  @override
  bool get isAvailable => _status()['available'] == true;

  @override
  String? get unavailableReason {
    final reason = _status()['error'];
    return reason is String && reason.isNotEmpty ? reason : null;
  }

  @override
  bool get isSignedIn => _status()['signedIn'] == true;

  @override
  void initialize({required int appId, required String tokenUrl}) {
    _callSync(
      'initialize',
      jsonEncode({'appId': appId, 'tokenUrl': tokenUrl}),
    );
  }

  Future<WebCallResult> _credentialsCall(
    String method, {
    required String idToken,
    required String userId,
    required String userName,
  }) async {
    final reply = await _callAsync(
      method,
      jsonEncode({
        'idToken': idToken,
        'userId': userId,
        'userName': userName,
      }),
    );
    return WebCallResult.fromJsonString(reply);
  }

  @override
  Future<WebCallResult> signIn({
    required String idToken,
    required String userId,
    required String userName,
  }) =>
      _credentialsCall(
        'signIn',
        idToken: idToken,
        userId: userId,
        userName: userName,
      );

  @override
  Future<WebCallResult> refresh({
    required String idToken,
    required String userId,
    required String userName,
  }) =>
      _credentialsCall(
        'refresh',
        idToken: idToken,
        userId: userId,
        userName: userName,
      );

  @override
  Future<WebCallResult> startCall({
    required String roomId,
    required List<WebCallee> callees,
    required bool isVideo,
    required String title,
    required String message,
    required String customData,
  }) async {
    final reply = await _callAsync(
      'startCall',
      jsonEncode({
        'roomId': roomId,
        'callees': callees.map((callee) => callee.toJson()).toList(),
        'isVideo': isVideo,
        'title': title,
        'message': message,
        'customData': customData,
      }),
    );
    return WebCallResult.fromJsonString(reply);
  }

  @override
  Future<String> requestNotificationPermission() async {
    final result = await _callAsync('requestNotifications', '{}');
    return result.isEmpty ? 'unsupported' : result;
  }

  @override
  void signOut() {
    _callSync('signOut', '{}');
  }
}

WebCallBridge createWebCallBridge() => _ZegoWebCallBridge();
