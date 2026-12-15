import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import 'package:grid_frontend/l10n/l10n.dart';

import 'package:grid_frontend/services/in_app_notifier.dart';
import 'package:grid_frontend/services/local_geocoder.dart';
import 'package:grid_frontend/widgets/custom_search_bar.dart';
import 'package:grid_frontend/providers/selected_subscreen_provider.dart';
import 'package:grid_frontend/providers/user_location_provider.dart';
import 'package:grid_frontend/models/user_location.dart';
import 'package:grid_frontend/models/room.dart' as GridRoom;
import 'package:grid_frontend/models/grid_user.dart';
import 'package:grid_frontend/blocs/groups/groups_bloc.dart';
import 'package:grid_frontend/services/room_service.dart';
import 'package:grid_frontend/repositories/user_repository.dart';
import 'package:grid_frontend/utilities/utils.dart';
import 'package:grid_frontend/repositories/sharing_preferences_repository.dart';
import 'package:grid_frontend/models/contact_display.dart';
import 'package:grid_frontend/services/contact_sheet_controller.dart';
import 'package:grid_frontend/blocs/map/map_bloc.dart';
import 'package:grid_frontend/blocs/map/map_event.dart';
import 'package:grid_frontend/widgets/group_markers_modal.dart';
import 'package:grid_frontend/repositories/map_icon_repository.dart';
import 'package:grid_frontend/services/database_service.dart';
import 'package:grid_frontend/styles/tokens.dart';
import 'package:grid_frontend/styles/grid_colors.dart';
import 'package:grid_frontend/widgets/grid/grid_avatar.dart';
import 'package:grid_frontend/widgets/grid/grid_button.dart';
import 'package:grid_frontend/widgets/grid/grid_contact_row.dart';
import 'package:grid_frontend/widgets/grid/grid_mono.dart';
import 'package:grid_frontend/widgets/grid/grid_segmented.dart';
import 'package:grid_frontend/widgets/grid/grid_sheet.dart';
import 'package:grid_frontend/widgets/grid/grid_status_pill.dart';

import '../blocs/groups/groups_event.dart';
import '../blocs/groups/groups_state.dart';
import '../services/user_service.dart';
import '../utilities/time_ago_formatter.dart';
import 'add_group_member_modal.dart';
import 'group_sharing_windows_modal.dart';
import 'location_history_modal.dart';
import 'manage_members_modal.dart';

class GroupDetailsSubscreen extends StatefulWidget {
  final UserService userService;
  final RoomService roomService;
  final UserRepository userRepository;
  final SharingPreferencesRepository sharingPreferencesRepository;
  final ScrollController scrollController;
  final GridRoom.Room room;
  final VoidCallback onGroupLeft;

  const GroupDetailsSubscreen({
    Key? key,
    required this.scrollController,
    required this.room,
    required this.onGroupLeft,
    required this.roomService,
    required this.userRepository,
    required this.sharingPreferencesRepository,
    required this.userService,
  }) : super(key: key);

  @override
  _GroupDetailsSubscreenState createState() => _GroupDetailsSubscreenState();
}

class _GroupDetailsSubscreenState extends State<GroupDetailsSubscreen>
    with TickerProviderStateMixin {
  bool _isLeaving = false;

  final TextEditingController _searchController = TextEditingController();
  List<GridUser> _filteredMembers = [];
  String? _currentUserId;
  Timer? _refreshTimer;
  Timer? _expiryTicker;

  final Map<String, String?> _placeCache = {};
  final Set<String> _placeInflight = {};

  late AnimationController _fadeController;
  late Animation<double> _fadeAnimation;

  @override
  void initState() {
    super.initState();

    _fadeController = AnimationController(
      duration: const Duration(milliseconds: 600),
      vsync: this,
    );
    _fadeAnimation = CurvedAnimation(
      parent: _fadeController,
      curve: Curves.easeOut,
    );

    _searchController.addListener(_filterMembers);
    _loadCurrentUser();

    // Tick once a minute so the "ends in X" copy updates without a full reload.
    _expiryTicker = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() {});
    });

    WidgetsBinding.instance.addPostFrameCallback((_) {
      _onSubscreenSelected('group:${widget.room.roomId}');
      context.read<GroupsBloc>().add(LoadGroupMembers(widget.room.roomId));
      _fadeController.forward();
    });
  }

  @override
  void dispose() {
    _fadeController.dispose();
    _searchController.dispose();
    _refreshTimer?.cancel();
    _expiryTicker?.cancel();
    super.dispose();
  }

  Future<void> _loadCurrentUser() async {
    _currentUserId = await widget.userService.getMyUserId();
    if (mounted) {
      setState(() {});
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _refreshMembers();
  }

  Future<void> _refreshMembers() async {
    if (!mounted) return;
    context.read<GroupsBloc>().add(LoadGroupMembers(widget.room.roomId));
  }

  @override
  void didUpdateWidget(GroupDetailsSubscreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.room.roomId != widget.room.roomId) {
      _onSubscreenSelected('group:${widget.room.roomId}');
      _refreshMembers();
    }
  }

  void _openMemberSheet(GridUser user, String timeAgoText, DateTime? lastUpdateAt) {
    if (user.userId == _currentUserId) return;
    final contact = ContactDisplay(
      userId: user.userId,
      displayName: user.displayName ?? localpart(user.userId),
      avatarUrl: user.profileStatus,
      lastSeen: timeAgoText,
      lastUpdateAt: lastUpdateAt,
    );
    context.read<MapBloc>().add(MapMoveToUser(user.userId));
    ContactSheetController.instance.open(contact);
  }

  void _showToast(String text, {required bool danger, String? subtext}) {
    InAppNotifier.instance.show(
      title: text,
      message: subtext,
      variant: danger
          ? InAppNotificationVariant.error
          : InAppNotificationVariant.success,
    );
  }

  Widget _menuRow({
    required IconData icon,
    required String label,
    required Color tint,
    required Color bgTint,
    VoidCallback? onTap,
    Color? labelColor,
  }) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(GridTokens.rMd),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
          child: Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: bgTint,
                  borderRadius: BorderRadius.circular(GridTokens.rSm),
                ),
                child: Icon(icon, color: tint, size: 18),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  label,
                  style: GoogleFonts.getFont(
                    'Geist',
                    fontSize: 14.5,
                    fontWeight: FontWeight.w500,
                    color: onTap == null
                        ? context.gridColors.text4
                        : (labelColor ??
                            (tint == context.gridColors.danger
                                ? context.gridColors.danger
                                : context.gridColors.text)),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _onSubscreenSelected(String subscreen) {
    Provider.of<SelectedSubscreenProvider>(context, listen: false)
        .setSelectedSubscreen(subscreen);
  }

  void _filterMembers() {
    if (mounted) {
      final state = context.read<GroupsBloc>().state;
      if (state is GroupsLoaded && state.selectedRoomMembers != null) {
        final searchText = _searchController.text.toLowerCase();
        setState(() {
          _filteredMembers = state.selectedRoomMembers!
              .where((user) => user.userId != _currentUserId)
              .where((user) =>
                  (user.displayName?.toLowerCase().contains(searchText) ??
                      false) ||
                  user.userId.toLowerCase().contains(searchText))
              .toList();
        });
      }
    }
  }

  Future<void> _showLeaveConfirmationDialog() async {
    final shouldLeave = await showDialog<bool>(
      context: context,
      builder: (context) {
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
                          Icons.exit_to_app,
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
                              context.l10n.groupsLeaveGroup,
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
                              context.l10n.groupsLeaveCannotUndo,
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
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 18, 20, 0),
                  child: Text(
                    context.l10n.groupsLeaveConfirm,
                    style: GoogleFonts.getFont(
                      'Geist',
                      fontSize: 14,
                      fontWeight: FontWeight.w400,
                      color: context.gridColors.text2,
                      height: 1.45,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
                  child: Row(
                    children: [
                      Expanded(
                        child: GridButton(
                          label: context.l10n.commonCancel,
                          style: GridButtonStyle.secondary,
                          onPressed: () => Navigator.of(context).pop(false),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: GridButton(
                          label: context.l10n.commonLeave,
                          style: GridButtonStyle.danger,
                          onPressed: () => Navigator.of(context).pop(true),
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

    if (shouldLeave == true) {
      await _leaveGroup();
    }
  }

  Future<void> _leaveGroup() async {
    setState(() {
      _isLeaving = true;
    });

    try {
      await widget.roomService.leaveRoom(widget.room.roomId);
      if (mounted) {
        context.read<GroupsBloc>().add(RefreshGroups());
        _showToast(context.l10n.groupsLeftToastTitle, danger: false, subtext: context.l10n.groupsLeftToastMessage);
      }
      widget.onGroupLeft();
    } catch (e) {
      if (mounted) {
        _showToast(context.l10n.groupsLeaveError(e.toString()), danger: true);
      }
    } finally {
      if (mounted) {
        setState(() {
          _isLeaving = false;
        });
      }
    }
  }

  void _showAddGroupMemberModal() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => Container(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.8,
        ),
        decoration: BoxDecoration(
          color: context.gridColors.surface,
          borderRadius: BorderRadius.vertical(
              top: Radius.circular(GridTokens.r2Xl)),
        ),
        child: AddGroupMemberModal(
          roomId: widget.room.roomId,
          groupName: _groupName,
          userService: widget.userService,
          roomService: widget.roomService,
          userRepository: widget.userRepository,
          onInviteSent: () {
            context.read<GroupsBloc>().add(LoadGroupMembers(widget.room.roomId));
          },
        ),
      ),
    );
  }

  void _openGroupSharingWindowModal() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (modalContext) {
        return ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(context).size.height * 0.85,
          ),
          child: GroupSharingWindowsModal(
            roomId: widget.room.roomId,
            groupName: _groupName,
            sharingPreferencesRepository: widget.sharingPreferencesRepository,
          ),
        );
      },
    );
  }

  void _showManageMembersModal() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (modalContext) {
        return ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(context).size.height * 0.85,
          ),
          child: ManageMembersModal(
            roomId: widget.room.roomId,
            roomService: widget.roomService,
          ),
        );
      },
    );
  }

  void _showGroupMarkersModal() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (BuildContext context) {
        return ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(context).size.height * 0.85,
          ),
          child: GroupMarkersModal(
            roomId: widget.room.roomId,
            roomName: _groupName,
            mapIconRepository: MapIconRepository(DatabaseService()),
          ),
        );
      },
    );
  }

  void _showGroupDetailsMenu() {
    final matrixRoom =
        widget.roomService.client.getRoomById(widget.room.roomId);
    final myPl = matrixRoom?.getPowerLevelByUserId(_currentUserId ?? '') ?? 0;
    final canManage = myPl >= 50;
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (BuildContext context) {
        final memberCount = _filteredMembers.length;
        return GridSheetContainer(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              GridSheetHeader(
                title: _groupName,
                subtitle: context.l10n.groupsMemberCount(memberCount),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 0, 10, 12),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _menuRow(
                      icon: Icons.person_add_outlined,
                      label: context.l10n.groupsAddMember,
                      tint: context.gridColors.mint,
                      bgTint: context.gridColors.mintFaint,
                      labelColor: context.gridColors.mint,
                      onTap: () {
                        Navigator.pop(context);
                        _showAddGroupMemberModal();
                      },
                    ),
                    _menuRow(
                      icon: Icons.history,
                      label: context.l10n.groupsViewHistory,
                      tint: context.gridColors.mint,
                      bgTint: context.gridColors.mintFaint,
                      onTap: () {
                        Navigator.pop(context);
                        showModalBottomSheet(
                          context: context,
                          isScrollControlled: true,
                          backgroundColor: Colors.transparent,
                          builder: (BuildContext context) {
                            return ConstrainedBox(
                              constraints: BoxConstraints(
                                maxHeight:
                                    MediaQuery.of(context).size.height * 0.85,
                              ),
                              child: LocationHistoryModal(
                                userId: widget.room.roomId,
                                userName: _groupName,
                                memberIds: _filteredMembers
                                    .map((m) => m.userId)
                                    .toList(),
                              ),
                            );
                          },
                        );
                      },
                    ),
                    _menuRow(
                      icon: Icons.location_on,
                      label: context.l10n.groupsViewMarkers,
                      tint: context.gridColors.mint,
                      bgTint: context.gridColors.mintFaint,
                      onTap: () {
                        Navigator.pop(context);
                        _showGroupMarkersModal();
                      },
                    ),
                    _menuRow(
                      icon: Icons.schedule_rounded,
                      label: context.l10n.groupsSharingWindowsMenu,
                      tint: context.gridColors.mint,
                      bgTint: context.gridColors.mintFaint,
                      onTap: () {
                        Navigator.pop(context);
                        _openGroupSharingWindowModal();
                      },
                    ),
                    if (canManage)
                      _menuRow(
                        icon: Icons.admin_panel_settings_outlined,
                        label: context.l10n.groupsManageMembers,
                        tint: context.gridColors.amber,
                        bgTint: context.gridColors.amberSoft,
                        labelColor: context.gridColors.amber,
                        onTap: () {
                          Navigator.pop(context);
                          _showManageMembersModal();
                        },
                      ),
                    _menuRow(
                      icon: Icons.exit_to_app_outlined,
                      label: context.l10n.groupsLeaveGroup,
                      tint: context.gridColors.danger,
                      bgTint: context.gridColors.dangerSoft,
                      onTap: _isLeaving
                          ? null
                          : () {
                              Navigator.pop(context);
                              _showLeaveConfirmationDialog();
                            },
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  // ── derived helpers ────────────────────────────────────────────────

  String get _groupName {
    final parts = widget.room.name.split(':');
    return parts.length >= 5 ? parts[3] : widget.room.name;
  }

  int _liveCount(GroupsLoaded state, List<UserLocation> userLocations) {
    int live = 0;
    for (final m in _filteredMembers) {
      if (state.getMemberStatus(m.userId) == 'invite') continue;
      final loc = userLocations
          .cast<UserLocation?>()
          .firstWhere((l) => l?.userId == m.userId, orElse: () => null);
      if (loc == null) continue;
      if (_isRecentlyActive(_parseTimestamp(loc.timestamp))) live += 1;
    }
    return live;
  }

  DateTime? _parseTimestamp(String? ts) {
    if (ts == null) return null;
    try {
      return DateTime.parse(ts).toLocal();
    } catch (_) {
      return null;
    }
  }

  String? _endsInLabel() {
    final ts = widget.room.expirationTimestamp;
    if (ts == 0) return null;
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final remaining = ts - now;
    final l10n = context.l10n;
    if (remaining <= 0) return l10n.groupsEndsExpired;
    final hours = remaining ~/ 3600;
    final minutes = (remaining % 3600) ~/ 60;
    if (hours > 0 && minutes > 0) {
      return l10n.groupsEndsInHoursMinutes(hours, minutes);
    }
    if (hours > 0) return l10n.groupsEndsInHours(hours);
    return l10n.groupsEndsInMinutes(minutes);
  }

  String? _endsAtClock() {
    final ts = widget.room.expirationTimestamp;
    if (ts == 0) return null;
    final at = DateTime.fromMillisecondsSinceEpoch(ts * 1000);
    final clock = DateFormat.jm().format(at);

    // Anything later than tomorrow is hard to interpret as a bare clock
    // time — prefix it with the weekday (or the date if it's > 6 days
    // out) so the user knows we mean Monday, not "today at 8:58 PM".
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final endDay = DateTime(at.year, at.month, at.day);
    final daysUntil = endDay.difference(today).inDays;
    if (daysUntil <= 0) return clock;
    final l10n = context.l10n;
    if (daysUntil == 1) return l10n.groupsAutoStopTomorrow(clock);
    if (daysUntil < 7) {
      return l10n.groupsAutoStopDayTime(DateFormat.EEEE().format(at), clock);
    }
    return l10n.groupsAutoStopDayTime(DateFormat.Md().format(at), clock);
  }

  // ── builders ───────────────────────────────────────────────────────

  Widget _buildHeader(int liveCount) {
    final endsIn = _endsInLabel();
    final memberCount = _filteredMembers.length;

    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 14, 18, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Text(
                  _groupName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.getFont(
                    'Geist',
                    fontSize: 24,
                    fontWeight: FontWeight.w600,
                    letterSpacing: -0.02,
                    color: context.gridColors.text,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Material(
                color: Colors.transparent,
                child: InkWell(
                  onTap: _showGroupDetailsMenu,
                  borderRadius: BorderRadius.circular(GridTokens.rMd),
                  child: Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: context.gridColors.surface2,
                      borderRadius: BorderRadius.circular(GridTokens.rMd),
                      border: Border.all(color: context.gridColors.hairline),
                    ),
                    child: Icon(
                      Icons.more_horiz,
                      color: context.gridColors.text2,
                      size: 18,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          _MonoSummary(
            liveCount: liveCount,
            memberCount: memberCount,
            endsIn: endsIn,
          ),
        ],
      ),
    );
  }

  Widget? _buildAutoStopCard() {
    final endsAt = _endsAtClock();
    if (endsAt == null) return null;

    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 0),
      child: Container(
        padding: const EdgeInsetsDirectional.fromSTEB(12, 12, 8, 12),
        decoration: BoxDecoration(
          color: context.gridColors.amberSoft,
          borderRadius: BorderRadius.circular(GridTokens.rMd),
          border: Border.all(color: context.gridColors.amber.withOpacity(0.22)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                color: context.gridColors.amber.withOpacity(0.18),
                borderRadius: BorderRadius.circular(GridTokens.rSm),
              ),
              child: Icon(
                Icons.history,
                color: context.gridColors.amber,
                size: 18,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    context.l10n.groupsAutoStopsAt(endsAt),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.getFont(
                      'Geist',
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      letterSpacing: -0.01,
                      color: context.gridColors.text,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    context.l10n.groupsAutoStopSubtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.getFont(
                      'Geist',
                      fontSize: 12.5,
                      color: context.gridColors.text2,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMemberRow(GridUser user, GroupsLoaded state,
      List<UserLocation> userLocations,
      {bool showDivider = false}) {
    final userLocation = userLocations
        .cast<UserLocation?>()
        .firstWhere((l) => l?.userId == user.userId, orElse: () => null);

    final memberStatus = state.getMemberStatus(user.userId);
    final lastUpdateAt =
        userLocation != null ? _parseTimestamp(userLocation.timestamp) : null;
    final timeAgoText = userLocation != null
        ? TimeAgoFormatter.format(userLocation.timestamp)
        : context.l10n.commonOffline;
    final isOffline = userLocation == null ||
        TimeAgoFormatter.isOffline(userLocation.timestamp);

    final currentHomeserver = widget.roomService.getMyHomeserver();
    final showFullMatrixId = isCustomHomeserver(currentHomeserver);

    final handle = showFullMatrixId
        ? user.userId
        : '@${user.userId.split(':')[0].replaceFirst('@', '')}';
    final name = user.displayName ?? localpart(user.userId);

    final isInvited = memberStatus == 'invite';

    String? place;
    if (!isInvited && userLocation != null) {
      place = _cachedPlace(userLocation.latitude, userLocation.longitude);
      if (place == null &&
          !_placeCache.containsKey(
              _placeKey(userLocation.latitude, userLocation.longitude))) {
        _ensurePlaceFor(userLocation.latitude, userLocation.longitude);
      }
    }
    // Dot is freshness-only; invited members get idle (the INVITED pill
    // carries the membership semantic).
    final avatarStatus =
        isInvited ? GridAvatarStatus.idle : statusFromLastUpdate(lastUpdateAt);

    String? statusLabel;
    GridStatusKind? statusKind;
    if (isInvited) {
      statusKind = GridStatusKind.paused;
      statusLabel = context.l10n.groupsInvitedPill;
    }

    return GridContactRow(
      name: name,
      handle: handle,
      userId: user.userId,
      placeLine: _placeLine(isOffline, isInvited, place: place),
      timeText: isInvited ? null : timeAgoText,
      distanceText: null,
      statusKind: statusKind,
      statusLabel: statusLabel,
      avatarStatus: avatarStatus,
      showDivider: showDivider,
      onTap: isInvited
          ? null
          : () => _openMemberSheet(user, timeAgoText, lastUpdateAt),
    );
  }

  String? _placeLine(bool isOffline, bool isInvited, {String? place}) {
    if (isInvited) return context.l10n.groupsInvitePending;
    if (place != null && place.isNotEmpty) return place;
    if (isOffline) return context.l10n.groupsNotSharedYet;
    return context.l10n.groupsSharingLocation;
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

  bool _isRecentlyActive(DateTime? lastUpdateAt) =>
      statusFromLastUpdate(lastUpdateAt) == GridAvatarStatus.live;

  Widget _buildEmptyState() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 24, 18, 28),
      child: Container(
        padding: const EdgeInsets.fromLTRB(20, 28, 20, 20),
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
          children: [
            Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    context.gridColors.mint.withValues(alpha: 0.22),
                    context.gridColors.mint.withValues(alpha: 0.08),
                  ],
                ),
                shape: BoxShape.circle,
                border: Border.all(color: context.gridColors.mintSoft),
              ),
              child: Icon(
                Icons.person_add_alt_1_rounded,
                size: 28,
                color: context.gridColors.mint,
              ),
            ),
            const SizedBox(height: 16),
            Text(
              context.l10n.groupsEmptyTitle,
              style: GoogleFonts.getFont(
                'Geist',
                fontSize: 17,
                fontWeight: FontWeight.w600,
                letterSpacing: -0.015,
                color: context.gridColors.text,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              context.l10n.groupsEmptyBody,
              textAlign: TextAlign.center,
              style: GoogleFonts.getFont(
                'Geist',
                fontSize: 13,
                color: context.gridColors.text2,
                height: 1.4,
              ),
            ),
            const SizedBox(height: 18),
            GridButton(
              label: context.l10n.groupsAddAMember,
              icon: Icons.person_add_outlined,
              height: 46,
              onPressed: _showAddGroupMemberModal,
            ),
          ],
        ),
      ),
    );
  }

  /// Trailing group-actions block: primary "Add a member" + danger ghost
  /// "Leave group". The Add button is suppressed when the empty state
  /// is showing, since that state already surfaces an Add CTA.
  Widget _buildGroupActions() {
    final showAdd = _filteredMembers.isNotEmpty;
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 24, 18, 28),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (showAdd) ...[
            GridButton(
              label: context.l10n.groupsAddAMember,
              icon: Icons.person_add_outlined,
              onPressed: _showAddGroupMemberModal,
            ),
            const SizedBox(height: 8),
          ],
          Opacity(
            opacity: _isLeaving ? 0.5 : 1,
            child: GridButton(
              label: _isLeaving
                  ? context.l10n.groupsLeaving
                  : context.l10n.groupsLeaveGroup,
              icon: Icons.exit_to_app_outlined,
              style: GridButtonStyle.danger,
              onPressed: _isLeaving ? null : _showLeaveConfirmationDialog,
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final userLocations =
        Provider.of<UserLocationProvider>(context).getAllUserLocations();

    return BlocBuilder<GroupsBloc, GroupsState>(
      buildWhen: (previous, current) {
        if (previous is GroupsLoaded && current is GroupsLoaded) {
          return previous.selectedRoomId != current.selectedRoomId ||
              previous.selectedRoomMembers != current.selectedRoomMembers ||
              previous.membershipStatuses != current.membershipStatuses;
        }
        return true;
      },
      builder: (context, state) {
        if (state is! GroupsLoaded) {
          return Column(
            children: [
              CustomSearchBar(
                controller: _searchController,
                hintText: context.l10n.groupsSearchMembersTitleCase,
              ),
              Expanded(
                child: Center(
                  child: CircularProgressIndicator(
                    color: context.gridColors.mint,
                  ),
                ),
              ),
            ],
          );
        }

        if (state.selectedRoomMembers != null && _currentUserId != null) {
          final searchText = _searchController.text.toLowerCase();
          _filteredMembers = state.selectedRoomMembers!
              .where((user) => user.userId != _currentUserId)
              .where((user) =>
                  (user.displayName?.toLowerCase().contains(searchText) ??
                      false) ||
                  user.userId.toLowerCase().contains(searchText))
              .toList();
        }

        final liveCount = _liveCount(state, userLocations);
        final autoStopCard = _buildAutoStopCard();

        return FadeTransition(
          opacity: _fadeAnimation,
          child: CustomScrollView(
            controller: widget.scrollController,
            slivers: [
              SliverToBoxAdapter(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildHeader(liveCount),
                    if (autoStopCard != null) autoStopCard,
                    const SizedBox(height: 4),
                    GridSectionHeader(text: context.l10n.groupsMembersSection),
                    // Only show the search bar once the group has enough
                    // members for it to be useful — keeps the empty / small
                    // group state cleaner. (`6` is roughly the visible row
                    // budget in the sheet before scrolling.)
                    if ((state.selectedRoomMembers?.length ?? 0) > 6)
                      CustomSearchBar(
                        controller: _searchController,
                        hintText: context.l10n.groupsSearchMembers,
                      ),
                  ],
                ),
              ),
              if (_filteredMembers.isEmpty)
                SliverToBoxAdapter(child: _buildEmptyState())
              else
                SliverList.builder(
                  itemCount: _filteredMembers.length,
                  itemBuilder: (context, index) {
                    final user = _filteredMembers[index];
                    final isLast = index == _filteredMembers.length - 1;
                    return _buildMemberRow(
                      user,
                      state,
                      userLocations,
                      showDivider: !isLast,
                    );
                  },
                ),
            ],
          ),
        );
      },
    );
  }
}

/// Mono summary line under the group title:
/// `3 LIVE · 4 MEMBERS · ends in 3h 12m`.
class _MonoSummary extends StatelessWidget {
  const _MonoSummary({
    required this.liveCount,
    required this.memberCount,
    required this.endsIn,
  });

  final int liveCount;
  final int memberCount;
  final String? endsIn;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        _LiveSegment(count: liveCount),
        _dot(context),
        GridMono(
          context.l10n.groupsSummaryMembers(memberCount),
          color: context.gridColors.text2,
          size: 10.5,
          letterSpacing: 0.08,
        ),
        if (endsIn != null) ...[
          const Spacer(),
          Flexible(
            child: GridMono(
              endsIn!,
              color: context.gridColors.text3,
              size: 10.5,
              letterSpacing: 0.08,
              uppercase: false,
              overflow: TextOverflow.ellipsis,
              maxLines: 1,
            ),
          ),
        ],
      ],
    );
  }

  Widget _dot(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: Text(
          '·',
          style: TextStyle(
            color: context.gridColors.text3,
            fontSize: 11,
            height: 1,
          ),
        ),
      );
}

class _LiveSegment extends StatelessWidget {
  const _LiveSegment({required this.count});
  final int count;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 5,
          height: 5,
          decoration: BoxDecoration(
            color: context.gridColors.mint,
            shape: BoxShape.circle,
          ),
        ),
        const SizedBox(width: 4),
        GridMono(
          context.l10n.groupsSummaryLive(count),
          color: context.gridColors.mint,
          size: 10.5,
          letterSpacing: 0.1,
        ),
      ],
    );
  }
}
