import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yoked_in/ai/screens/ai_universe_screen.dart';
import 'package:yoked_in/helper/navigation_helper.dart';
import 'package:yoked_in/other_screens/main_home.dart';
import 'package:yoked_in/other_screens/profile_screen.dart';
import 'package:yoked_in/provider/chat_provider.dart';
import 'package:yoked_in/provider/user_profile_provider.dart';
import 'package:yoked_in/studio/screens/studio_dashboard_screen.dart';
import 'package:yoked_in/theme/app_theme.dart';
import 'package:yoked_in/theme/app_widgets.dart';
import 'package:yoked_in/widgets/user_avatar.dart';

/// First screen a signed-in user sees.
///
/// It is only a hub: each card opens one section of the app. The chat
/// experience itself (tabs, groups, connects) still lives in [MainHomeScreen],
/// which keeps its own bottom navigation. The profile moved here, so the hub
/// is also the place where the account and logout are reached.
class HomeScreen extends ConsumerWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final displayName = FirebaseAuth.instance.currentUser?.displayName?.trim();
    final firstName = (displayName == null || displayName.isEmpty)
        ? null
        : displayName.split(' ').first;
    final profile = ref.watch(profileProvider);
    final unread = ref.watch(unreadTotalsProvider);
    final palette = context.palette;

    return Scaffold(
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 28),
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        firstName == null ? 'Welcome back' : 'Welcome back,',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                          color: palette.muted,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        firstName ?? 'Yoked In',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 26,
                          fontWeight: FontWeight.w700,
                          letterSpacing: -0.6,
                          color: palette.text,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                _ProfileShortcut(photoUrl: profile.photoUrl),
              ],
            ),
            const SizedBox(height: 22),
            GradientBanner(
              padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: palette.onHero.withValues(alpha: 0.18),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Icon(
                          Icons.bolt,
                          size: 18,
                          color: palette.onHero,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Text(
                        'Yoked In',
                        style: TextStyle(
                          fontSize: 19,
                          fontWeight: FontWeight.w700,
                          letterSpacing: -0.3,
                          color: palette.onHero,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'Chat, teams, AI and video editing.\nAll in one place.',
                    style: TextStyle(
                      fontSize: 13.5,
                      height: 1.45,
                      color: palette.onHero.withValues(alpha: 0.86),
                    ),
                  ),
                  if (unread.total > 0) ...[
                    const SizedBox(height: 14),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 11,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: palette.onHero.withValues(alpha: 0.18),
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.mark_chat_unread_outlined,
                            size: 13,
                            color: palette.onHero,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            '${unread.total} unread message${unread.total == 1 ? '' : 's'}',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: palette.onHero,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 26),
            const SectionLabel('Your workspace'),
            _SectionCard(
              icon: Icons.forum_outlined,
              title: 'Chat',
              subtitle: 'Messages, groups, calls and meeting minutes',
              accent: context.colors.primary,
              // Private chats and teams together, so nothing is missed here.
              count: unread.total,
              onTap: () => NavigationHelper.push(context, const MainHomeScreen()),
            ),
            const SizedBox(height: 12),
            _SectionCard(
              icon: Icons.auto_awesome,
              title: 'AI Universe',
              subtitle: 'Create AI characters, talk to them and make scenes',
              accent: AppTheme.violet,
              badge: 'New',
              onTap: () => NavigationHelper.push(context, const AiUniverseScreen()),
            ),
            const SizedBox(height: 12),
            _SectionCard(
              icon: Icons.movie_filter_outlined,
              title: 'Creator Editor',
              subtitle:
                  'A full editor for your videos: transitions, keyframes, '
                  'filters, text, voiceovers and MP4 export on your device',
              accent: AppTheme.sky,
              onTap: () => NavigationHelper.push(
                context,
                const StudioDashboardScreen(),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The avatar plus its caption in the top-right corner of the hub.
class _ProfileShortcut extends StatelessWidget {
  const _ProfileShortcut({required this.photoUrl});

  final String? photoUrl;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return InkWell(
      borderRadius: BorderRadius.circular(18),
      onTap: () => NavigationHelper.push(context, const ProfileScreen()),
      child: Column(
        children: [
          Container(
            padding: const EdgeInsets.all(2),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(
                color: context.colors.primary.withValues(alpha: 0.35),
                width: 1.5,
              ),
            ),
            child: UserAvatar(
              photoUrl: photoUrl,
              radius: 21,
              fallbackIcon: Icons.person,
              backgroundColor: palette.surfaceAlt,
            ),
          ),
          const SizedBox(height: 5),
          Text(
            'Profile',
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w600,
              color: palette.muted,
            ),
          ),
        ],
      ),
    );
  }
}

/// One section of the hub. It opens with a tap.
class _SectionCard extends StatelessWidget {
  const _SectionCard({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.accent,
    required this.onTap,
    this.badge,
    this.count,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final Color accent;
  final VoidCallback onTap;
  final String? badge;

  /// Number of unseen items. A pill shows when it is above zero.
  final int? count;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final unread = count ?? 0;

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
              color: accent.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(15),
            ),
            child: Icon(icon, color: accent, size: 25),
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
                          letterSpacing: -0.2,
                          color: palette.text,
                        ),
                      ),
                    ),
                    if (badge != null) ...[
                      const SizedBox(width: 8),
                      AppPill(label: badge!, color: accent, dense: true),
                    ],
                    if (unread > 0) ...[
                      const SizedBox(width: 8),
                      AppPill(
                        label: unread > 99 ? '99+' : '$unread',
                        color: palette.danger,
                        dense: true,
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 5),
                Text(
                  subtitle,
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
            child: Icon(
              Icons.chevron_right,
              size: 20,
              color: palette.muted,
            ),
          ),
        ],
      ),
    );
  }
}
