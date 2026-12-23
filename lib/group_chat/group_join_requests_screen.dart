import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yoked_in/group_chat/group_chat_model.dart';
import 'package:yoked_in/group_chat/group_schedule_models.dart';
import 'package:yoked_in/provider/group_chat_provider.dart';
import 'package:yoked_in/theme/app_widgets.dart';
import 'package:yoked_in/widgets/user_avatar.dart';
import 'package:yoked_in/widgets/utilis.dart';

/// People who asked to join the team, with Accept and Reject.
///
/// Every member can open this page, but only admins can decide. Anyone else
/// gets a message when they try.
class GroupJoinRequestsScreen extends ConsumerStatefulWidget {
  const GroupJoinRequestsScreen({super.key, required this.group});

  final GroupModel group;

  @override
  ConsumerState<GroupJoinRequestsScreen> createState() =>
      _GroupJoinRequestsScreenState();
}

class _GroupJoinRequestsScreenState
    extends ConsumerState<GroupJoinRequestsScreen> {
  bool _busy = false;

  String get _currentUserId => FirebaseAuth.instance.currentUser?.uid ?? '';

  bool get _isAdmin {
    final live = ref.read(groupStreamProvider(widget.group.groupId)).value;
    final admins = live?.admins ?? widget.group.admins;
    return admins.contains(_currentUserId);
  }

  Future<void> _decide(GroupJoinRequest request, {required bool accept}) async {
    if (_busy) return;

    if (!_isAdmin) {
      showAppSnackbar(
        context: context,
        type: SnackbarType.error,
        description: 'Only admin(s) can Accept/Reject requests',
      );
      return;
    }

    setState(() => _busy = true);
    final service = ref.read(groupChatServiceProvider);
    final askedBy = FirebaseAuth.instance.currentUser?.displayName ?? 'Admin';
    final result = accept
        ? await service.acceptJoinRequest(request, askedByName: askedBy)
        : await service.rejectJoinRequest(request, askedByName: askedBy);
    if (!mounted) return;
    setState(() => _busy = false);

    if (result != 'success') {
      showAppSnackbar(
        context: context,
        type: SnackbarType.error,
        description: result,
      );
    } else {
      showAppSnackbar(
        context: context,
        type: SnackbarType.success,
        description: accept
            ? '${request.name} is now in the team'
            : 'Request rejected',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final requests = ref.watch(
      groupJoinRequestsProvider(widget.group.groupId),
    );

    return Scaffold(
      appBar: AppBar(
        title: const Text('Requests'),
      ),
      body: requests.when(
        data: (list) {
          if (list.isEmpty) {
            return const AppEmptyState(
              icon: Icons.person_add_alt,
              title: 'No join requests',
              message: 'New requests to join this team show here.',
            );
          }

          return ListView.separated(
            padding: const EdgeInsets.symmetric(vertical: 8),
            itemCount: list.length,
            separatorBuilder: (_, __) => const Divider(height: 1),
            itemBuilder: (context, index) {
              final request = list[index];
              return Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 10,
                ),
                child: Row(
                  children: [
                    UserAvatar(
                      photoUrl: request.photoURL,
                      radius: 22,
                      fallbackIcon: Icons.person,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            request.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          Text(
                            'Wants to join this team',
                            style: TextStyle(
                              fontSize: 12,
                              color: Colors.grey.shade600,
                            ),
                          ),
                        ],
                      ),
                    ),
                    TextButton(
                      onPressed: _busy
                          ? null
                          : () => _decide(request, accept: false),
                      child: const Text('Reject'),
                    ),
                    const SizedBox(width: 4),
                    FilledButton(
                      onPressed: _busy
                          ? null
                          : () => _decide(request, accept: true),
                      child: const Text('Accept'),
                    ),
                  ],
                ),
              );
            },
          );
        },
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) => Center(child: Text('Could not load requests: $error')),
      ),
    );
  }
}
