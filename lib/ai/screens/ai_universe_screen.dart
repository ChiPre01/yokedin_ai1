import 'package:flutter/material.dart';
import 'package:yoked_in/ai/characters/chat/character_chat_list_screen.dart';
import 'package:yoked_in/ai/characters/characters_screen.dart';
import 'package:yoked_in/ai/characters/discover_screen.dart';
import 'package:yoked_in/ai/movies/screens/movie_studio_screen.dart';
import 'package:yoked_in/helper/navigation_helper.dart';
import 'package:yoked_in/theme/app_theme.dart';
import 'package:yoked_in/theme/app_widgets.dart';

/// Entry point of the AI Universe section.
///
/// Characters and Interaction are active today; the other pillars are shown
/// as the plan they are, in the order they will be built.
class AiUniverseScreen extends StatelessWidget {
  const AiUniverseScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;

    return Scaffold(
      backgroundColor: palette.background,
      appBar: AppBar(title: const Text('AI Universe')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 28),
        children: [
          GradientBanner(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      height: 42,
                      width: 42,
                      decoration: BoxDecoration(
                        color: palette.onHero.withValues(alpha: 0.18),
                        borderRadius: BorderRadius.circular(13),
                      ),
                      child: Icon(
                        Icons.auto_awesome,
                        color: palette.onHero,
                        size: 22,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        'Create. Interact. Imagine. Produce.',
                        style: TextStyle(
                          fontSize: 17,
                          height: 1.3,
                          fontWeight: FontWeight.w700,
                          color: palette.onHero,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Text(
                  'A world where you build AI characters and use them for '
                  'company, learning, entertainment and content creation.',
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.45,
                    color: palette.onHero.withValues(alpha: 0.86),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 24),
          const SectionLabel('Build and talk'),
          _UniverseTile(
            icon: Icons.person_pin_circle_outlined,
            title: 'Characters',
            description:
                'Describe a character and AI builds them: a companion, a '
                'tutor, a musician. Keep the same face and personality.',
            onTap: () =>
                NavigationHelper.push(context, const CharactersScreen()),
          ),
          const SizedBox(height: 12),
          _UniverseTile(
            icon: Icons.forum_outlined,
            title: 'Interaction',
            description:
                'Chat with the AI characters you created. Pick up right '
                'where you left off.',
            onTap: () => NavigationHelper.push(
              context,
              const CharacterChatListScreen(),
            ),
          ),
          const SizedBox(height: 24),
          const SectionLabel('Create and explore'),
          _UniverseTile(
            icon: Icons.movie_creation_outlined,
            title: 'Storyteller Studio',
            description:
                'Turn your characters into a short animated story: AI writes '
                'the screenplay and scenes, then it is rendered on your own '
                'device and saved to your gallery or downloads.',
            onTap: () =>
                NavigationHelper.push(context, const MovieStudioScreen()),
          ),
          const SizedBox(height: 12),
          _UniverseTile(
            icon: Icons.explore_outlined,
            title: 'Discover',
            description:
                'Browse characters other creators have shared, and use any of '
                'them as your own. Share a character from its own screen to '
                'put it in front of the community.',
            onTap: () =>
                NavigationHelper.push(context, const DiscoverScreen()),
          ),
        ],
      ),
    );
  }
}

class _UniverseTile extends StatelessWidget {
  const _UniverseTile({
    required this.icon,
    required this.title,
    required this.description,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String description;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final scheme = context.colors;

    return AppCard(
      onTap: onTap,
      padding: const EdgeInsets.all(16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            height: 50,
            width: 50,
            decoration: BoxDecoration(
              color: scheme.primary.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Icon(icon, color: scheme.primary, size: 26),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: palette.text,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    const AppPill(label: 'Ready', dense: true),
                  ],
                ),
                const SizedBox(height: 5),
                Text(
                  description,
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.4,
                    color: palette.muted,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Icon(Icons.chevron_right, color: palette.muted, size: 20),
          ),
        ],
      ),
    );
  }
}
