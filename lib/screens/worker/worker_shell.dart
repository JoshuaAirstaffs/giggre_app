import '../../core/utils/distance_units.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_firestore/cloud_firestore.dart';

import '../../core/services/sign_out_service.dart';
import '../../core/utils/go_home.dart';
import '../../features/gig_worker/presentation/gig_worker_screen.dart';
import '../../features/home/presentation/profile_tab.dart';
import '../../features/tutorial/widgets/tutorial_anchor.dart';
import '../chat/home_chat.dart';
import '../host/host_shell.dart';
import '../../features/gig_worker/presentation/saved_screen.dart';
import '../../features/hire_posts/presentation/my_hire_posts_screen.dart';
import 'package:giggre_app/features/chat/message_requests.dart';
import 'package:giggre_app/features/group_chat/group_chat_service.dart';

const _kNavActive = Color(0xFF2B6FB5);
const _kNavInactive = Color(0xFF9AA5B5);
const _kFlatBarHeight = 64.0;
// Raised Hire Me button — the worker's blue, as the host's Post Gig is gold.
const _kHireStart = Color(0xFF3B82D6);
const _kHireEnd = Color(0xFF1F5FA8);
const _kHireLabel = Color(0xFF1F5FA8);

// ─────────────────────────────────────────────────────────────────────────────
//  Worker mode nav shell — Home / Browse / Saved / Chat / Profile.
//  Pushed once from the mode-selection homepage's "Continue as Gig Worker";
//  everything below lives on the same root Navigator, so deep pushes from a
//  tab (gig details, active gig, account screens...) still render full-screen
//  above the bar, and back from those returns into the shell as usual.
// ─────────────────────────────────────────────────────────────────────────────
class WorkerShell extends StatefulWidget {
  /// False while ModeShell is showing Host mode (this stays mounted hidden).
  final bool modeActive;
  /// Switch to Host mode. Set by ModeShell; without it a HostShell page
  /// replaces this one.
  final VoidCallback? onSwitchMode;
  const WorkerShell({super.key, this.modeActive = true, this.onSwitchMode});

  @override
  State<WorkerShell> createState() => _WorkerShellState();
}

class _WorkerShellState extends State<WorkerShell> {
  int _index = 0;

  // Bumped each time the Home / Profile tab is switched to, so those
  // screens' entrance animations replay instead of only ever playing once
  // (they stay mounted the whole time via IndexedStack below).
  int _homeVisitGen = 0;
  int _profileVisitGen = 0;
  int _chatVisitGen = 0;

  void _selectTab(int i) {
    setState(() {
      if (i == 2 && _index != 2) _chatVisitGen++;
      _index = i;
      if (i == 0) _homeVisitGen++;
      if (i == 3) _profileVisitGen++;
    });
  }

  bool _hasUnreadSupport = false;
  bool _hasUnreadGig = false;
  bool _hasUnreadGroup = false;
  StreamSubscription<bool>? _groupUnreadSub;
  StreamSubscription? _supportRoomsSub;
  final List<StreamSubscription> _supportMsgSubs = [];
  StreamSubscription? _gigRoomsSub;
  final List<StreamSubscription> _gigMsgSubs = [];

  @override
  void initState() {
    super.initState();
    // Region → miles (US) or km for every distance shown (DistanceUnits).
    DistanceUnits.ensure(context);
    _listenForUnreadSupport();
    _listenForUnreadGig();
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid != null) {
      _groupUnreadSub = GroupChatService.anyUnread(uid).listen(
        (v) => mounted ? setState(() => _hasUnreadGroup = v) : null,
      );
    }
  }

  @override
  void dispose() {
    _supportRoomsSub?.cancel();
    for (final s in _supportMsgSubs) {
      s.cancel();
    }
    _gigRoomsSub?.cancel();
    _groupUnreadSub?.cancel();
    for (final s in _gigMsgSubs) {
      s.cancel();
    }
    super.dispose();
  }

  // Mirrors the same chat_rooms queries the mode-selection homepage's chat
  // badge uses, so the Chat tab dot reflects the same "unread" definition.
  void _listenForUnreadSupport() {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    _supportRoomsSub = FirebaseFirestore.instance
        .collection('chat_rooms')
        .where('userId', isEqualTo: uid)
        .where('isSupport', isEqualTo: true)
        .snapshots()
        .listen(
          (roomsSnap) {
            for (final s in _supportMsgSubs) {
              s.cancel();
            }
            _supportMsgSubs.clear();
            if (roomsSnap.docs.isEmpty) {
              if (mounted) setState(() => _hasUnreadSupport = false);
              return;
            }
            final roomUnread = <int, bool>{};
            for (var i = 0; i < roomsSnap.docs.length; i++) {
              final room = roomsSnap.docs[i];
              final sub = FirebaseFirestore.instance
                  .collection('chat_rooms')
                  .doc(room.id)
                  .collection('messages')
                  .where('isSupport', isEqualTo: true)
                  .where('hasSeen', isEqualTo: false)
                  .limit(1)
                  .snapshots()
                  .map((s) => s.docs.isNotEmpty)
                  .listen((hasUnread) {
                    roomUnread[i] = hasUnread;
                    final any = roomUnread.values.any((v) => v);
                    if (mounted) setState(() => _hasUnreadSupport = any);
                  });
              _supportMsgSubs.add(sub);
            }
          },
          onError: (e) {
            if (FirebaseAuth.instance.currentUser == null) return;
            debugPrint('[WorkerShell] support unread stream error: $e');
          },
        );
  }

  void _listenForUnreadGig() {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    _gigRoomsSub = FirebaseFirestore.instance
        .collection('chat_rooms')
        .where('participants', arrayContains: uid)
        .snapshots()
        .listen(
          (roomsSnap) {
            for (final s in _gigMsgSubs) {
              s.cancel();
            }
            _gigMsgSubs.clear();
            if (roomsSnap.docs.isEmpty) {
              if (mounted) setState(() => _hasUnreadGig = false);
              return;
            }
            final roomUnread = <int, bool>{};
            for (var i = 0; i < roomsSnap.docs.length; i++) {
              final room = roomsSnap.docs[i];
              final participants =
                  (room.data()['participants'] as List<dynamic>?) ?? [];
              final otherUid =
                  participants.firstWhere((p) => p != uid, orElse: () => '')
                      as String;
              if (otherUid.isEmpty) continue;
              // Unanswered message requests don't light the Chat badge
              if (hiddenFromInbox(room.data(), uid)) continue;
              final sub = FirebaseFirestore.instance
                  .collection('chat_rooms')
                  .doc(room.id)
                  .collection('messages')
                  .where('senderId', isEqualTo: otherUid)
                  .where('hasSeen', isEqualTo: false)
                  .limit(1)
                  .snapshots()
                  .map((s) => s.docs.isNotEmpty)
                  .listen((hasUnread) {
                    roomUnread[i] = hasUnread;
                    final any = roomUnread.values.any((v) => v);
                    if (mounted) setState(() => _hasUnreadGig = any);
                  });
              _gigMsgSubs.add(sub);
            }
          },
          onError: (e) {
            if (FirebaseAuth.instance.currentUser == null) return;
            debugPrint('[WorkerShell] gig unread stream error: $e');
          },
        );
  }

  Future<void> _performLogout() async {
    if (!mounted) return;
    await performSignOut(context);
  }

  void _switchToHost() {
    final cb = widget.onSwitchMode;
    if (cb != null) {
      cb();
      return;
    }
    Navigator.pushReplacement(
      context,
      MaterialPageRoute(builder: (_) => const HostShell()),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tabs = [
      GigWorkerScreen(
        isTabRoot: true,
        onSwitchToHost: _switchToHost,
        onGoHome: () => goToHome(context),
        animationGeneration: _homeVisitGen,
        isTabActive: _index == 0 && widget.modeActive,
        modeActive: widget.modeActive,
      ),
      SavedScreen(uid: FirebaseAuth.instance.currentUser?.uid ?? ''),
      HomeChat(showBackButton: false, visitGeneration: _chatVisitGen),
      Scaffold(
        body: ProfileTab(
          initialRole: 'worker',
          isTabRoot: true,
          onSwitchRole: _switchToHost,
          onLogout: _performLogout,
          animationGeneration: _profileVisitGen,
        ),
      ),
    ];

    final navBarHeight =
        _kFlatBarHeight + MediaQuery.of(context).padding.bottom;
    return Stack(
      children: [
        Scaffold(
          body: IndexedStack(index: _index, children: tabs),
          bottomNavigationBar: _WorkerBottomNavBar(
            currentIndex: _index,
            hasUnreadChat: _hasUnreadSupport || _hasUnreadGig || _hasUnreadGroup,
            onTap: _selectTab,
            onHireMeTap: _openHireMe,
          ),
        ),
        // Raised Hire Me button, drawn here so it can sit above the bar
        // unclipped (same as HostShell's Post Gig).
        Positioned(
          left: 0,
          right: 0,
          bottom: navBarHeight - 30,
          child: Center(child: _HireMeButton(onTap: _openHireMe)),
        ),
      ],
    );
  }

  void _openHireMe() {
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const MyHirePostsScreen()),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Raised Hire Me button — the worker's "Hi host, you can hire me" post.
// ─────────────────────────────────────────────────────────────────────────────
class _HireMeButton extends StatelessWidget {
  final VoidCallback onTap;
  const _HireMeButton({required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: 'Hire me post',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          width: 56,
          height: 56,
          padding: const EdgeInsets.all(4),
          // Ring in the screen colour, so the button looks cut into the bar.
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: Theme.of(context).scaffoldBackgroundColor,
          ),
          child: Container(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: const LinearGradient(
                colors: [_kHireStart, _kHireEnd],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
              boxShadow: [
                BoxShadow(
                  color: _kHireEnd.withValues(alpha: 0.4),
                  blurRadius: 12,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            child: const Icon(
              Icons.campaign_rounded,
              color: Colors.white,
              size: 24,
            ),
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
//  Bottom nav bar
// ─────────────────────────────────────────────────────────────────────────────
class _NavItem {
  final IconData icon;
  final String label;
  // Which tab it opens. (Home is the house button in the dashboard header.)
  final int? tab;
  const _NavItem(this.icon, this.label, this.tab);
}

const _kNavItems = [
  _NavItem(Icons.space_dashboard_outlined, 'Dashboard', 0),
  _NavItem(Icons.bookmark_outline_rounded, 'Saved', 1),
  _NavItem(Icons.chat_bubble_outline_rounded, 'Chat', 2),
  _NavItem(Icons.person_outline_rounded, 'Profile', 3),
];

class _WorkerBottomNavBar extends StatelessWidget {
  final int currentIndex;
  final bool hasUnreadChat;
  final ValueChanged<int> onTap;
  final VoidCallback onHireMeTap;

  const _WorkerBottomNavBar({
    required this.currentIndex,
    required this.hasUnreadChat,
    required this.onTap,
    required this.onHireMeTap,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: Theme.of(context).cardColor,
        border: Border(
          top: BorderSide(color: Theme.of(context).dividerColor, width: 1),
        ),
      ),
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: _kFlatBarHeight,
          child: Row(
            // Dashboard · Saved · [Hire Me] · Chat · Profile — two each side
            // of the raised button.
            children: [
              for (final (i, item) in _kNavItems.indexed) ...[
                if (i == 2) _hireMeSlot(),
                _navTab(item),
              ],
            ],
          ),
        ),
      ),
    );
  }

  // The label under the raised button; this slot and the button above it
  // act as one tap target.
  Widget _hireMeSlot() => Expanded(
    child: InkWell(
      onTap: onHireMeTap,
      child: const Column(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          SizedBox(height: 36),
          Text(
            'Hire Me',
            style: TextStyle(
              fontSize: 9,
              fontWeight: FontWeight.w700,
              color: _kHireLabel,
            ),
          ),
          SizedBox(height: 4),
        ],
      ),
    ),
  );

  Widget _navTab(_NavItem item) {
    final active = item.tab == currentIndex;
    final color = active ? _kNavActive : _kNavInactive;
    final showDot = item.tab == 2 && hasUnreadChat;

    final tab = Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Stack(
          clipBehavior: Clip.none,
          children: [
            Icon(item.icon, size: 22, color: color),
            if (showDot)
              Positioned(
                top: -2,
                right: -3,
                child: Container(
                  width: 7,
                  height: 7,
                  decoration: const BoxDecoration(
                    color: Color(0xFFFF5252),
                    shape: BoxShape.circle,
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          item.label,
          style: TextStyle(
            fontSize: 9.5,
            fontWeight: active ? FontWeight.w700 : FontWeight.w500,
            color: color,
          ),
        ),
      ],
    );

    return Expanded(
      child: InkWell(
        onTap: () => onTap(item.tab!),
        // The worker dashboard tutorial points here for
        // "Manage your skills" (Profile → My Toolchest).
        child: item.tab == 3
            ? TutorialAnchor(id: 'workerHome.profileTab', child: tab)
            : tab,
      ),
    );
  }
}
