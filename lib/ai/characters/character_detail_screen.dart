import 'package:file_saver/file_saver.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yoked_in/ai/characters/calls/character_video_call_screen.dart';
import 'package:yoked_in/ai/characters/calls/character_voice_call_screen.dart';
import 'package:yoked_in/ai/characters/character_ai_service.dart';
import 'package:yoked_in/ai/characters/character_edit_screen.dart';
import 'package:yoked_in/ai/characters/character_model.dart';
import 'package:yoked_in/ai/characters/characters_service.dart';
import 'package:yoked_in/ai/characters/chat/character_chat_screen.dart';
import 'package:yoked_in/ai/characters/chat/character_chat_service.dart';
import 'package:yoked_in/helper/navigation_helper.dart';
import 'package:yoked_in/services/cloudflare_media_service.dart';
import 'package:yoked_in/widgets/cloudflare_media_image.dart';
import 'package:yoked_in/theme/app_theme.dart';

/// One character: its portrait, identity, and the actions that keep it alive
/// (chat, regenerate the portrait, delete it).
class CharacterDetailScreen extends ConsumerStatefulWidget {
  const CharacterDetailScreen({super.key, required this.characterId});

  final String characterId;

  @override
  ConsumerState<CharacterDetailScreen> createState() =>
      _CharacterDetailScreenState();
}

class _CharacterDetailScreenState extends ConsumerState<CharacterDetailScreen> {
  bool _regenerating = false;
  bool _sharing = false;
  bool _saving = false;
  String? _error;

  /// Shares the character to Discover, or takes it back out.
  ///
  /// The visibility flag lives on the character document, so a shared
  /// character keeps working exactly as before for its owner.
  Future<void> _toggleShare(AiCharacter character) async {
    final shared = character.visibility == 'public';
    setState(() => _sharing = true);
    try {
      await ref
          .read(charactersServiceProvider)
          .setVisibility(character.id, !shared);
      if (!mounted) return;
      setState(() => _sharing = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            shared
                ? '${character.name.isEmpty ? 'This character' : character.name} '
                    'is private again and no longer in Discover.'
                : '${character.name.isEmpty ? 'This character' : character.name} '
                    'is now in Discover for other creators.',
          ),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      setState(() => _sharing = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Sharing could not be changed. Check your connection and try again.',
          ),
        ),
      );
      debugPrint('Character sharing failed: $error');
    }
  }

  Future<void> _regeneratePortrait(AiCharacter character) async {
    setState(() {
      _regenerating = true;
      _error = null;
    });

    try {
      final prompt = character.imagePrompt.trim().isNotEmpty
          ? character.imagePrompt.trim()
          : 'Photorealistic portrait of ${character.name}. '
                  '${character.appearance}'
              .trim();

      // A character built from a photo keeps that face on every regeneration.
      // References uploaded before the 480 px limit existed are downscaled
      // into a separate copy; the originals stay exactly as they are.
      final references = await preparePortraitReferenceKeys(
        characterId: character.id,
        referenceKeys: character.referenceKeys,
        preparedKeys: character.portraitReferenceKeys,
      );

      final result =
          await ref.read(characterAiServiceProvider).generatePortrait(
                characterId: character.id,
                prompt: prompt,
                referenceKeys: references,
              );

      final url = (result['url'] ?? '').toString();
      final key = (result['key'] ?? '').toString();
      if (url.isEmpty) {
        throw const CharacterAiException(
          'The portrait came back without an address. Please try again.',
        );
      }

      await ref.read(charactersServiceProvider).updateCharacter(
        character.id,
        {
          'imageUrl': url,
          'imageKey': key,
          'portraitReferenceKeys': references,
          'portraitOrigin': character.hasReferencePhoto
              ? 'generated-photo'
              : 'generated-text',
        },
      );

      if (!mounted) return;
      setState(() => _regenerating = false);
    } on CharacterAiException catch (error) {
      if (!mounted) return;
      setState(() {
        _regenerating = false;
        _error = error.isNotConfigured
            ? '${error.message} Add the image provider key to the Worker '
                'secrets to generate portraits.'
            : error.message;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _regenerating = false;
        _error = 'The portrait could not be regenerated. Please try again.';
      });
    }
  }

  /// Saves the portrait to the device: the gallery on a phone, a normal
  /// download on the web.
  Future<void> _saveToDevice(AiCharacter character) async {
    if (!character.hasPortrait) {
      setState(() => _error = 'This character has no picture to save yet.');
      return;
    }

    setState(() => _saving = true);
    try {
      final bytes = await CloudflareMediaService.instance
          .downloadMedia(character.imageUrl);
      if (bytes.isEmpty) {
        throw StateError('The picture is empty.');
      }

      final safeName = character.name.trim().isEmpty
          ? 'character'
          : character.name.trim().replaceAll(RegExp(r'[^\w\s-]'), '')
              .replaceAll(RegExp(r'\s+'), '_');

      await FileSaver.instance.saveAs(
        name: safeName,
        bytes: bytes,
        fileExtension: 'png',
        mimeType: MimeType.png,
      );

      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Character picture saved to this device.')),
      );
    } catch (error) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'The picture could not be saved to this device. Please try again.',
          ),
        ),
      );
      debugPrint('Character save failed: $error');
    }
  }

  Future<void> _delete(AiCharacter character) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete character'),
        content: Text(
          'Delete ${character.name.isEmpty ? 'this character' : character.name}? '
          'This cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    try {
      // Remove the stored portrait and any reference photos too, so deleting
      // a character does not leave unreachable images in the bucket. The
      // document is removed either way.
      final keys = <String>{
        if (character.imageKey.trim().isNotEmpty) character.imageKey.trim(),
        ...character.referenceKeys.where((key) => key.trim().isNotEmpty),
        ...character.portraitReferenceKeys.where(
          (key) => key.trim().isNotEmpty,
        ),
      };

      for (final key in keys) {
        try {
          await CloudflareMediaService.instance.deleteMedia(key);
        } catch (error) {
          debugPrint('Character media could not be deleted: $error');
        }
      }

      // Conversations and their messages belong to this character alone, so
      // they go with it instead of being orphaned in Firestore.
      await CharacterChatService().deleteForCharacter(character.id);

      await ref.read(charactersServiceProvider).deleteCharacter(character.id);
      if (!mounted) return;
      Navigator.pop(context);
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = 'The character could not be deleted.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final character = ref.watch(characterStreamProvider(widget.characterId));

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: AppColors.background,
        elevation: 0,
        iconTheme:  IconThemeData(color: AppColors.text),
        title: Text(
          character.asData?.value?.name ?? 'Character',
          style:  TextStyle(
            fontWeight: FontWeight.w600,
            color: AppColors.text,
          ),
        ),
        actions: [
          if (character.asData?.value != null)
            IconButton(
              tooltip: character.asData!.value!.visibility == 'public'
                  ? 'Remove from Discover'
                  : 'Share to Discover',
              icon: _sharing
                  ? const SizedBox(
                      height: 18,
                      width: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Icon(
                      character.asData!.value!.visibility == 'public'
                          ? Icons.public
                          : Icons.public_off_outlined,
                      color: character.asData!.value!.visibility == 'public'
                          ? AppColors.primary.withValues(alpha: 0.55)
                          : null,
                    ),
              onPressed: _sharing
                  ? null
                  : () => _toggleShare(character.asData!.value!),
            ),
          if (character.asData?.value != null)
            IconButton(
              tooltip: 'Delete character',
              icon: const Icon(Icons.delete_outline),
              onPressed: () => _delete(character.asData!.value!),
            ),
        ],
      ),
      body: character.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) => const Center(
          child: Text('This character could not be loaded.'),
        ),
        data: (value) {
          if (value == null) {
            return const Center(
                child: Text('This character no longer exists.'));
          }
          return _body(value);
        },
      ),
    );
  }

  Widget _body(AiCharacter character) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
      children: [
        Center(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(20),
            child: SizedBox(
              height: 220,
              width: 220,
              child: Container(
                color: AppColors.surfaceAlt,
                child: character.hasPortrait
                    ? CloudflareMediaImage(
                        imageUrl: character.imageUrl,
                        fit: BoxFit.cover,
                        cacheWidth: 720,
                        error: _initial(character),
                      )
                    : _initial(character),
              ),
            ),
          ),
        ),
        const SizedBox(height: 16),
        Center(
          child: Text(
            character.name.isEmpty ? 'Unnamed character' : character.name,
            style:  TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w600,
              color: AppColors.text,
            ),
          ),
        ),
        const SizedBox(height: 4),
        Center(
          child: Text(
            '${CharacterRole.labelFor(character.role)} · '
            '${CharacterCategory.labelFor(character.category)}',
            style: TextStyle(fontSize: 12.5, color: AppColors.muted),
          ),
        ),
        const SizedBox(height: 16),
        if (_error != null) ...[
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Colors.red.shade50,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(
              _error!,
              style: const TextStyle(fontSize: 12.5, color: Colors.red),
            ),
          ),
          const SizedBox(height: 12),
        ],
        SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
            onPressed: () => NavigationHelper.push(
              context,
              CharacterChatScreen(characterId: character.id),
            ),
            icon: const Icon(Icons.forum_outlined, size: 18),
            label: Text(
              character.name.isEmpty ? 'Chat' : 'Chat with ${character.name}',
            ),
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () => NavigationHelper.push(
                  context,
                  CharacterVoiceCallScreen(characterId: character.id),
                ),
                icon: const Icon(Icons.call_outlined, size: 18),
                label: const Text('Voice Call'),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () => NavigationHelper.push(
                  context,
                  CharacterVideoCallScreen(characterId: character.id),
                ),
                icon: const Icon(Icons.videocam_outlined, size: 18),
                label: const Text('Video Call'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        SizedBox(
          width: double.infinity,
          child: OutlinedButton.icon(
            onPressed: () => NavigationHelper.push(
              context,
              CharacterEditScreen(characterId: character.id),
            ),
            icon: const Icon(Icons.edit_outlined, size: 18),
            label: const Text('Edit character'),
          ),
        ),
        const SizedBox(height: 10),
        SizedBox(
          width: double.infinity,
          child: OutlinedButton.icon(
            onPressed:
                _regenerating ? null : () => _regeneratePortrait(character),
            icon: _regenerating
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.refresh, size: 18),
            label: Text(
              _regenerating
                  ? 'Painting a new portrait…'
                  : 'Regenerate portrait',
            ),
          ),
        ),
        const SizedBox(height: 10),
        SizedBox(
          width: double.infinity,
          child: OutlinedButton.icon(
            onPressed: _saving ? null : () => _saveToDevice(character),
            icon: _saving
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.download_outlined, size: 18),
            label: Text(
              _saving ? 'Saving to this device…' : 'Save to my device',
            ),
          ),
        ),
        const SizedBox(height: 20),
        _Section(title: 'Appearance', body: character.appearance),
        _Section(title: 'Personality', body: character.personality),
        _Section(title: 'Backstory', body: character.backstory),
        _Section(title: 'Speaking style', body: character.speakingStyle),
        if (character.interests.isNotEmpty)
          _Section(
            title: 'Interests',
            body: character.interests.join(', '),
          ),
      ],
    );
  }

  Widget _initial(AiCharacter character) {
    return Center(
      child: Container(
        height: 96,
        width: 96,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: AppColors.primary.withValues(alpha: 0.10),
          shape: BoxShape.circle,
        ),
        child: Text(
          character.initial,
          style: TextStyle(
            fontSize: 38,
            fontWeight: FontWeight.w600,
            color: AppColors.primary.withValues(alpha: 0.32),
          ),
        ),
      ),
    );
  }
}

class _Section extends StatelessWidget {
  const _Section({required this.title, required this.body});

  final String title;
  final String body;

  @override
  Widget build(BuildContext context) {
    if (body.trim().isEmpty) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: AppColors.muted,
            ),
          ),
          const SizedBox(height: 3),
          Text(body, style: const TextStyle(fontSize: 13.5, height: 1.4)),
        ],
      ),
    );
  }
}
