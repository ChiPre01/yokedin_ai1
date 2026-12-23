import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yoked_in/auth/zego_secret_key.dart';
import 'package:yoked_in/calls/call_recording_models.dart';
import 'package:yoked_in/calls/web/web_call_bridge.dart';
import 'package:yoked_in/calls/web/web_call_controller.dart';
import 'package:yoked_in/provider/chat_provider.dart';
import 'package:zego_uikit/zego_uikit.dart';
import 'package:zego_uikit_prebuilt_call/zego_uikit_prebuilt_call.dart';

Widget actionButton(
  BuildContext context,
  bool isVideo,
  String receiverId,
  String receiverName,
  String chatId,
  WidgetRef ref, // Add ref parameter
) {
  // The native Call Kit has no web implementation, so the browser places the
  // same call through ZEGO's Web SDK with the same user ids and chat payload.
  if (kIsWeb) {
    return _WebCallButton(
      isVideo: isVideo,
      receiverId: receiverId,
      receiverName: receiverName,
      chatId: chatId,
      ref: ref,
    );
  }

  return ZegoSendCallInvitationButton(
    iconSize: Size(30, 30),
    buttonSize: Size(40, 40),
    isVideoCall: isVideo,
    resourceID: "zego_call",
    // Carries the chat id to both devices so a recording made during the
    // call can be linked to this conversation's minutes.
    customData: CallConversationInfo(
      conversationId: chatId,
      conversationType: 'private',
      title: receiverName,
    ).toCustomData(),
    invitees: [ZegoUIKitUser(id: receiverId, name: receiverName)],
    onPressed: (code, message, errorInvitees) {
      if (code.isEmpty) {
        ref.read(chatServiceProvider).addCallHistory(
              chatId: chatId,
              isVideoCall: isVideo,
              callStatus: '_',
            );
        return;
      }

      final failedInvitees = errorInvitees.join(', ');
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            failedInvitees.isEmpty
                ? 'Call invitation failed: $message'
                : 'Call invitation failed for $failedInvitees: $message',
          ),
          backgroundColor: Colors.red,
        ),
      );
    },
  );
}

/// The web version of the private call button.
///
/// ZEGO's web Call Kit draws its own full-screen call page, so this only sends
/// the invitation; the callee's answer opens the call itself.
class _WebCallButton extends StatelessWidget {
  const _WebCallButton({
    required this.isVideo,
    required this.receiverId,
    required this.receiverName,
    required this.chatId,
    required this.ref,
  });

  final bool isVideo;
  final String receiverId;
  final String receiverName;
  final String chatId;
  final WidgetRef ref;

  Future<void> _onPressed(BuildContext context) async {
    final messenger = ScaffoldMessenger.maybeOf(context);

    final result = await WebCallController.instance.startCall(
      roomId:
          '${ZegoConfig.callIDPrefix}${DateTime.now().millisecondsSinceEpoch}',
      callees: [WebCallee(id: receiverId, name: receiverName)],
      isVideo: isVideo,
      title: receiverName,
      message: isVideo ? 'Video calling...' : 'Audio calling...',
      customData: CallConversationInfo(
        conversationId: chatId,
        conversationType: 'private',
        title: receiverName,
      ).toCustomData(),
    );

    if (!context.mounted) return;

    if (result.ok) {
      ref.read(chatServiceProvider).addCallHistory(
            chatId: chatId,
            isVideoCall: isVideo,
            callStatus: '_',
          );
      return;
    }

    messenger?.showSnackBar(
      SnackBar(
        content: Text(result.error ?? 'The call could not be started.'),
        backgroundColor: Colors.red,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: isVideo ? 'Video call' : 'Audio call',
      iconSize: 30,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints.tightFor(width: 40, height: 40),
      color: Colors.black87,
      icon: Icon(isVideo ? Icons.videocam_outlined : Icons.call_outlined),
      onPressed: () => _onPressed(context),
    );
  }
}
