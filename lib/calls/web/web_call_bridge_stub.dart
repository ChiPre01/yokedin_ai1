import 'web_call_bridge.dart';

/// Browser calling is only implemented for the web build.
///
/// Android and iOS keep using the native ZEGO Call Kit, so every browser entry
/// point here is inert and reports why.
class _UnsupportedWebCallBridge implements WebCallBridge {
  const _UnsupportedWebCallBridge();

  static const String _reason =
      'Browser calling is only available in the web version of Yoked In.';

  @override
  bool get isAvailable => false;

  @override
  String? get unavailableReason => _reason;

  @override
  bool get isSignedIn => false;

  @override
  void initialize({required int appId, required String tokenUrl}) {}

  @override
  Future<WebCallResult> signIn({
    required String idToken,
    required String userId,
    required String userName,
  }) async =>
      const WebCallResult(ok: false, error: _reason);

  @override
  Future<WebCallResult> refresh({
    required String idToken,
    required String userId,
    required String userName,
  }) async =>
      const WebCallResult(ok: false, error: _reason);

  @override
  Future<WebCallResult> startCall({
    required String roomId,
    required List<WebCallee> callees,
    required bool isVideo,
    required String title,
    required String message,
    required String customData,
  }) async =>
      const WebCallResult(ok: false, error: _reason);

  @override
  Future<String> requestNotificationPermission() async => 'unsupported';

  @override
  void signOut() {}
}

WebCallBridge createWebCallBridge() => const _UnsupportedWebCallBridge();
