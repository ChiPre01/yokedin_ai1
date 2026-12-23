import 'dart:typed_data';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:yoked_in/auth/google_auth_service.dart';
import 'package:yoked_in/auth/user_login_screen.dart';
import 'package:yoked_in/chat/user_profile_model.dart';
import 'package:yoked_in/provider/chat_provider.dart';
import 'package:yoked_in/provider/user_list_provider.dart';
import 'package:yoked_in/provider/user_profile_provider.dart';
import 'package:yoked_in/services/cloudflare_media_service.dart';
import 'package:yoked_in/theme/app_theme.dart';
import 'package:yoked_in/theme/app_widgets.dart';
import 'package:yoked_in/widgets/utilis.dart';
import 'package:yoked_in/widgets/full_screen_image.dart';

class ProfileScreen extends ConsumerStatefulWidget {
  const ProfileScreen({super.key});

  @override
  ConsumerState<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends ConsumerState<ProfileScreen> {
  String? lastUserId;

  @override
  Widget build(BuildContext context) {
    final profile = ref.watch(profileProvider);
    final notifier = ref.read(profileProvider.notifier);
    final themeMode = ref.watch(appThemeModeProvider);
    final currentUser = FirebaseAuth.instance.currentUser;
    final palette = context.palette;

    // Refresh the profile when the signed-in user changes.
    if (currentUser?.uid != lastUserId) {
      lastUserId = currentUser?.uid;

      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          notifier.refresh();
        }
      });
    }

    if (profile.isLoading) {
      return Scaffold(
        body: Center(
          child: CircularProgressIndicator(color: context.colors.primary),
        ),
      );
    }

    final joined = profile.createdAt != null
        ? 'Joined ${DateFormat("MMM d, y").format(profile.createdAt!)}'
        : 'Joined date not available';

    return Scaffold(
      appBar: AppBar(
        title: const Text('Profile'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: () => notifier.refresh(),
            tooltip: 'Refresh profile',
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
        children: [
          GradientBanner(
            child: Row(
              children: [
                _Avatar(profile: profile, notifier: notifier),
                const SizedBox(width: 18),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        profile.name ?? 'No name',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w700,
                          letterSpacing: -0.3,
                          color: palette.onHero,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        profile.email ?? 'No email',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          color: palette.onHero.withValues(alpha: 0.82),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: palette.onHero.withValues(alpha: 0.18),
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.calendar_today_outlined,
                              size: 12,
                              color: palette.onHero.withValues(alpha: 0.9),
                            ),
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                joined,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: palette.onHero.withValues(alpha: 0.92),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 26),
          const SectionLabel('Appearance'),
          AppCard(
            padding: const EdgeInsets.fromLTRB(14, 16, 14, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      height: 38,
                      width: 38,
                      decoration: BoxDecoration(
                        color: context.colors.primary.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(11),
                      ),
                      child: Icon(
                        Icons.palette_outlined,
                        size: 20,
                        color: context.colors.primary,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Themes',
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              color: palette.text,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            themeMode.description,
                            style: TextStyle(
                              fontSize: 12.5,
                              color: palette.muted,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final mode in AppThemeMode.values) ...[
                      Expanded(
                        child: ThemeOptionTile(
                          mode: mode,
                          selected: themeMode == mode,
                          onTap: () => ref
                              .read(appThemeModeProvider.notifier)
                              .select(mode),
                        ),
                      ),
                      if (mode != AppThemeMode.values.last)
                        const SizedBox(width: 10),
                    ],
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 24),
          const SectionLabel('Account'),
          AppCard(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Column(
              children: [
                ListTile(
                  leading: const Icon(Icons.cloud_sync_outlined),
                  title: const Text('Refresh profile'),
                  subtitle: const Text('Load your latest details'),
                  trailing: const Icon(Icons.chevron_right, size: 20),
                  onTap: () => notifier.refresh(),
                ),
                const Divider(height: 1, indent: 16, endIndent: 16),
                ListTile(
                  leading: Icon(Icons.logout, color: palette.danger),
                  title: Text(
                    'Log out',
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      color: palette.danger,
                    ),
                  ),
                  subtitle: const Text('Sign out of this device'),
                  onTap: () => _logout(context),
                ),
              ],
            ),
          ),
          const SizedBox(height: 24),
          Center(
            child: Text(
              'Yoked In  •  Version 1.0.0',
              style: TextStyle(fontSize: 11.5, color: palette.muted),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _logout(BuildContext context) async {
    final shouldLogout = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Log out'),
        content: const Text('Are you sure you want to log out?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(
              'Log out',
              style: TextStyle(color: dialogContext.palette.danger),
            ),
          ),
        ],
      ),
    );

    if (shouldLogout != true) return;

    // Never leave the user stuck on an authenticated screen because a platform
    // sign-out call misbehaved.
    try {
      await FirebaseServices().signOut();
    } catch (e) {
      debugPrint('[PROFILE] Sign-out error: $e');
    }

    if (!mounted) return;

    ref.invalidate(usersProvider);
    ref.invalidate(requestsProvider);
    ref.invalidate(chatsProvider);
    ref.invalidate(searchQueryProvider);
    ref.invalidate(filteredUsersProvider);
    ref.invalidate(profileProvider);
    ref.invalidate(userListTileProvider);

    if (!context.mounted) return;

    // Show the login screen explicitly. Unwinding to the root route is not
    // enough: after a sign-in the root route is the screen pushed at that
    // moment (the hub), so the signed-out user stayed on an authenticated
    // screen.
    Navigator.of(context, rootNavigator: true).pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => const UserLoginScreen()),
      (route) => false,
    );
  }
}

/// The avatar with its camera button and the upload spinner.
class _Avatar extends StatelessWidget {
  const _Avatar({required this.profile, required this.notifier});

  final ProfileState profile;
  final ProfileNotifier notifier;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final hasPhoto = profile.photoUrl != null && profile.photoUrl!.isNotEmpty;

    return SizedBox(
      height: 88,
      width: 88,
      child: Stack(
        children: [
          GestureDetector(
            onTap: hasPhoto
                ? () => showFullScreenImage(profile.photoUrl!, context)
                : null,
            child: Container(
              height: 82,
              width: 82,
              padding: const EdgeInsets.all(3),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: palette.onHero.withValues(alpha: 0.22),
              ),
              child: ClipOval(
                child: Container(
                  color: palette.surfaceAlt,
                  child: hasPhoto
                      ? _ProfileAvatarImage(
                          key: ValueKey(profile.photoUrl),
                          url: profile.photoUrl!,
                          size: 76,
                        )
                      : Icon(
                          Icons.person,
                          size: 40,
                          color: palette.muted,
                        ),
                ),
              ),
            ),
          ),
          if (profile.isUploading)
            Positioned.fill(
              child: DecoratedBox(
                decoration: const BoxDecoration(shape: BoxShape.circle),
                child: Center(
                  child: SizedBox(
                    height: 26,
                    width: 26,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.4,
                      color: palette.onHero,
                    ),
                  ),
                ),
              ),
            ),
          Positioned(
            bottom: 0,
            right: 0,
            child: GestureDetector(
              onTap: () async {
                final success = await notifier.updateProfilePicture();

                if (!context.mounted) return;

                showAppSnackbar(
                  context: context,
                  type: success ? SnackbarType.success : SnackbarType.error,
                  description: success
                      ? 'Profile picture changed successfully!'
                      : 'Failed to update profile picture',
                );
              },
              child: Container(
                height: 28,
                width: 28,
                decoration: BoxDecoration(
                  color: palette.surface,
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: palette.onHero.withValues(alpha: 0.5),
                  ),
                ),
                child: Icon(
                  Icons.photo_camera_outlined,
                  size: 15,
                  color: context.colors.primary,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Loads Cloudflare media with Firebase authentication.
///
/// Existing Firebase Storage download URLs continue to use Image.network.
class _ProfileAvatarImage extends StatefulWidget {
  final String url;
  final double size;

  const _ProfileAvatarImage({
    super.key,
    required this.url,
    required this.size,
  });

  @override
  State<_ProfileAvatarImage> createState() => _ProfileAvatarImageState();
}

class _ProfileAvatarImageState extends State<_ProfileAvatarImage> {
  late Future<Uint8List>? _imageFuture;

  bool get _isCloudflareUrl {
    final uri = Uri.tryParse(widget.url);
    final baseUri = Uri.parse(CloudflareMediaService.baseUrl);

    return uri != null &&
        uri.scheme == 'https' &&
        uri.host == baseUri.host &&
        uri.port == baseUri.port &&
        uri.path.startsWith('/media/');
  }

  @override
  void initState() {
    super.initState();
    _loadImage();
  }

  void _loadImage() {
    if (_isCloudflareUrl) {
      _imageFuture = CloudflareMediaService.instance.downloadMedia(widget.url);
    } else {
      _imageFuture = null;
    }
  }

  @override
  void didUpdateWidget(covariant _ProfileAvatarImage oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (oldWidget.url != widget.url) {
      _loadImage();
    }
  }

  @override
  Widget build(BuildContext context) {
    // Decode only as many pixels as the avatar is drawn at.
    final cacheWidth = (widget.size * MediaQuery.devicePixelRatioOf(context))
        .round()
        .clamp(32, 1024);

    if (!_isCloudflareUrl) {
      return Image.network(
        widget.url,
        width: widget.size,
        height: widget.size,
        fit: BoxFit.cover,
        cacheWidth: cacheWidth,
        errorBuilder: (context, error, stackTrace) {
          return _buildFallback(context);
        },
      );
    }

    final cachedBytes =
        CloudflareMediaService.instance.getCachedImage(widget.url);
    if (cachedBytes != null) {
      return Image.memory(
        cachedBytes,
        width: widget.size,
        height: widget.size,
        fit: BoxFit.cover,
        cacheWidth: cacheWidth,
        gaplessPlayback: true,
        errorBuilder: (context, error, stackTrace) => _buildFallback(context),
      );
    }

    return FutureBuilder<Uint8List>(
      future: _imageFuture,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return SizedBox(
            width: widget.size,
            height: widget.size,
            child: const Center(
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          );
        }

        if (snapshot.hasError || !snapshot.hasData) {
          return _buildFallback(context);
        }

        return Image.memory(
          snapshot.data!,
          width: widget.size,
          height: widget.size,
          fit: BoxFit.cover,
          cacheWidth: cacheWidth,
          gaplessPlayback: true,
          errorBuilder: (context, error, stackTrace) {
            return _buildFallback(context);
          },
        );
      },
    );
  }

  Widget _buildFallback(BuildContext context) {
    return SizedBox(
      width: widget.size,
      height: widget.size,
      child: Center(
        child: Icon(
          Icons.person,
          size: widget.size * 0.45,
          color: context.palette.muted,
        ),
      ),
    );
  }
}
