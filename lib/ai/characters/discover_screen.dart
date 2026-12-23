import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yoked_in/ai/characters/character_detail_screen.dart';
import 'package:yoked_in/ai/characters/character_model.dart';
import 'package:yoked_in/ai/characters/characters_service.dart';
import 'package:yoked_in/helper/navigation_helper.dart';
import 'package:yoked_in/widgets/cloudflare_media_image.dart';
import 'package:yoked_in/theme/app_theme.dart';

/// Discover: characters other creators have shared with the community.
///
/// A creator shares a character from its own detail screen; the document gets
/// `visibility: public` and appears here for everybody. Adding one copies it
/// into your own collection, so the original stays under its owner's control.
class DiscoverScreen extends ConsumerStatefulWidget {
  const DiscoverScreen({super.key});

  @override
  ConsumerState<DiscoverScreen> createState() => _DiscoverScreenState();
}

class _DiscoverScreenState extends ConsumerState<DiscoverScreen> {
  final TextEditingController _search = TextEditingController();
  String _query = '';
  String _category = 'all';
  String? _addingId;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  List<AiCharacter> _filtered(List<AiCharacter> characters) {
    final query = _query.trim().toLowerCase();
    return characters.where((character) {
      if (_category != 'all' && character.category != _category) return false;
      if (query.isEmpty) return true;
      final haystack = [
        character.name,
        character.description,
        character.appearance,
        character.personality,
        CharacterRole.labelFor(character.role),
        CharacterCategory.labelFor(character.category),
      ].join(' ').toLowerCase();
      return haystack.contains(query);
    }).toList();
  }

  Future<void> _use(AiCharacter character) async {
    setState(() => _addingId = character.id);
    try {
      final id = await ref
          .read(charactersServiceProvider)
          .addFromDiscover(character);
      if (!mounted) return;
      setState(() => _addingId = null);
      Navigator.pop(context);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '${character.name.isEmpty ? 'The character' : character.name} '
            'was added to your characters.',
          ),
        ),
      );
      NavigationHelper.push(context, CharacterDetailScreen(characterId: id));
    } catch (error) {
      if (!mounted) return;
      setState(() => _addingId = null);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'This character could not be added. Check your connection and '
            'try again.',
          ),
        ),
      );
      debugPrint('Discover add failed: $error');
    }
  }

  @override
  Widget build(BuildContext context) {
    final discover = ref.watch(discoverCharactersProvider);
    final uid = FirebaseAuth.instance.currentUser?.uid ?? '';

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: AppColors.background,
        elevation: 0,
        title:  Text(
          'Discover',
          style: TextStyle(fontWeight: FontWeight.w600, color: AppColors.text),
        ),
        iconTheme:  IconThemeData(color: AppColors.text),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: TextField(
              controller: _search,
              onChanged: (value) => setState(() => _query = value),
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                hintText: 'Search characters, roles, personalities',
                prefixIcon: const Icon(Icons.search),
                suffixIcon: _query.isEmpty
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.close),
                        tooltip: 'Clear search',
                        onPressed: () {
                          _search.clear();
                          setState(() => _query = '');
                        },
                      ),
                filled: true,
                fillColor: AppColors.surfaceAlt,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
          ),
          SizedBox(
            height: 42,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              children: [
                _CategoryChip(
                  label: 'All',
                  selected: _category == 'all',
                  onTap: () => setState(() => _category = 'all'),
                ),
                for (final category in CharacterCategory.all)
                  _CategoryChip(
                    label: category.label,
                    selected: _category == category.id,
                    onTap: () => setState(() => _category = category.id),
                  ),
              ],
            ),
          ),
          Expanded(
            child: discover.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (error, _) => _Empty(
                icon: Icons.cloud_off_outlined,
                title: 'Discover is unavailable',
                body: 'The shared characters could not be read. Check your '
                    'connection and try again. Firestore also has to allow '
                    'reading public characters from other creators.',
                actionLabel: 'Retry',
                onAction: () => ref.invalidate(discoverCharactersProvider),
              ),
              data: (items) {
                final visible = _filtered(items);
                if (visible.isEmpty) {
                  return _Empty(
                    icon: Icons.travel_explore_outlined,
                    title: items.isEmpty
                        ? 'Nothing shared yet'
                        : 'No characters match that',
                    body: items.isEmpty
                        ? 'When creators share a character from its own screen, '
                            'it appears here for everyone. Share one of yours to '
                            'start the community.'
                        : 'Try another word, or pick a different category.',
                    actionLabel: items.isEmpty ? null : 'Clear filters',
                    onAction: () {
                      _search.clear();
                      setState(() {
                        _query = '';
                        _category = 'all';
                      });
                    },
                  );
                }

                return RefreshIndicator(
                  onRefresh: () async =>
                      ref.invalidate(discoverCharactersProvider),
                  child: GridView.builder(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
                    gridDelegate:
                        const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 2,
                      mainAxisSpacing: 14,
                      crossAxisSpacing: 14,
                      childAspectRatio: 0.76,
                    ),
                    itemCount: visible.length,
                    itemBuilder: (context, index) {
                      final character = visible[index];
                      return _DiscoverCard(
                        character: character,
                        mine: character.ownerUid == uid,
                        onTap: () => _open(character, character.ownerUid == uid),
                      );
                    },
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  void _open(AiCharacter character, bool mine) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.background,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) {
        return _CharacterSheet(
          character: character,
          mine: mine,
          adding: _addingId == character.id,
          onUse: () => _use(character),
          onOpenOwn: () {
            Navigator.pop(sheetContext);
            NavigationHelper.push(
              context,
              CharacterDetailScreen(characterId: character.id),
            );
          },
        );
      },
    );
  }
}

class _DiscoverCard extends StatelessWidget {
  const _DiscoverCard({
    required this.character,
    required this.mine,
    required this.onTap,
  });

  final AiCharacter character;
  final bool mine;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Stack(
              fit: StackFit.expand,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(16),
                  child: Container(
                    color: AppColors.surfaceAlt,
                    child: character.hasPortrait
                        ? CloudflareMediaImage(
                            imageUrl: character.imageUrl,
                            fit: BoxFit.cover,
                            error: _Initials(character: character, size: 40),
                          )
                        : _Initials(character: character, size: 40),
                  ),
                ),
                if (mine)
                  Positioned(
                    left: 8,
                    top: 8,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.6),
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: const Text(
                        'Yours',
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w600,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Text(
            character.name.isEmpty ? 'Unnamed character' : character.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style:  TextStyle(
              fontSize: 14.5,
              fontWeight: FontWeight.w600,
              color: AppColors.text,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            '${CharacterRole.labelFor(character.role)} · '
            '${CharacterCategory.labelFor(character.category)}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12, color: AppColors.muted),
          ),
        ],
      ),
    );
  }
}

class _CharacterSheet extends StatelessWidget {
  const _CharacterSheet({
    required this.character,
    required this.mine,
    required this.adding,
    required this.onUse,
    required this.onOpenOwn,
  });

  final AiCharacter character;
  final bool mine;
  final bool adding;
  final VoidCallback onUse;
  final VoidCallback onOpenOwn;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.72,
        maxChildSize: 0.92,
        builder: (context, scrollController) {
          return ListView(
            controller: scrollController,
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
            children: [
              Center(
                child: Container(
                  height: 4,
                  width: 44,
                  decoration: BoxDecoration(
                    color: AppColors.line,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(14),
                    child: SizedBox(
                      height: 88,
                      width: 88,
                      child: Container(
                        color: AppColors.surfaceAlt,
                        child: character.hasPortrait
                            ? CloudflareMediaImage(
                                imageUrl: character.imageUrl,
                                fit: BoxFit.cover,
                                cacheWidth: 360,
                                error: _Initials(character: character, size: 26),
                              )
                            : _Initials(character: character, size: 26),
                      ),
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          character.name.isEmpty
                              ? 'Unnamed character'
                              : character.name,
                          style:  TextStyle(
                            fontSize: 19,
                            fontWeight: FontWeight.w600,
                            color: AppColors.text,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '${CharacterRole.labelFor(character.role)} · '
                          '${CharacterCategory.labelFor(character.category)}',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: AppColors.muted,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Row(
                          children: [
                            Icon(
                              Icons.public,
                              size: 13,
                              color: AppColors.primary.withValues(alpha: 0.32),
                            ),
                            const SizedBox(width: 4),
                            Text(
                              mine
                                  ? 'Shared by you'
                                  : 'Shared with the community',
                              style: TextStyle(
                                fontSize: 11.5,
                                color: AppColors.muted,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 18),
              if (character.description.trim().isNotEmpty)
                _Paragraph('About', character.description),
              if (character.personality.trim().isNotEmpty)
                _Paragraph('Personality', character.personality),
              if (character.appearance.trim().isNotEmpty)
                _Paragraph('Appearance', character.appearance),
              if (character.interests.isNotEmpty)
                _Paragraph('Interests', character.interests.join(' · ')),
              const SizedBox(height: 8),
              if (mine)
                OutlinedButton.icon(
                  onPressed: onOpenOwn,
                  icon: const Icon(Icons.tune, size: 18),
                  label: const Text('Open my character'),
                )
              else
                FilledButton.icon(
                  onPressed: adding ? null : onUse,
                  icon: adding
                      ? const SizedBox(
                          height: 16,
                          width: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.add, size: 18),
                  label: Text(
                    adding ? 'Adding…' : 'Use this character',
                  ),
                ),
              const SizedBox(height: 8),
              Text(
                mine
                    ? 'Sharing keeps this character yours: others get their own '
                        'copy, and taking it back removes it from Discover.'
                    : 'You get your own private copy, including the portrait and '
                        'personality. Your chats stay separate from the creator’s.',
                style: TextStyle(
                  fontSize: 11.5,
                  height: 1.45,
                  color: AppColors.muted,
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _Paragraph extends StatelessWidget {
  const _Paragraph(this.title, this.body);

  final String title;
  final String body;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style:  TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: AppColors.text,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            body,
            style: TextStyle(
              fontSize: 12.5,
              height: 1.5,
              color: AppColors.muted,
            ),
          ),
        ],
      ),
    );
  }
}

class _CategoryChip extends StatelessWidget {
  const _CategoryChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: ChoiceChip(
        label: Text(label),
        selected: selected,
        onSelected: (_) => onTap(),
        labelStyle: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: selected ? Colors.white : AppColors.muted,
        ),
        selectedColor: AppColors.primary.withValues(alpha: 0.55),
        backgroundColor: AppColors.surfaceAlt,
        showCheckmark: false,
        side: BorderSide.none,
      ),
    );
  }
}

class _Initials extends StatelessWidget {
  const _Initials({required this.character, required this.size});

  final AiCharacter character;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Text(
        character.initial,
        style: TextStyle(
          fontSize: size * 0.8,
          fontWeight: FontWeight.w600,
          color: AppColors.primary.withValues(alpha: 0.32),
        ),
      ),
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty({
    required this.icon,
    required this.title,
    required this.body,
    this.actionLabel,
    this.onAction,
  });

  final IconData icon;
  final String title;
  final String body;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 46, color: AppColors.primary.withValues(alpha: 0.16)),
            const SizedBox(height: 14),
            Text(
              title,
              textAlign: TextAlign.center,
              style:  TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: AppColors.text,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              body,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: AppColors.muted),
            ),
            if (actionLabel != null) ...[
              const SizedBox(height: 18),
              FilledButton(
                onPressed: onAction,
                child: Text(actionLabel!),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
