import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yoked_in/group_chat/create_group_screen.dart';
import 'package:yoked_in/group_chat/group_chat_model.dart';
import 'package:yoked_in/group_chat/group_chat_screen.dart';
import 'package:yoked_in/helper/time_format.dart';
import 'package:yoked_in/provider/group_chat_provider.dart';
import 'package:yoked_in/theme/app_theme.dart';
import 'package:yoked_in/theme/app_widgets.dart';
import 'package:yoked_in/widgets/user_avatar.dart';
import 'package:yoked_in/widgets/utilis.dart';

class GroupScreen extends ConsumerStatefulWidget {
  const GroupScreen({super.key});

  @override
  ConsumerState<GroupScreen> createState() => _GroupScreenState();
}

class _GroupScreenState extends ConsumerState<GroupScreen> {
  final _searchController = TextEditingController();
  Timer? _searchDebounce;
  String _query = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.invalidate(groupsProvider);
    });
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _onRefresh() async {
    ref.invalidate(groupsProvider);
    await Future.delayed(const Duration(milliseconds: 500));
  }

  void _onSearchChanged(String value) {
    _searchDebounce?.cancel();
    // Wait a moment so one letter does not start a request per keystroke.
    _searchDebounce = Timer(const Duration(milliseconds: 300), () {
      if (!mounted) return;
      setState(() => _query = value.trim());
    });
  }

  @override
  Widget build(BuildContext context) {
    final groups = ref.watch(groupsProvider);
    final currentUserId = FirebaseAuth.instance.currentUser?.uid ?? '';
    final palette = context.palette;

    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: false,
        title: const Text('Teams'),
        actions: [
          IconButton(
            tooltip: 'Create a team',
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (context) => const CreateGroupScreen(),
              ),
            ),
            icon: const Icon(Icons.group_add_outlined),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 2, 16, 10),
            child: TextField(
              controller: _searchController,
              onChanged: _onSearchChanged,
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                hintText: 'Search teams to join',
                prefixIcon: const Icon(Icons.search, size: 20),
                suffixIcon: _searchController.text.isEmpty
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.close, size: 18),
                        onPressed: () {
                          _searchController.clear();
                          _onSearchChanged('');
                        },
                      ),
              ),
            ),
          ),
          Expanded(
            child: _query.isEmpty
                ? _buildMyTeams(groups, currentUserId)
                : _buildSearchResults(),
          ),
        ],
      ),
      // Keeps the team list one tap away when it grows long.
      floatingActionButton: _query.isEmpty
          ? FloatingActionButton.extended(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (context) => const CreateGroupScreen()),
              ),
              icon: const Icon(Icons.add),
              label: const Text('New team'),
              elevation: 2,
              foregroundColor: context.colors.onPrimary,
              backgroundColor: context.colors.primary,
            )
          : null,
      floatingActionButtonLocation: FloatingActionButtonLocation.endFloat,
      // The list keeps clear of the floating button.
      resizeToAvoidBottomInset: true,
      backgroundColor: palette.background,
    );
  }

  Widget _buildSearchResults() {
    final results = ref.watch(groupSearchProvider(_query));

    return results.when(
      data: (matches) {
        if (matches.isEmpty) {
          return ListView(
            padding: const EdgeInsets.only(top: 60),
            children: [
              AppEmptyState(
                icon: Icons.search_off,
                title: 'No team matches "$_query"',
                message: 'Check the spelling, or create the team yourself.',
              ),
            ],
          );
        }

        return ListView.builder(
          padding: const EdgeInsets.fromLTRB(14, 4, 14, 24),
          itemCount: matches.length,
          itemBuilder: (context, index) {
            final group = matches[index];
            return Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: AppCard(
                padding: EdgeInsets.zero,
                child: _JoinTeamTile(group: group),
              ),
            );
          },
        );
      },
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (error, _) => Center(child: Text('Search failed: $error')),
    );
  }

  Widget _buildMyTeams(
    AsyncValue<List<GroupModel>> groups,
    String currentUserId,
  ) {
    final palette = context.palette;

    return RefreshIndicator(
      onRefresh: _onRefresh,
      child: groups.when(
        data: (groupList) {
          if (groupList.isEmpty) {
            return ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.only(top: 60),
              children: const [
                AppEmptyState(
                  icon: Icons.groups_outlined,
                  title: 'No teams yet',
                  message:
                      'Create a team, or search above for a team to join.',
                ),
              ],
            );
          }

          return ListView.builder(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(14, 4, 14, 96),
            itemCount: groupList.length,
            itemBuilder: (context, index) {
              final group = groupList[index];

              // Get unread count for current user
              final unreadCount = group.getUnreadCount(currentUserId);
              final hasUnread = unreadCount > 0;

              return Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: AppCard(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 12,
                  ),
                  color: hasUnread
                      ? context.colors.primary.withValues(alpha: 0.05)
                      : null,
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (context) => GroupChatScreen(group: group),
                    ),
                  ),
                  child: Row(
                    children: [
                      UserAvatar(
                        photoUrl: group.groupPhotoURL,
                        radius: 23,
                        fallbackIcon: Icons.groups,
                      ),
                      const SizedBox(width: 13),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              group.groupName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 15.5,
                                fontWeight:
                                    hasUnread ? FontWeight.w700 : FontWeight.w600,
                                color: palette.text,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              group.lastMessage.isNotEmpty
                                  ? group.lastMessage
                                  : '${group.members.length} members',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12.5,
                                color: hasUnread
                                    ? palette.text
                                    : palette.muted,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 10),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          if (group.lastMessageTime != null)
                            Text(
                              formatTime(group.lastMessageTime!),
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w500,
                                color: hasUnread
                                    ? context.colors.primary
                                    : palette.muted,
                              ),
                            ),
                          const SizedBox(height: 6),
                          if (hasUnread)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2,
                              ),
                              constraints:
                                  const BoxConstraints(minWidth: 20),
                              decoration: BoxDecoration(
                                color: context.colors.primary,
                                borderRadius: BorderRadius.circular(20),
                              ),
                              child: Text(
                                unreadCount > 99 ? '99+' : '$unreadCount',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  color: context.colors.onPrimary,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            )
                          else
                            const SizedBox(height: 18),
                        ],
                      ),
                    ],
                  ),
                ),
              );
            },
          );
        },
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) => ListView(
          children: [
            const SizedBox(height: 90),
            AppEmptyState(
              icon: Icons.wifi_off_outlined,
              title: 'Could not load teams',
              message: '$error',
              action: FilledButton.tonal(
                onPressed: _onRefresh,
                child: const Text('Try again'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// One team in the search results, with the button that asks to join it.
class _JoinTeamTile extends ConsumerStatefulWidget {
  const _JoinTeamTile({required this.group});

  final GroupModel group;

  @override
  ConsumerState<_JoinTeamTile> createState() => _JoinTeamTileState();
}

class _JoinTeamTileState extends ConsumerState<_JoinTeamTile> {
  bool _requested = false;
  bool _sending = false;

  @override
  void initState() {
    super.initState();
    // A request sent in an earlier visit must still show as "Requested".
    ref
        .read(groupChatServiceProvider)
        .hasPendingJoinRequest(widget.group.groupId)
        .then((pending) {
      if (mounted) setState(() => _requested = pending);
    });
  }

  Future<void> _join() async {
    setState(() => _sending = true);
    final result = await ref
        .read(groupChatServiceProvider)
        .sendJoinRequest(widget.group.groupId);
    if (!mounted) return;
    setState(() {
      _sending = false;
      if (result == 'success') _requested = true;
    });

    showAppSnackbar(
      context: context,
      type: result == 'success' ? SnackbarType.success : SnackbarType.error,
      description: result == 'success'
          ? 'Request sent to ${widget.group.groupName}'
          : result,
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(
        children: [
          UserAvatar(
            photoUrl: widget.group.groupPhotoURL,
            radius: 22,
            fallbackIcon: Icons.groups,
          ),
          const SizedBox(width: 13),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  widget.group.groupName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: palette.text,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  '${widget.group.members.length} members',
                  style: TextStyle(fontSize: 12.5, color: palette.muted),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (_requested)
            const AppPill(label: 'Requested', icon: Icons.schedule)
          else
            FilledButton.tonal(
              onPressed: _sending ? null : _join,
              style: FilledButton.styleFrom(
                minimumSize: const Size(0, 38),
                padding: const EdgeInsets.symmetric(horizontal: 16),
                textStyle: const TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
              child: _sending
                  ? const SizedBox(
                      height: 14,
                      width: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('Join'),
            ),
        ],
      ),
    );
  }
}
