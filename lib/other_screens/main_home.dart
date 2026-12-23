import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yoked_in/chat/chat_list.dart';
import 'package:yoked_in/group_chat/group_screen.dart';
import 'package:yoked_in/other_screens/home_screen.dart';
import 'package:yoked_in/other_screens/user_list_screen.dart';
import 'package:yoked_in/provider/chat_provider.dart';
import 'package:yoked_in/provider/group_chat_provider.dart';
import 'package:yoked_in/theme/app_theme.dart';

class MainHomeScreen extends ConsumerStatefulWidget {
  const MainHomeScreen({super.key});

  @override
  ConsumerState<MainHomeScreen> createState() => _MainHomeScreenState();
}

class _MainHomeScreenState extends ConsumerState<MainHomeScreen>
    with WidgetsBindingObserver {
  int _currentIndex = 0;
  // bool _hasInitialized = false;
  // Screens for each tab
  final List<Widget> _screens = [
    const ChatListScreen(),
    const GroupScreen(),
    const UsersListScreen(),
    const HomeScreen(),
  ];

  @override
  void initState() {
    super.initState();
    // Observe app lifecycle events (resumed, paused, etc.)
    WidgetsBinding.instance.addObserver(this);
    // Setup Firestore user doc & online status
    _initializeUserSessionInBackground();
  }

  @override
  void dispose() {
    // Stop observing app lifecycle when screen is disposed
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // // ✅ Initialize user session and ensure user document exists in Firestore
  // Future<void> _initializeUserSession() async {
  //   final user = FirebaseAuth.instance.currentUser;
  //   if (user == null) return;

  //   try {
  //     // Ensure user document exists in Firestore
  //     final userDoc = FirebaseFirestore.instance
  //         .collection('users')
  //         .doc(user.uid);
  //     final docSnapshot = await userDoc.get();

  //     if (!docSnapshot.exists) {
  //       // Create user document if it doesn't exist
  //       await userDoc.set({
  //         'uid': user.uid,
  //         'name': user.displayName ?? 'User',
  //         'email': user.email ?? '',
  //         'photoURL': user.photoURL,
  //         'provider': user.providerData.isNotEmpty
  //             ? (user.providerData.first.providerId == 'google.com'
  //                   ? 'google'
  //                   : 'email')
  //             : 'email',
  //         'isOnline': true,
  //         'lastSeen': FieldValue.serverTimestamp(),
  //         'createdAt': FieldValue.serverTimestamp(),
  //       });
  //     } else {
  //       // Update online status for existing user
  //       await userDoc.update({
  //         'isOnline': true,
  //         'lastSeen': FieldValue.serverTimestamp(),
  //       });
  //     }

  //     // Force provider refresh after setup
  //     if (mounted) {
  //       await Future.delayed(const Duration(milliseconds: 500));
  //       ref.invalidate(usersProvider);
  //       ref.invalidate(requestsProvider);
  //       ref.invalidate(chatsProvider);

  //       setState(() {
  //         _hasInitialized = true; // Mark setup as complete
  //       });
  //     }
  //   } catch (e) {
  //     print('Error initializing user session: $e');
  //     if (mounted) {
  //       setState(() {
  //         // Still mark as complete (so app doesn’t hang)
  //         _hasInitialized = true;
  //       });
  //     }
  //   }
  // }

  // ✅ Run initialization in background without blocking
  Future<void> _initializeUserSessionInBackground() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return;

    try {
      final userDoc = FirebaseFirestore.instance
          .collection('users')
          .doc(user.uid);

      // Add timeout to prevent hanging
      final docSnapshot = await userDoc.get().timeout(
        const Duration(seconds: 5),
        onTimeout: () => throw TimeoutException('Firestore timeout'),
      );

      if (!docSnapshot.exists) {
        await userDoc
            .set({
              'uid': user.uid,
              'name': user.displayName ?? 'User',
              'email': user.email ?? '',
              'photoURL': user.photoURL,
              'provider': user.providerData.isNotEmpty
                  ? (user.providerData.first.providerId == 'google.com'
                        ? 'google'
                        : 'email')
                  : 'email',
              'isOnline': true,
              'lastSeen': FieldValue.serverTimestamp(),
              'createdAt': FieldValue.serverTimestamp(),
            })
            .timeout(const Duration(seconds: 5));
      } else {
        await userDoc
            .update({
              'isOnline': true,
              'lastSeen': FieldValue.serverTimestamp(),
            })
            .timeout(const Duration(seconds: 5));
      }

      // Refresh providers after initialization completes
      if (mounted) {
        await Future.delayed(const Duration(milliseconds: 300));
        ref.invalidate(usersProvider);
        ref.invalidate(requestsProvider);
        ref.invalidate(chatsProvider);
        ref.invalidate(groupsProvider);
      }
    } catch (e) {
      print('Error initializing user session: $e');
      // Don't block UI - continue anyway
    }
  }

  // ✅ Lifecycle changes: update Firestore online/offline status
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final user = FirebaseAuth.instance.currentUser;
    if (user != null) {
      switch (state) {
        case AppLifecycleState.resumed:
          // App in foreground → mark user online
          _updateOnlineStatus(true);
          // Refresh providers when app resumes
          if (mounted) {
            ref.invalidate(usersProvider);
            ref.invalidate(requestsProvider);
            ref.invalidate(chatsProvider);
            ref.invalidate(groupsProvider);
          }
          break;
        case AppLifecycleState.paused:
        case AppLifecycleState.detached:
          // App in background/closed → mark user offline
          _updateOnlineStatus(false);
          break;
        default:
          break;
      }
    }
  }

  // ✅ Update user online status in Firestore
  Future<void> _updateOnlineStatus(bool isOnline) async {
    final user = FirebaseAuth.instance.currentUser;
    if (user != null) {
      try {
        await FirebaseFirestore.instance
            .collection('users')
            .doc(user.uid)
            .update({
              'isOnline': isOnline,
              'lastSeen': FieldValue.serverTimestamp(),
            });
      } catch (e) {
        print('Error updating online status: $e');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    // Show loading until initialization is complete
    // if (!_hasInitialized) {
    //   return const Scaffold(
    //     body: Center(
    //       child: Column(
    //         mainAxisAlignment: MainAxisAlignment.center,
    //         children: [
    //           CircularProgressIndicator(),
    //           SizedBox(height: 16),
    //           Text('Setting up your account...'),
    //         ],
    //       ),
    //     ),
    //   );
    // }
    // The badges stay until the user reads the chat or the team.
    final unread = ref.watch(unreadTotalsProvider);

    final palette = context.palette;

    return Scaffold(
      body: _screens[_currentIndex],
      bottomNavigationBar: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: palette.line)),
        ),
        child: NavigationBar(
          selectedIndex: _currentIndex,
          onDestinationSelected: (index) {
            setState(() => _currentIndex = index);
            // Refresh providers when switching tabs
            if (index == 1) {
              // Groups tab
              ref.invalidate(groupsProvider);
            } else if (index == 2) {
              // Users tab
              ref.invalidate(usersProvider);
            } else if (index == 0) {
              // Chats tab
              ref.invalidate(chatsProvider);
            }
          },
          destinations: [
            NavigationDestination(
              icon: _BadgeIcon(
                icon: Icons.forum_outlined,
                count: unread.privateChats,
              ),
              selectedIcon: _BadgeIcon(
                icon: Icons.forum,
                count: unread.privateChats,
              ),
              label: 'Chats',
            ),
            NavigationDestination(
              icon: _BadgeIcon(
                icon: Icons.groups_outlined,
                count: unread.teams,
              ),
              selectedIcon: _BadgeIcon(
                icon: Icons.groups,
                count: unread.teams,
              ),
              label: 'Teams',
            ),
            const NavigationDestination(
              icon: Icon(Icons.person_search_outlined),
              selectedIcon: Icon(Icons.person_search),
              label: 'Explore',
            ),
            const NavigationDestination(
              icon: Icon(Icons.home_outlined),
              selectedIcon: Icon(Icons.home),
              label: 'Home',
            ),
          ],
        ),
      ),
    );
  }
}

/// A bottom navigation icon with its unread counter on top.
class _BadgeIcon extends StatelessWidget {
  const _BadgeIcon({required this.icon, required this.count});

  final IconData icon;
  final int count;

  @override
  Widget build(BuildContext context) {
    return Badge(
      isLabelVisible: count > 0,
      backgroundColor: context.palette.danger,
      textColor: Colors.white,
      label: Text(count > 99 ? '99+' : '$count'),
      child: Icon(icon),
    );
  }
}
