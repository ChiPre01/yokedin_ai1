
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yoked_in/provider/group_chat_provider.dart';
import 'package:yoked_in/theme/app_theme.dart';

class ChatInputBar extends ConsumerWidget {
  final String groupId;
  final TextEditingController messageController;
  final Function(String) onTextChanged;
  final VoidCallback onSendMessage;
  final VoidCallback onSendImage;
  final VoidCallback? onRecordVoice;
  final bool isRecording;

  const ChatInputBar({
    super.key,
    required this.groupId,
    required this.messageController,
    required this.onTextChanged,
    required this.onSendMessage,
    required this.onSendImage,
    this.onRecordVoice,
    this.isRecording = false,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isUploading = ref.watch(isUploadingProvider(groupId));

    final palette = context.palette;

    return Container(
      padding: const EdgeInsets.fromLTRB(6, 8, 6, 10),
      decoration: BoxDecoration(
        color: palette.surface,
        border: Border(top: BorderSide(color: palette.line)),
      ),
      child: Row(
        children: [
          IconButton(
            onPressed: isUploading ? null : onSendImage,
            tooltip: 'Send an image',
            icon: Icon(
              Icons.image_outlined,
              color: isUploading
                  ? palette.muted
                  : context.colors.primary,
            ),
          ),
          Expanded(
            child: TextField(
              controller: messageController,
              onChanged: onTextChanged,
              enabled: !isUploading,
              decoration: InputDecoration(
                hintText: 'Type a message...',
                filled: true,
                fillColor: palette.surfaceAlt,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 10,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(24),
                  borderSide: BorderSide.none,
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(24),
                  borderSide: BorderSide.none,
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(24),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
          ),
          if (onRecordVoice != null)
            IconButton(
              onPressed: isUploading ? null : onRecordVoice,
              tooltip: isRecording ? 'Stop and send' : 'Record a voice note',
              icon: Icon(
                isRecording ? Icons.stop_circle : Icons.mic_none,
                color: isRecording ? palette.danger : context.colors.primary,
              ),
            ),
          IconButton(
            onPressed: isUploading ? null : onSendMessage,
            tooltip: 'Send',
            icon: isUploading
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Icon(
                    Icons.send_rounded,
                    color: context.colors.primary,
                    size: 26,
                  ),
          ),
        ],
      ),
    );
  }
}
