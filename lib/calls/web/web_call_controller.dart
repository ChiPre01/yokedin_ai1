import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:yoked_in/auth/zego_secret_key.dart';
import 'package:yoked_in/calls/web/web_call_bridge.dart';
import 'package:yoked_in/services/cloudflare_media_service.dart';

/// Keeps the browser signed into ZEGO's invitation channel and starts calls.
///
/// On Android and iOS this does nothing: the native ZEGO Call Kit owns calling
/// there, and the bridge is the stub. On web it signs in as the same Firebase
/// user id the phones use, which is what lets a browser and a phone invite each
/// other, and refreshes that session before its token expires.
class WebCallController {
  WebCallController._();

  static final WebCallController instance = WebCallController._();

  /// The Worker mints one-hour tokens; refreshing well before that keeps
  /// invitations arriving for as long as the tab stays open.
  static const Duration sessionRefresh = Duration(minutes: 45);

  final WebCallBridge _bridge = createWebCallBridge();

  bool _configured = false;
  String? _userId;
  User? _user;
  Timer? _refreshTimer;

  /// True when this build can place browser calls at all.
  bool get isSupported => kIsWeb && _bridge.isAvailable;

  String? get unavailableReason => _bridge.unavailableReason;

  bool get isSignedIn => _bridge.isSignedIn;

  void _configure() {
    if (_configured) return;
    _configured = true;
    _bridge.initialize(
      appId: ZegoConfig.appID,
      tokenUrl: '${CloudflareMediaService.baseUrl}/zego/token',
    );
  }

  /// Called whenever Firebase's signed-in user changes.
  ///
  /// Signing out tears the ZEGO session down so the browser stops receiving
  /// invitations for the previous account.
  Future<void> syncSession(User? user) async {
    if (!kIsWeb) return;

    _configure();
    _refreshTimer?.cancel();
    _refreshTimer = null;

    if (user == null) {
      if (_userId != null || _bridge.isSignedIn) {
        _bridge.signOut();
        _userId = null;
        _user = null;
      }
      return;
    }

    // The browser bridge waits for ZEGO's web bundle to finish loading, so it
    // is not treated as permanently unavailable just because the SDK is still
    // arriving when the first session sync happens.
    if (user.uid == _userId && _bridge.isSignedIn) {
      _scheduleRefresh();
      return;
    }

    final result = await _signIn(user);
    if (!result.ok) {
      debugPrint('Web calls: ${result.error}');
    }
  }

  /// Sends a call invitation from the browser.
  ///
  /// The room id and the custom data match what the native buttons send, so a
  /// recording started on a phone still links to the same chat or group even
  /// when the call was placed from a browser.
  Future<WebCallResult> startCall({
    required String roomId,
    required List<WebCallee> callees,
    required bool isVideo,
    required String title,
    required String message,
    required String customData,
  }) async {
    if (!kIsWeb) {
      return const WebCallResult(
        ok: false,
        error: 'Use the phone call buttons in this build.',
      );
    }

    _configure();

    if (!_bridge.isSignedIn) {
      final user = FirebaseAuth.instance.currentUser;
      if (user == null) {
        return const WebCallResult(ok: false, error: 'Please sign in again.');
      }

      final signedIn = await _signIn(user);
      if (!signedIn.ok) return signedIn;
    }

    // A button press is a user gesture, which is the only reliable moment to
    // ask for notification permission. Without it a backgrounded tab cannot
    // announce an incoming call.
    await _bridge.requestNotificationPermission();

    return _bridge.startCall(
      roomId: roomId,
      callees: callees,
      isVideo: isVideo,
      title: title,
      message: message,
      customData: customData,
    );
  }

  Future<WebCallResult> _signIn(User user) async {
    try {
      final idToken = await user.getIdToken();
      if (idToken == null || idToken.isEmpty) {
        return const WebCallResult(ok: false, error: 'Please sign in again.');
      }

      final result = await _bridge.signIn(
        idToken: idToken,
        userId: user.uid,
        userName: _displayName(user),
      );

      if (result.ok) {
        _userId = user.uid;
        _user = user;
        _scheduleRefresh();
      }

      return result;
    } catch (error) {
      debugPrint('Web calls: sign-in failed: $error');
      return const WebCallResult(
        ok: false,
        error: 'Calling could not connect. Check the connection and try again.',
      );
    }
  }

  void _scheduleRefresh() {
    _refreshTimer?.cancel();
    _refreshTimer = Timer(sessionRefresh, () => unawaited(_refresh()));
  }

  Future<void> _refresh() async {
    final user = _user;
    if (user == null) return;

    try {
      final idToken = await user.getIdToken();
      if (idToken == null || idToken.isEmpty) return;

      // The bridge skips the refresh while a call is running, so a live call is
      // never interrupted to renew a token.
      final result = await _bridge.refresh(
        idToken: idToken,
        userId: user.uid,
        userName: _displayName(user),
      );
      if (!result.ok) {
        debugPrint('Web calls: session refresh failed: ${result.error}');
      }
    } catch (error) {
      debugPrint('Web calls: session refresh failed: $error');
    }

    if (_user != null) _scheduleRefresh();
  }

  String _displayName(User user) {
    final name = user.displayName?.trim() ?? '';
    return name.isEmpty ? 'User' : name;
  }
}
