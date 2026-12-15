import 'dart:async';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:grid_frontend/providers/selected_subscreen_provider.dart';
import 'package:grid_frontend/providers/user_location_provider.dart';
import 'package:grid_frontend/providers/selected_user_provider.dart';
import 'package:grid_frontend/services/in_app_notifier.dart';
import 'package:grid_frontend/services/local_geocoder.dart';
import 'package:grid_frontend/services/room_service.dart';
import 'package:grid_frontend/repositories/user_repository.dart';
import 'package:grid_frontend/models/contact_display.dart';
import 'package:grid_frontend/utilities/time_ago_formatter.dart';
import 'package:grid_frontend/l10n/l10n.dart';
import 'package:grid_frontend/utilities/utils.dart' as utils;
import 'package:grid_frontend/styles/tokens.dart';
import 'package:grid_frontend/styles/grid_colors.dart';
import 'package:grid_frontend/widgets/grid/grid_avatar.dart';
import 'package:grid_frontend/widgets/grid/grid_mono.dart';
import 'package:grid_frontend/widgets/grid/grid_segmented.dart';
import 'package:grid_frontend/widgets/grid/grid_contact_row.dart';
import 'package:grid_frontend/widgets/grid/sharing_row_state.dart';
import 'package:grid_frontend/widgets/grid/grid_button.dart';
import 'user_avatar_bloc.dart';
import '../blocs/contacts/contacts_bloc.dart';
import '../blocs/contacts/contacts_event.dart';
import '../blocs/contacts/contacts_state.dart';
import '../blocs/avatar/avatar_bloc.dart';
import '../blocs/avatar/avatar_state.dart';
import 'contact_profile_modal.dart';
import 'add_friend_modal.dart';
import 'location_history_modal.dart';
import 'package:grid_frontend/services/user_service.dart';
import 'package:grid_frontend/services/sharing_state_notifier.dart';
import 'package:grid_frontend/blocs/groups/groups_bloc.dart';
import 'package:grid_frontend/models/sharing_preferences.dart';
import 'package:grid_frontend/repositories/sharing_preferences_repository.dart';
import 'package:grid_frontend/services/sync_manager.dart';
import 'package:grid_frontend/services/contact_sheet_controller.dart';
import 'package:grid_frontend/blocs/map/map_bloc.dart';
import 'package:grid_frontend/blocs/map/map_event.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:share_plus/share_plus.dart';
import '../screens/settings/linked_agents_screen.dart';
import 'package:flutter/services.dart';

class ContactsSubscreen extends StatefulWidget {
  final ScrollController scrollController;
  final RoomService roomService;
  final UserRepository userRepository;
  final SharingPreferencesRepository sharingPreferencesRepository;

  const ContactsSubscreen({
    required this.scrollController,
    required this.roomService,
    required this.userRepository,
    required this.sharingPreferencesRepository,
    Key? key,
  }) : super(key: key);

  @override
  ContactsSubscreenState createState() => ContactsSubscreenState();
}

class ContactsSubscreenState extends State<ContactsSubscreen> with TickerProviderStateMixin {
  Timer? _timer;
  bool _isRefreshing = false;
  late AnimationController _dotsAnimationController;
  late Animation<int> _dotsAnimation;
  late AnimationController _checkmarkAnimationController;
  late Animation<double> _checkmarkScaleAnimation;
  late Animation<double> _checkmarkFadeAnimation;
  bool _showCheckmark = false;
  bool _syncJustCompleted = false;
  SyncState? _previousSyncState;
  bool _hasShownInitialLoading = false;

  final Map<String, String?> _placeCache = {};
  final Set<String> _placeInflight = {};

  final Map<String, SharingRowState> _sharingState = {};
  bool _hasScheduledWindows = false;
  Timer? _windowTicker;
  int _sharingRecomputeSeq = 0;
  SharingPreferencesRepository? _prefsRepo;
  UserService? _userService;

  @override
  void initState() {
    super.initState();
    context.read<ContactsBloc>().add(LoadContacts());

    // Initialize animation for syncing dots
    _dotsAnimationController = AnimationController(
      duration: const Duration(milliseconds: 1500),
      vsync: this,
    )..repeat();

    _dotsAnimation = IntTween(begin: 0, end: 3).animate(
      CurvedAnimation(
        parent: _dotsAnimationController,
        curve: Curves.easeInOut,
      ),
    );

    // Initialize checkmark animation
    _checkmarkAnimationController = AnimationController(
      duration: const Duration(milliseconds: 800),
      vsync: this,
    );

    _checkmarkScaleAnimation = Tween<double>(
      begin: 0.0,
      end: 1.0,
    ).animate(CurvedAnimation(
      parent: _checkmarkAnimationController,
      curve: Curves.elasticOut,
    ));

    _checkmarkFadeAnimation = Tween<double>(
      begin: 1.0,
      end: 0.0,
    ).animate(CurvedAnimation(
      parent: _checkmarkAnimationController,
      curve: const Interval(0.6, 1.0, curve: Curves.easeOut),
    ));

    _timer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted && !_isRefreshing) {
        _refreshContacts();
      }
    });


    WidgetsBinding.instance.addPostFrameCallback((_) {
      _onSubscreenSelected('contacts');
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final repo = context.read<SharingPreferencesRepository>();
    final user = context.read<UserService>();
    if (repo != _prefsRepo) {
      _prefsRepo?.removeListener(_recomputeSharing);
      _prefsRepo = repo;
      _prefsRepo!.addListener(_recomputeSharing);
    }
    _userService = user;
    _recomputeSharing();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _windowTicker?.cancel();
    _prefsRepo?.removeListener(_recomputeSharing);
    _dotsAnimationController.dispose();
    _checkmarkAnimationController.dispose();
    super.dispose();
  }

  void _ensureWindowTicker() {
    if (_hasScheduledWindows && _windowTicker == null) {
      _windowTicker =
          Timer.periodic(const Duration(seconds: 30), (_) => _recomputeSharing());
    } else if (!_hasScheduledWindows && _windowTicker != null) {
      _windowTicker?.cancel();
      _windowTicker = null;
    }
  }

  Future<void> _recomputeSharing() async {
    final repo = _prefsRepo;
    final user = _userService;
    if (repo == null || user == null) return;
    final state = context.read<ContactsBloc>().state;
    if (state is! ContactsLoaded) return;
    final seq = ++_sharingRecomputeSeq;
    final globallyPaused =
        context.read<SharingStateNotifier>().isPaused;
    final next = <String, SharingRowState>{};
    bool anyScheduled = false;
    final results = await Future.wait(state.contacts.map((c) async {
      final inWindowF = user.isInSharingWindow(c.userId);
      final prefsF = repo.getSharingPreferences(c.userId, 'user').then(
            (p) async => p ?? await repo.getSharingPreferences(c.userId, 'contact'),
          );
      final inWindow = await inWindowF;
      final prefs = await prefsF;
      return _ContactSharingResult(c.userId, inWindow, prefs);
    }));
    for (final r in results) {
      if (r.prefs != null && !r.prefs!.activeSharing) anyScheduled = true;
      if (globallyPaused) {
        next[r.userId] = SharingRowState.off;
      } else if (r.inWindow) {
        next[r.userId] = SharingRowState.active;
      } else {
        final hasScheduled = r.prefs?.shareWindows
                    ?.any((w) => w.isActive == true) ==
                true &&
            r.prefs?.activeSharing == false;
        next[r.userId] = hasScheduled
            ? SharingRowState.scheduledOut
            : SharingRowState.off;
      }
    }
    if (!mounted || seq != _sharingRecomputeSeq) return;
    setState(() {
      _sharingState
        ..clear()
        ..addAll(next);
      _hasScheduledWindows = anyScheduled;
    });
    _ensureWindowTicker();
  }

  Future<void> _refreshContacts() async {
    _isRefreshing = true;
    try {
      context.read<ContactsBloc>().add(RefreshContacts());
      // Wait a short duration to prevent debounce
      await Future.delayed(const Duration(seconds: 2));
    } finally {
      _isRefreshing = false;
    }
  }


  void _onSubscreenSelected(String subscreen) {
    Provider.of<SelectedSubscreenProvider>(context, listen: false)
        .setSelectedSubscreen(subscreen);
  }

  /// Tap-on-contact handler. Centers the underlying map on the
  /// contact (zoom unchanged — drawer-tap intent is "show me on the
  /// map I'm already looking at," not "zoom me in to a specific
  /// place"; that's reserved for marker-tap). The profile sheet is
  /// rendered by MapTab inside its own Stack so the map underneath
  /// stays interactive while the sheet is up.
  void _openContactSheet(ContactDisplay contact) {
    if (contact.isAgent) {
      Navigator.push(context, MaterialPageRoute(builder: (_) => const LinkedAgentsScreen()));
      return;
    }
    // Just nudge the camera center; preserve the user's current zoom.
    context.read<MapBloc>().add(MapMoveToUser(contact.userId));
    ContactSheetController.instance.open(contact);
  }

  void _showOptionsDialog(ContactDisplay contact) =>
      _openContactSheet(contact);

  List<ContactDisplay> _getContactsWithCurrentLocation(
      List<ContactDisplay> contacts,
      UserLocationProvider locationProvider) {
    // Create a list with both the formatted time and the actual timestamp for sorting
    final contactsWithTimestamp = contacts.map((contact) {
      final lastSeenTimestamp = locationProvider.getLastSeen(contact.userId);
      final formattedLastSeen = TimeAgoFormatter.format(lastSeenTimestamp);
      DateTime? lastUpdateAt;
      if (lastSeenTimestamp != null) {
        try {
          lastUpdateAt = DateTime.parse(lastSeenTimestamp).toLocal();
        } catch (_) {}
      }

      return {
        'contact': ContactDisplay(
          userId: contact.userId,
          displayName: contact.displayName,
          avatarUrl: contact.avatarUrl,
          lastSeen: formattedLastSeen,
          lastUpdateAt: lastUpdateAt,
          membershipStatus: contact.membershipStatus,
          isAgent: contact.isAgent,
        ),
        'timestamp': lastSeenTimestamp,
      };
    }).toList();

    // Sort by timestamp (most recent first)
    contactsWithTimestamp.sort((a, b) {
      final timestampA = a['timestamp'] as String?;
      final timestampB = b['timestamp'] as String?;

      // Handle null timestamps (put them at the end)
      if (timestampA == null && timestampB == null) return 0;
      if (timestampA == null) return 1;
      if (timestampB == null) return -1;

      // Parse and compare timestamps
      try {
        final dateA = DateTime.parse(timestampA);
        final dateB = DateTime.parse(timestampB);
        return dateB.compareTo(dateA); // Descending order (most recent first)
      } catch (e) {
        // If parsing fails, treat as equal
        return 0;
      }
    });

    // Return only the sorted ContactDisplay objects
    return contactsWithTimestamp
        .map((item) => item['contact'] as ContactDisplay)
        .toList();
  }

  // Section bucket — invites get their own; everyone else splits on
  // freshness (live+stale ⇒ "sharing now", idle ⇒ "offline"). The dot
  // color carries the live/stale distinction within "sharing now".
  _ContactBucket _bucketFor(ContactDisplay c) {
    if (c.membershipStatus == 'invite') return _ContactBucket.invited;
    final s = statusFromLastUpdate(c.lastUpdateAt);
    if (s == GridAvatarStatus.live || s == GridAvatarStatus.stale) {
      return _ContactBucket.sharingNow;
    }
    return _ContactBucket.offline;
  }

  GridAvatarStatus _avatarStatusFor(ContactDisplay c) {
    if (c.membershipStatus == 'invite') return GridAvatarStatus.idle;
    return statusFromLastUpdate(c.lastUpdateAt);
  }

  String _placeKey(double lat, double lng) {
    final a = (lat * 1000).round();
    final b = (lng * 1000).round();
    return '$a,$b';
  }

  void _ensurePlaceFor(double lat, double lng) {
    final key = _placeKey(lat, lng);
    if (_placeCache.containsKey(key) || _placeInflight.contains(key)) return;
    _placeInflight.add(key);
    LocalGeocoder.instance.lookup(lat, lng).then((name) {
      if (!mounted) return;
      setState(() {
        _placeCache[key] = name;
        _placeInflight.remove(key);
      });
    }).catchError((_) {
      if (!mounted) return;
      _placeCache[key] = null;
      _placeInflight.remove(key);
    });
  }

  String? _cachedPlace(double lat, double lng) {
    return _placeCache[_placeKey(lat, lng)];
  }

  /// Age of a contact's last update, or null when TimeAgoFormatter would
  /// show "Offline" (no timestamp, a future one, or a week or older).
  Duration? _lastSeenAge(ContactDisplay c) {
    final at = c.lastUpdateAt;
    if (at == null) return null;
    final now = DateTime.now();
    if (at.isAfter(now)) return null;
    final age = now.difference(at);
    if (age.inDays >= 7) return null;
    return age;
  }

  String _placeLineFor(ContactDisplay c, {String? place}) {
    final l10n = context.l10n;
    if (c.membershipStatus == 'invite') return l10n.contactsInvitePending;
    final bucket = _bucketFor(c);
    if (place != null && place.isNotEmpty) return place;
    if (bucket == _ContactBucket.sharingNow) return l10n.contactsSharingLocation;
    if (_lastSeenAge(c) == null) {
      return l10n.contactsHasntSharedYet;
    }
    return l10n.contactsLocationUnavailable;
  }

  String? _timeTextFor(ContactDisplay c) {
    final l10n = context.l10n;
    final age = _lastSeenAge(c);
    if (age == null) return l10n.commonOffline;
    if (age.inSeconds < 30) return l10n.contactsTimeNow;
    if (age.inMinutes < 1) return l10n.contactsTimeSecondsShort(age.inSeconds);
    if (age.inHours < 1) return l10n.contactsTimeMinutesShort(age.inMinutes);
    if (age.inHours < 24) return l10n.contactsTimeHoursShort(age.inHours);
    return l10n.contactsTimeDaysShort(age.inDays);
  }

  @override
  Widget build(BuildContext context) {
    // Single uniform surface for the whole subscreen — the Scaffold,
    // the outer container, and every list background all resolve to
    // context.gridColors.surface so the sheet doesn't bleed to a darker tone
    // as the user scrolls past the bottom of the contact rows.
    return Material(
      color: context.gridColors.surface,
      child: BlocListener<AvatarBloc, AvatarState>(
        listenWhen: (previous, current) =>
            previous.updateCounter != current.updateCounter,
        listener: (context, avatarState) {
          // Force rebuild when avatar updates occur
          setState(() {});
        },
        child: BlocConsumer<ContactsBloc, ContactsState>(
          listener: (context, state) {
            if (state is ContactsError) {
              InAppNotifier.instance.show(
                title: context.l10n.commonError,
                message: state.message,
                variant: InAppNotificationVariant.error,
              );
            }
            if (state is ContactsLoaded) {
              _recomputeSharing();
            }
          },
          builder: (context, state) {
            if (state is ContactsLoading && !_hasShownInitialLoading) {
              _hasShownInitialLoading = true;
              return _buildLoadingState();
            }

            if (state is ContactsError) {
              return _buildErrorState(state.message);
            }

            if (state is ContactsLoaded) {
              return Consumer<UserLocationProvider>(
                builder: (context, locationProvider, child) {
                  final contactsWithLocation =
                      _getContactsWithCurrentLocation(
                    state.contacts,
                    locationProvider,
                  );

                  return contactsWithLocation.isEmpty
                      ? _buildEmptyState()
                      : Consumer2<SyncManager, SharingStateNotifier>(
                          builder: (context, syncManager, sharingState, child) {
                            final isSyncing =
                                syncManager.syncState != SyncState.ready;

                            // Handle sync state transitions
                            if (_previousSyncState != null &&
                                _previousSyncState != SyncState.ready &&
                                syncManager.syncState == SyncState.ready) {
                              _syncJustCompleted = true;
                              _showCheckmark = true;
                              _checkmarkAnimationController
                                  .forward()
                                  .then((_) {
                                if (mounted) {
                                  Future.delayed(
                                      const Duration(milliseconds: 200), () {
                                    if (mounted) {
                                      setState(() {
                                        _showCheckmark = false;
                                        _syncJustCompleted = false;
                                      });
                                      _checkmarkAnimationController.reset();
                                    }
                                  });
                                }
                              });
                            }
                            _previousSyncState = syncManager.syncState;

                            return _buildContactsList(
                              contactsWithLocation,
                              isSyncing: isSyncing,
                              globallyPaused: sharingState.isPaused,
                            );
                          },
                        );
                },
              );
            }

            return Center(
              child: Text(
                context.l10n.contactsEmpty,
                style: GoogleFonts.getFont(
                  'Geist',
                  color: context.gridColors.text2,
                  fontSize: 14,
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  // ── List with sections (SHARING NOW / PAUSED / OFFLINE) ──
  Widget _buildContactsList(
    List<ContactDisplay> contacts, {
    required bool isSyncing,
    required bool globallyPaused,
  }) {
    // Group while preserving the upstream sort order (recent-first).
    final live = <ContactDisplay>[];
    final invited = <ContactDisplay>[];
    final offline = <ContactDisplay>[];
    for (final c in contacts) {
      switch (_bucketFor(c)) {
        case _ContactBucket.sharingNow:
          live.add(c);
          break;
        case _ContactBucket.invited:
          invited.add(c);
          break;
        case _ContactBucket.offline:
          offline.add(c);
          break;
      }
    }

    final items = <_ListItem>[];
    if (isSyncing || _showCheckmark) {
      items.add(const _ListItem.syncing());
    }
    if (live.isNotEmpty) {
      items.add(_ListItem.section(context.l10n.contactsSectionSharingNow, trailingCount: live.length));
      for (int i = 0; i < live.length; i++) {
        items.add(_ListItem.contact(live[i], isLast: i == live.length - 1));
      }
    }
    if (invited.isNotEmpty) {
      items.add(_ListItem.section(context.l10n.contactsSectionInvited, trailingCount: invited.length));
      for (int i = 0; i < invited.length; i++) {
        items.add(
            _ListItem.contact(invited[i], isLast: i == invited.length - 1));
      }
    }
    if (offline.isNotEmpty) {
      items.add(_ListItem.section(context.l10n.contactsSectionOffline, trailingCount: offline.length));
      for (int i = 0; i < offline.length; i++) {
        items.add(
            _ListItem.contact(offline[i], isLast: i == offline.length - 1));
      }
    }

    return Container(
      color: context.gridColors.surface,
      child: ListView.builder(
        controller: widget.scrollController,
        itemCount: items.length,
        padding: const EdgeInsets.only(top: 8, bottom: 32),
        itemBuilder: (context, index) {
        final item = items[index];
          switch (item.kind) {
            case _ListItemKind.syncing:
              return _buildSyncingIndicator(isSyncing: isSyncing);
            case _ListItemKind.section:
              return GridSectionHeader(
                text: item.sectionTitle!,
                trailing:
                    item.trailingCount != null && item.trailingCount! > 0
                        ? GridMono(
                            '${item.trailingCount}',
                            color: context.gridColors.text3,
                            size: 10.5,
                            letterSpacing: 0.12,
                          )
                        : null,
              );
            case _ListItemKind.contact:
              return _buildContactRow(
                item.contact!,
                isLast: item.isLast,
                globallyPaused: globallyPaused,
              );
          }
        },
      ),
    );
  }

  Widget _buildContactRow(
    ContactDisplay contact, {
    required bool isLast,
    required bool globallyPaused,
  }) {
    final isInvite = contact.membershipStatus == 'invite';
    final currentHomeserver = widget.roomService.getMyHomeserver();
    final showFullMatrixId = utils.isCustomHomeserver(currentHomeserver);
    final handle = showFullMatrixId
        ? contact.userId
        : '@${contact.userId.split(':')[0].replaceFirst('@', '')}';

    String? place;
    if (!isInvite) {
      final loc = Provider.of<UserLocationProvider>(context, listen: false)
          .getUserLocation(contact.userId);
      if (loc != null) {
        place = _cachedPlace(loc.latitude, loc.longitude);
        if (place == null &&
            !_placeCache.containsKey(_placeKey(loc.latitude, loc.longitude))) {
          _ensurePlaceFor(loc.latitude, loc.longitude);
        }
      }
    }

    final stored = _sharingState[contact.userId] ?? SharingRowState.active;
    SharingRowState sharingState;
    if (isInvite) {
      sharingState = SharingRowState.active;
    } else if (globallyPaused) {
      sharingState = SharingRowState.off;
    } else {
      sharingState = stored;
    }

    return GridContactRow(
      name: contact.displayName,
      isAgent: contact.isAgent,
      handle: handle,
      userId: contact.userId,
      placeLine: contact.isAgent ? context.l10n.contactsManageLocationAccess : _placeLineFor(contact, place: place),
      timeText: contact.isAgent ? null : _timeTextFor(contact),
      avatarStatus: _avatarStatusFor(contact),
      showDivider: !isLast,
      statusKind: isInvite ? null : null,
      statusLabel: null,
      sharingState: sharingState,
      onTap: () => _openContactSheet(contact),
    );
  }

  Widget _buildSyncingIndicator({required bool isSyncing}) {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
      height: 24,
      child: Center(
        child: AnimatedSwitcher(
          duration: const Duration(milliseconds: 300),
          child: _showCheckmark
              ? AnimatedBuilder(
                  animation: _checkmarkAnimationController,
                  builder: (context, child) {
                    return FadeTransition(
                      opacity: _checkmarkFadeAnimation,
                      child: ScaleTransition(
                        scale: _checkmarkScaleAnimation,
                        child: Container(
                          width: 10,
                          height: 10,
                          decoration: BoxDecoration(
                            color: context.gridColors.mint,
                            shape: BoxShape.circle,
                          ),
                        ),
                      ),
                    );
                  },
                )
              : AnimatedBuilder(
                  animation: _dotsAnimation,
                  builder: (context, child) {
                    return Row(
                      mainAxisSize: MainAxisSize.min,
                      children: List.generate(3, (index) {
                        return Container(
                          margin: const EdgeInsets.symmetric(horizontal: 2),
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 300),
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(
                              color: index <= _dotsAnimation.value
                                  ? context.gridColors.mint
                                  : context.gridColors.mint.withOpacity(0.3),
                              shape: BoxShape.circle,
                            ),
                          ),
                        );
                      }),
                    );
                  },
                ),
        ),
      ),
    );
  }

  Widget _buildLoadingState() {
    return Container(
      color: context.gridColors.surface,
      child: ListView.builder(
        controller: widget.scrollController,
        padding: const EdgeInsets.only(top: 8),
        itemCount: 6,
        itemBuilder: (context, index) {
          return _buildSkeletonContactRow();
        },
      ),
    );
  }

  Widget _buildSkeletonContactRow() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: context.gridColors.hairline, width: 1),
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: context.gridColors.surface2,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  height: 12,
                  width: 140,
                  decoration: BoxDecoration(
                    color: context.gridColors.surface2,
                    borderRadius: BorderRadius.circular(6),
                  ),
                ),
                const SizedBox(height: 8),
                Container(
                  height: 10,
                  width: 100,
                  decoration: BoxDecoration(
                    color: context.gridColors.surface2.withOpacity(0.7),
                    borderRadius: BorderRadius.circular(6),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Container(
            width: 32,
            height: 10,
            decoration: BoxDecoration(
              color: context.gridColors.surface2.withOpacity(0.7),
              borderRadius: BorderRadius.circular(6),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildErrorState(String message) {
    return Container(
      color: context.gridColors.surface,
      padding: const EdgeInsets.all(24),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(
                color: context.gridColors.dangerSoft,
                borderRadius: BorderRadius.circular(GridTokens.rLg),
              ),
              child: Icon(
                Icons.error_outline_rounded,
                color: context.gridColors.danger,
                size: 28,
              ),
            ),
            const SizedBox(height: 16),
            Text(
              context.l10n.commonSomethingWentWrong,
              style: GoogleFonts.getFont(
                'Geist',
                fontSize: 17,
                fontWeight: FontWeight.w600,
                color: context.gridColors.text,
                letterSpacing: -0.01,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              message,
              textAlign: TextAlign.center,
              style: GoogleFonts.getFont(
                'Geist',
                fontSize: 13,
                color: context.gridColors.text2,
                height: 1.4,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmptyState() {
    final myUserId = widget.roomService.getMyUserId();
    final isCustom =
        utils.isCustomHomeserver(widget.roomService.getMyHomeserver());
    final handle = myUserId == null
        ? '@…'
        : (isCustom ? myUserId : '@${utils.localpart(myUserId)}');
    final qrData = myUserId ?? handle;

    return Container(
      color: context.gridColors.surface,
      child: ListView(
        controller: widget.scrollController,
        padding: const EdgeInsets.fromLTRB(18, 16, 18, 32),
        children: [
          // Handle / QR hero — gradient card with a tappable handle pill and
          // an inline QR tile. Designed to be the obvious first move when
          // there are no contacts yet.
          _HandleHeroCard(
            handle: handle,
            qrData: qrData,
            onCopy: () => _copyHandle(handle),
            onShare: () => _shareInviteLink(handle),
          ),
          const SizedBox(height: 18),
          GridButton(
            label: context.l10n.contactsShareInviteLink,
            icon: Icons.ios_share_rounded,
            onPressed: () => _shareInviteLink(handle),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: GridButton(
                  label: context.l10n.contactsScanCode,
                  icon: Icons.qr_code_scanner_rounded,
                  style: GridButtonStyle.secondary,
                  onPressed: () => _showAddFriendModal(context),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: GridButton(
                  label: context.l10n.contactsTypeHandle,
                  icon: Icons.alternate_email_rounded,
                  style: GridButtonStyle.secondary,
                  onPressed: () => _showAddFriendModal(context),
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Text(
              context.l10n.contactsNothingSharedUntilConfirm,
              textAlign: TextAlign.center,
              style: GoogleFonts.getFont(
                'Geist',
                fontSize: 12.5,
                color: context.gridColors.text3,
                height: 1.45,
                letterSpacing: -0.005,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _copyHandle(String handle) async {
    await Clipboard.setData(ClipboardData(text: handle));
    if (!mounted) return;
    InAppNotifier.instance.show(
      title: context.l10n.contactsCopiedHandle(handle),
      message: context.l10n.contactsShareHandleHint,
      variant: InAppNotificationVariant.success,
      duration: const Duration(seconds: 2),
    );
  }

  Future<void> _shareInviteLink(String handle) async {
    try {
      final box = context.findRenderObject() as RenderBox?;
      await Share.share(
        context.l10n.invitesShareMessage(handle),
        subject: context.l10n.invitesShareSubject,
        sharePositionOrigin:
            box != null ? box.localToGlobal(Offset.zero) & box.size : null,
      );
    } catch (e) {
      print('Error sharing invite link: $e');
      if (!mounted) return;
      InAppNotifier.instance.show(
        title: context.l10n.invitesShareFailed,
        message: context.l10n.contactsPleaseTryAgain,
        variant: InAppNotificationVariant.error,
      );
    }
  }

  void _showAddFriendModal(BuildContext context) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => Container(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.8,
        ),
        child: AddFriendModal(
          roomService: widget.roomService,
          userService: Provider.of<UserService>(context, listen: false),
          groupsBloc: context.read<GroupsBloc>(),
          onGroupCreated: () {
            context.read<ContactsBloc>().add(LoadContacts());
          },
          onContactAdded: () {
            context.read<ContactsBloc>().add(RefreshContacts());
          },
        ),
      ),
    );
  }

  void _showDeleteConfirmation(ContactDisplay contact) {
    showDialog(
      context: context,
      builder: (BuildContext context) {
        return Dialog(
          backgroundColor: Colors.transparent,
          child: Container(
            constraints: BoxConstraints(
              maxWidth: MediaQuery.of(context).size.width * 0.9,
            ),
            decoration: BoxDecoration(
              color: context.gridColors.surface,
              borderRadius: BorderRadius.circular(GridTokens.rXl),
              border: Border.all(color: context.gridColors.hairline),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withOpacity(0.4),
                  blurRadius: 24,
                  offset: const Offset(0, 12),
                ),
              ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Header
                Container(
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    color: context.gridColors.dangerSoft,
                    borderRadius: BorderRadius.only(
                      topLeft: Radius.circular(GridTokens.rXl),
                      topRight: Radius.circular(GridTokens.rXl),
                    ),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          color: context.gridColors.danger.withOpacity(0.18),
                          borderRadius:
                              BorderRadius.circular(GridTokens.rMd),
                        ),
                        alignment: Alignment.center,
                        child: Icon(
                          Icons.warning_amber_rounded,
                          color: context.gridColors.danger,
                          size: 20,
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              context.l10n.contactsRemoveTitle,
                              style: GoogleFonts.getFont(
                                'Geist',
                                fontSize: 18,
                                fontWeight: FontWeight.w600,
                                letterSpacing: -0.015,
                                color: context.gridColors.text,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              context.l10n.contactsRemoveSubtitle,
                              style: GoogleFonts.getFont(
                                'Geist',
                                fontSize: 13,
                                fontWeight: FontWeight.w400,
                                color: context.gridColors.text2,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),

                // Body
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 18, 20, 0),
                  child: Text(
                    context.l10n.contactsRemoveConfirm(contact.displayName),
                    style: GoogleFonts.getFont(
                      'Geist',
                      fontSize: 14,
                      fontWeight: FontWeight.w400,
                      color: context.gridColors.text2,
                      height: 1.45,
                    ),
                  ),
                ),

                // Actions
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
                  child: Row(
                    children: [
                      Expanded(
                        child: GridButton(
                          label: context.l10n.commonCancel,
                          style: GridButtonStyle.secondary,
                          onPressed: () => Navigator.of(context).pop(),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: GridButton(
                          label: context.l10n.commonRemove,
                          style: GridButtonStyle.danger,
                          onPressed: () {
                            Navigator.of(context).pop();
                            final contactName = contact.displayName;

                            context
                                .read<ContactsBloc>()
                                .add(DeleteContact(contact.userId));

                            InAppNotifier.instance.show(
                              title: context.l10n.contactsRemovingTitle(contactName),
                              message: context.l10n.contactsRemovingMessage,
                              variant: InAppNotificationVariant.info,
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _showLocationHistory(ContactDisplay contact) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (BuildContext context) {
        return ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(context).size.height * 0.85,
          ),
          child: LocationHistoryModal(
            userId: contact.userId,
            userName: contact.displayName,
            avatarUrl: contact.avatarUrl,
          ),
        );
      },
    );
  }
}

// ── Internal helpers ────────────────────────────────────────────────

enum _ContactBucket { sharingNow, invited, offline }

enum _ListItemKind { syncing, section, contact }

class _ListItem {
  const _ListItem._({
    required this.kind,
    this.sectionTitle,
    this.trailingCount,
    this.contact,
    this.isLast = false,
  });

  const _ListItem.syncing()
      : kind = _ListItemKind.syncing,
        sectionTitle = null,
        trailingCount = null,
        contact = null,
        isLast = false;

  factory _ListItem.section(String title, {int? trailingCount}) => _ListItem._(
        kind: _ListItemKind.section,
        sectionTitle: title,
        trailingCount: trailingCount,
      );

  factory _ListItem.contact(ContactDisplay c, {required bool isLast}) =>
      _ListItem._(
        kind: _ListItemKind.contact,
        contact: c,
        isLast: isLast,
      );

  final _ListItemKind kind;
  final String? sectionTitle;
  final int? trailingCount;
  final ContactDisplay? contact;
  final bool isLast;
}

class _MenuRow extends StatelessWidget {
  const _MenuRow({
    required this.icon,
    required this.iconBg,
    required this.iconFg,
    required this.label,
    this.labelColor,
    required this.onTap,
  });

  final IconData icon;
  final Color iconBg;
  final Color iconFg;
  final String label;
  final Color? labelColor;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
          child: Row(
            children: [
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: iconBg,
                  borderRadius: BorderRadius.circular(GridTokens.rSm),
                ),
                child: Icon(icon, color: iconFg, size: 18),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  label,
                  style: GoogleFonts.getFont(
                    'Geist',
                    fontSize: 15,
                    fontWeight: FontWeight.w500,
                    color: labelColor ?? context.gridColors.text,
                    letterSpacing: -0.01,
                  ),
                ),
              ),
              Icon(Icons.chevron_right_rounded,
                  color: context.gridColors.text3, size: 18),
            ],
          ),
        ),
      ),
    );
  }
}

/// Empty-state hero: gradient card with the user's @handle (tap to copy)
/// alongside an inline QR tile that the user can show to a friend.
class _HandleHeroCard extends StatelessWidget {
  const _HandleHeroCard({
    required this.handle,
    required this.qrData,
    required this.onCopy,
    required this.onShare,
  });

  final String handle;
  final String qrData;
  final VoidCallback onCopy;
  final VoidCallback onShare;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 18, 16, 16),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [context.gridColors.mintFaint, context.gridColors.surface],
        ),
        borderRadius: BorderRadius.circular(GridTokens.rLg),
        border: Border.all(color: context.gridColors.mintSoft),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Container(
                width: 92,
                height: 92,
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(GridTokens.rMd),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withOpacity(0.28),
                      blurRadius: 14,
                      offset: const Offset(0, 6),
                    ),
                  ],
                ),
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    QrImageView(
                      data: qrData,
                      version: QrVersions.auto,
                      size: 76,
                      backgroundColor: Colors.white,
                      eyeStyle: const QrEyeStyle(
                        eyeShape: QrEyeShape.square,
                        color: Colors.black,
                      ),
                      dataModuleStyle: const QrDataModuleStyle(
                        dataModuleShape: QrDataModuleShape.square,
                        color: Colors.black,
                      ),
                    ),
                    Container(
                      width: 14,
                      height: 14,
                      decoration: BoxDecoration(
                        color: context.gridColors.mint,
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(
                        Icons.location_on_rounded,
                        size: 9,
                        color: Color(0xFF04201A),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    GridMono(
                      context.l10n.contactsYourHandle,
                      size: 10,
                      letterSpacing: 0.12,
                      color: context.gridColors.text3,
                    ),
                    const SizedBox(height: 6),
                    Text(
                      handle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.getFont(
                        'Geist',
                        fontSize: 20,
                        fontWeight: FontWeight.w600,
                        letterSpacing: -0.01,
                        color: context.gridColors.text,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      context.l10n.contactsYourHandleHint,
                      maxLines: 2,
                      style: GoogleFonts.getFont(
                        'Geist',
                        fontSize: 12,
                        color: context.gridColors.text2,
                        height: 1.35,
                        letterSpacing: -0.005,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          _CopyChip(handle: handle, onTap: onCopy),
        ],
      ),
    );
  }
}

class _CopyChip extends StatelessWidget {
  const _CopyChip({required this.handle, required this.onTap});

  final String handle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(GridTokens.rMd),
        child: Ink(
          padding:
              const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: context.gridColors.surface,
            borderRadius: BorderRadius.circular(GridTokens.rMd),
            border: Border.all(color: context.gridColors.hairlineStrong),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                Icons.copy_rounded,
                size: 14,
                color: context.gridColors.mint,
              ),
              const SizedBox(width: 8),
              Text(
                context.l10n.contactsCopyHandle(handle),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: GoogleFonts.getFont(
                  'Geist',
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  letterSpacing: -0.005,
                  color: context.gridColors.text,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ContactSharingResult {
  _ContactSharingResult(this.userId, this.inWindow, this.prefs);
  final String userId;
  final bool inWindow;
  final SharingPreferences? prefs;
}
