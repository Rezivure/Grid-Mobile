// add_friend_modal.dart
//
// Restyled to match Grid mobile redesign §5.10 "Add friend (hub)" and §5.11
// "Scan QR". All existing logic — QR scanning, share-link generation, handle
// lookup, invite-sending, error handling, group creation — is preserved.

import 'dart:async';

import 'package:flutter/material.dart';
import '../services/linked_agent_service.dart';
import '../screens/settings/linked_agents_screen.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:grid_frontend/l10n/l10n.dart';
import 'package:intl/intl.dart';
import 'package:grid_frontend/services/in_app_notifier.dart';
import 'package:grid_frontend/services/user_service.dart';
import 'package:provider/provider.dart';
import 'package:qr_code_scanner_plus/qr_code_scanner_plus.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:share_plus/share_plus.dart';
import 'package:grid_frontend/utilities/utils.dart' as utils;
import 'package:grid_frontend/services/room_service.dart';

import '../blocs/groups/groups_bloc.dart';
import '../blocs/groups/groups_event.dart';
import '../blocs/contacts/contacts_bloc.dart';
import '../services/sync_manager.dart';
import '../styles/tokens.dart';
import '../styles/grid_colors.dart';
import 'grid/grid_button.dart';
import 'grid/grid_mono.dart';


class AddFriendModal extends StatefulWidget {
  final UserService userService;
  final RoomService roomService;
  final GroupsBloc groupsBloc;
  final VoidCallback? onGroupCreated;
  final VoidCallback? onContactAdded;

  /// If true the modal opens straight into the group-create flow,
  /// bypassing the hub. Used by the drawer's contextual Create-Group
  /// button when the Groups pill is active.
  final bool startInGroupCreate;

  const AddFriendModal({
    required this.userService,
    Key? key,
    required this.roomService,
    required this.groupsBloc,
    required this.onGroupCreated,
    this.onContactAdded,
    this.startInGroupCreate = false,
  }) : super(key: key);

  @override
  _AddFriendModalState createState() => _AddFriendModalState();
}

/// Sub-views inside the Add Friend hub. The hub view itself shows the user's
/// QR + the three method rows. Other views slot in to preserve all flows.
enum _AddFriendView { hub, scan, handle, groupCreate }

class _AddFriendModalState extends State<AddFriendModal>
    with TickerProviderStateMixin {
  // ── Add Contact state ────────────────────────────────────────────────
  final TextEditingController _controller = TextEditingController();
  final FocusNode _handleFocus = FocusNode();
  bool _isProcessing = false;
  String? _contactError;
  String? _matrixUserId = "";
  String? _friendQrCodeScan;

  // The currently visible sub-view. Overridden in initState when the
  // caller asked to open straight into the group-create flow.
  _AddFriendView _view = _AddFriendView.hub;

  // ── User identity (for the hero QR card) ─────────────────────────────
  String? _myUserId;
  String? _myHandle; // "@anya.beech" or full matrix id on custom HS

  // ── Create Group state (preserved unchanged) ─────────────────────────
  final TextEditingController _groupNameController = TextEditingController();
  final TextEditingController _memberInputController = TextEditingController();
  List<String> _members = [];
  double _sliderValue = 12;
  bool _isForever = false;
  bool _isCustomDuration = false;
  DateTime? _customEndDate;
  String? _usernameError;
  String? _memberLimitError;
  int _currentGroupStep = 0; // 0: Name, 1: Duration, 2: Members, 3: Summary

  late AnimationController _fadeController;
  late Animation<double> _fadeAnimation;
  late AnimationController _slideController;
  late Animation<Offset> _slideAnimation;

  // ── QR scan state ────────────────────────────────────────────────────
  final GlobalKey qrKey = GlobalKey(debugLabel: 'QR');
  QRViewController? _qrController;
  bool hasScanned = false;
  bool _flashOn = false;

  // Animated scan line for the camera viewfinder.
  late AnimationController _scanLineController;

  @override
  void initState() {
    super.initState();

    _fadeController = AnimationController(
      duration: const Duration(milliseconds: 300),
      vsync: this,
    );
    _fadeAnimation = CurvedAnimation(
      parent: _fadeController,
      curve: Curves.easeOut,
    );

    _slideController = AnimationController(
      duration: const Duration(milliseconds: 400),
      vsync: this,
    );
    _slideAnimation = Tween<Offset>(
      begin: const Offset(0, 0.2),
      end: Offset.zero,
    ).animate(CurvedAnimation(
      parent: _slideController,
      curve: Curves.easeOutCubic,
    ));

    _scanLineController = AnimationController(
      duration: const Duration(milliseconds: 1800),
      vsync: this,
    )..repeat();

    _controller.addListener(() {
      if (_contactError != null) {
        setState(() {
          _contactError = null;
        });
      }
      if (_controller.text.isNotEmpty) {
        _matrixUserId = null;
      }
    });

    _handleFocus.addListener(() {
      if (mounted) setState(() {});
    });

    _memberInputController.addListener(() {
      if (_memberLimitError != null) {
        setState(() {
          _memberLimitError = null;
        });
      }
    });

    _fadeController.forward();
    _slideController.forward();

    if (widget.startInGroupCreate) {
      _view = _AddFriendView.groupCreate;
      _currentGroupStep = 0;
    }

    _loadMyIdentity();
  }

  @override
  void dispose() {
    _fadeController.dispose();
    _slideController.dispose();
    _scanLineController.dispose();
    _controller.dispose();
    _handleFocus.dispose();
    _qrController?.dispose();
    _groupNameController.dispose();
    _memberInputController.dispose();
    super.dispose();
  }

  Future<void> _loadMyIdentity() async {
    final id = widget.roomService.getMyUserId();
    if (id == null) return;
    final isCustom = isCustomHomeserver();
    if (mounted) {
      setState(() {
        _myUserId = id;
        _myHandle = isCustom ? id : '@${utils.localpart(id)}';
      });
    }
  }

  bool isCustomHomeserver() {
    final homeserver = widget.roomService.getMyHomeserver();
    return utils.isCustomHomeserver(homeserver);
  }

  // ─────────────────────────────────────────────────────────────────────
  // Add contact / friend logic (preserved verbatim from original)
  // ─────────────────────────────────────────────────────────────────────
  void _addContact() async {
    final l10n = context.l10n;
    final inputText = _controller.text.trim();
    bool isCustomServer = isCustomHomeserver();

    String? rawInput = _friendQrCodeScan ?? _controller.text.trim();
    if (rawInput.isEmpty) {
      setState(() {
        _contactError = l10n.invitesEnterUsername;
      });
      return;
    }

    var normalizedUserId = rawInput.toLowerCase();

    // Check if this is from QR scan (already has @ prefix)
    if (_friendQrCodeScan != null && normalizedUserId.startsWith('@')) {
      // QR code contains full matrix ID
      if (!isCustomServer) {
        // For default homeserver, extract just the localpart and rebuild
        final localpart =
            normalizedUserId.split(':')[0].replaceFirst('@', '');
        final homeserver = widget.roomService
            .getMyHomeserver()
            .replaceFirst('https://', '');
        normalizedUserId = '@$localpart:$homeserver';
      }
      // For custom homeserver, use as-is
    } else {
      // Manual input from text field. Canonicalize into a full Matrix ID,
      // tolerating a stray leading '@' or a pasted full handle.
      final normalized = utils.normalizeContactId(
        normalizedUserId,
        isCustomServer: isCustomServer,
        defaultHomeserver: widget.roomService
            .getMyHomeserver()
            .replaceFirst('https://', ''),
      );
      if (normalized == null) {
        setState(() {
          _contactError = isCustomServer
              ? l10n.invitesEnterFullMatrixId
              : l10n.invitesEnterUsername;
          _isProcessing = false;
        });
        return;
      }
      normalizedUserId = normalized;
    }

    if (normalizedUserId.isNotEmpty) {
      if (mounted) {
        setState(() {
          _isProcessing = true;
          _contactError = null; // Reset error before trying to add
        });
      }

      // Validate existence first (blocking) so we can still show an inline error
      // for "Invalid username" without popping the modal.
      bool userExists;
      try {
        print('AddFriendModal: Checking if user exists: $normalizedUserId');
        userExists = await widget.userService
            .userExists(normalizedUserId, timeout: const Duration(seconds: 8));
      } catch (e) {
        if (mounted) {
          setState(() {
            _contactError = l10n.invitesErrorSendingRequest;
            _isProcessing = false;
          });
        }
        return;
      }

      if (!userExists) {
        if (mounted) {
          setState(() {
            _contactError = l10n.invitesInvalidUsername(inputText);
            _isProcessing = false;
          });
        }
        return;
      }

      // Validated: optimistically close the modal, then continue in background.
      final handle = utils.localpart(normalizedUserId);
      final roomService = widget.roomService;
      final contactsBloc = context.read<ContactsBloc>();
      final onContactAdded = widget.onContactAdded;

      _matrixUserId = null;
      if (mounted) {
        Navigator.of(context).pop();
      }

      InAppNotifier.instance.show(
        title: l10n.invitesSendingRequestTitle,
        message: l10n.invitesSendingTo(handle),
        variant: InAppNotificationVariant.info,
      );

      unawaited(() async {
        try {
          final result =
              await roomService.createRoomAndInviteContact(normalizedUserId);

          if (!result) {
            InAppNotifier.instance.show(
              title: l10n.invitesRequestNotSent,
              message: l10n.invitesAlreadyFriendsOrPendingHandle(handle),
              variant: InAppNotificationVariant.warning,
            );
            return;
          }

          final myUserId = roomService.getMyUserId();
          if (myUserId != null) {
            final rooms = roomService.client.rooms;
            final directRoom = rooms.where((room) {
              final name = room.name ?? '';
              return name == "Grid:Direct:$myUserId:$normalizedUserId" ||
                  name == "Grid:Direct:$normalizedUserId:$myUserId";
            }).firstOrNull;

            if (directRoom != null) {
              try {
                await contactsBloc.handleNewContactInvited(
                    directRoom.id, normalizedUserId);
              } catch (e) {
                print('AddFriendModal: Error calling ContactsBloc: $e');
              }
            }
          }

          onContactAdded?.call();
          InAppNotifier.instance.show(
            title: l10n.invitesRequestSentTitle,
            message: l10n.invitesSentTo(handle),
            variant: InAppNotificationVariant.success,
          );
        } catch (e) {
          InAppNotifier.instance.show(
            title: l10n.invitesRequestFailed,
            message: l10n.invitesFailedToSendTo(handle, '$e'),
            variant: InAppNotificationVariant.error,
          );
        }
      }());
    }
  }

  // ─────────────────────────────────────────────────────────────────────
  // QR scanning (logic preserved; chrome restyled)
  // ─────────────────────────────────────────────────────────────────────
  void _openScanner() {
    hasScanned = false;
    setState(() {
      _view = _AddFriendView.scan;
    });
  }

  void _onQRViewCreated(QRViewController controller) {
    _qrController = controller;
    controller.scannedDataStream.listen((scanData) async {
      if (!hasScanned) {
        String scannedUserId = scanData.code ?? '';
        final pairingId = parseAgentPairingQr(scannedUserId);
        if (pairingId != null) {
          if (isCustomHomeserver()) {
            ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              content: Text(context.l10n.invitesAgentsRequireGridAccount),
            ));
            return;
          }
          hasScanned = true;
          controller.pauseCamera();
          Navigator.pushReplacement(context, MaterialPageRoute(
            builder: (_) => LinkedAgentsScreen(pairingId: pairingId),
          ));
          return;
        }
        print('Scanned QR Code: $scannedUserId');

        if (scannedUserId.isNotEmpty) {
          hasScanned = true;
          controller.pauseCamera();
          setState(() {
            _matrixUserId = scannedUserId;
            // For custom homeservers, preserve the full matrix ID (without @)
            // For default homeserver, extract just the localpart
            if (isCustomHomeserver() && scannedUserId.contains(':')) {
              _controller.text = scannedUserId.replaceFirst('@', '');
            } else {
              _controller.text =
                  scannedUserId.split(":").first.replaceFirst('@', '');
            }
            _friendQrCodeScan = scannedUserId;
            _view = _AddFriendView.hub;
            _addContact();
          });
        } else {
          print('QR Code data is empty');
        }
      }
    });
  }

  void _toggleFlash() async {
    try {
      await _qrController?.toggleFlash();
      final flash = await _qrController?.getFlashStatus();
      if (mounted) {
        setState(() {
          _flashOn = flash ?? !_flashOn;
        });
      }
    } catch (_) {
      // toggleFlash can throw on devices without flash; ignore.
    }
  }

  void _closeScanner() {
    _qrController?.pauseCamera();
    setState(() {
      _view = _AddFriendView.hub;
    });
  }

  // ─────────────────────────────────────────────────────────────────────
  // Group-creation logic (preserved verbatim; reachable via overflow)
  // ─────────────────────────────────────────────────────────────────────
  void _addMember() async {
    if (_members.length >= 5) {
      setState(() {
        _memberLimitError = context.l10n.contactsGroupMemberLimit;
      });
      return;
    }

    String inputUsername = _memberInputController.text.trim();
    if (inputUsername.isEmpty) {
      setState(() {
        _usernameError = context.l10n.invitesEnterUsername;
      });
      return;
    }

    String username = inputUsername.startsWith('@')
        ? inputUsername.substring(1)
        : inputUsername;

    if (_members.contains(username)) {
      setState(() {
        _usernameError = context.l10n.contactsGroupUserAlreadyAdded;
      });
      return;
    }

    var usernameLowercase = username.toLowerCase();
    var fullMatrixId = usernameLowercase;
    final homeserver =
        widget.roomService.getMyHomeserver().replaceFirst('https://', '');
    bool isCustomServer = isCustomHomeserver();

    if (isCustomServer) {
      if (!usernameLowercase.contains(':')) {
        setState(() {
          _usernameError = context.l10n.invitesEnterFullMatrixId;
        });
        return;
      }
      fullMatrixId = '@$usernameLowercase';
    } else {
      fullMatrixId = '@$usernameLowercase:$homeserver';
    }

    final doesExist = await widget.userService.userExists(fullMatrixId);
    final isSelf = widget.roomService.getMyUserId() == fullMatrixId;

    if (!doesExist || isSelf) {
      setState(() {
        _usernameError = context.l10n.invitesInvalidUsername(username);
      });
    } else {
      setState(() {
        _members.add(username);
        _usernameError = null;
        _memberLimitError = null;
        _memberInputController.clear();
      });
    }
  }

  void _removeMember(String username) {
    setState(() {
      _members.remove(username);
      if (_memberLimitError != null && _members.length < 5) {
        _memberLimitError = null;
      }
    });
  }

  Future<void> _createGroup() async {
    // Name is required; members aren't — the user can ship a 1-person
    // group now and invite people later via the group's … menu.
    final l10n = context.l10n;
    if (_groupNameController.text.trim().isEmpty) {
      InAppNotifier.instance.show(
        title: l10n.contactsGroupEnterName,
        message: l10n.contactsGroupEnterNameMessage,
        variant: InAppNotificationVariant.warning,
      );
      return;
    }

    setState(() {
      _isProcessing = true;
    });

    try {
      final groupName = _groupNameController.text.trim();
      int durationInHours;

      if (_isForever) {
        durationInHours = 0;
      } else if (_isCustomDuration && _customEndDate != null) {
        final now = DateTime.now();
        final difference = _customEndDate!.difference(now);
        durationInHours = difference.inHours;
        if (durationInHours <= 0) durationInHours = 1;
      } else {
        durationInHours = _sliderValue.toInt();
      }

      final normalizedMembers = _members.map((username) {
        print('Passing member to room service: $username');
        return username;
      }).toList();

      print('Creating group with members: $normalizedMembers');

      final roomId = await widget.roomService
          .createGroup(groupName, normalizedMembers, durationInHours);

      if (mounted) {
        await Future.delayed(const Duration(milliseconds: 500));

        final syncManager = Provider.of<SyncManager>(context, listen: false);
        await syncManager.handleNewGroupCreation(roomId);

        // Seed each invited member immediately so the new group lists them as
        // pending right away, instead of showing 0 members until sync arrives.
        // handleNewMemberInvited needs full Matrix IDs.
        for (final member in normalizedMembers) {
          await widget.groupsBloc.handleNewMemberInvited(
            roomId,
            widget.roomService.normalizeToMatrixId(member),
          );
        }

        widget.onGroupCreated?.call();
        widget.groupsBloc.add(RefreshGroups());

        Navigator.pop(context);

        Future.delayed(const Duration(milliseconds: 750), () {
          if (mounted) {
            widget.groupsBloc.add(RefreshGroups());
          }
        });

        Future.delayed(const Duration(milliseconds: 1500), () {
          if (mounted) {
            widget.groupsBloc.add(RefreshGroups());
            widget.groupsBloc.add(LoadGroups());
          }
        });

        InAppNotifier.instance.show(
          title: l10n.contactsGroupCreated,
          message: l10n.contactsGroupCreatedMessage,
          variant: InAppNotificationVariant.success,
          duration: const Duration(seconds: 3),
        );
      }
    } catch (e) {
      if (mounted) {
        String errorMsg = l10n.contactsGroupCreateError;
        if (e.toString().contains('does not exist') ||
            e.toString().contains('not found')) {
          errorMsg = l10n.contactsGroupUsersNotFound;
        } else if (e.toString().contains('permission')) {
          errorMsg = l10n.contactsGroupPermissionDenied;
        }

        InAppNotifier.instance.show(
          title: errorMsg,
          message: l10n.contactsPleaseTryAgain,
          variant: InAppNotificationVariant.error,
          duration: const Duration(seconds: 2),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _isProcessing = false;
        });
      }
    }
  }

  void _nextGroupStep() {
    if (_currentGroupStep < 3) {
      setState(() {
        _currentGroupStep++;
      });
      _slideController.reset();
      _slideController.forward();
    }
  }

  void _previousGroupStep() {
    if (_currentGroupStep > 0) {
      setState(() {
        _currentGroupStep--;
      });
      _slideController.reset();
      _slideController.forward();
    }
  }

  bool _canProceedFromStep(int step) {
    switch (step) {
      case 0:
        return _groupNameController.text.trim().isNotEmpty;
      case 1:
        return true;
      // Members is optional — users can skip and invite from the
      // group's … menu later.
      case 2:
        return true;
      case 3:
        return true;
      default:
        return false;
    }
  }

  Future<void> _showCustomDatePicker() async {
    final now = DateTime.now();
    final initialDate = _customEndDate ?? now.add(const Duration(hours: 24));

    final selectedDate = await showDatePicker(
      context: context,
      initialDate: initialDate,
      firstDate: now,
      lastDate: now.add(const Duration(days: 365)),
    );

    if (selectedDate != null) {
      final selectedTime = await showTimePicker(
        context: context,
        initialTime: TimeOfDay.fromDateTime(initialDate),
      );

      if (selectedTime != null) {
        final customDateTime = DateTime(
          selectedDate.year,
          selectedDate.month,
          selectedDate.day,
          selectedTime.hour,
          selectedTime.minute,
        );

        setState(() {
          _customEndDate = customDateTime;
          _isCustomDuration = true;
          _isForever = false;
        });
      }
    }
  }

  String _formatCustomDateTime(DateTime dateTime) {
    final now = DateTime.now();
    final difference = dateTime.difference(now);

    final l10n = context.l10n;
    final at = l10n.contactsDateAtTime(
        DateFormat.yMd().format(dateTime), DateFormat.Hm().format(dateTime));
    if (difference.inDays > 0) {
      return l10n.contactsGroupEndTimeDaysHours(
          at, difference.inDays, difference.inHours % 24);
    } else {
      return l10n.contactsGroupEndTimeHoursMinutes(
          at, difference.inHours, difference.inMinutes % 60);
    }
  }

  // ─────────────────────────────────────────────────────────────────────
  // Share invite link (logic preserved)
  // ─────────────────────────────────────────────────────────────────────
  Future<void> _shareInviteLink() async {
    try {
      final myUserId = widget.roomService.getMyUserId();
      if (myUserId == null) {
        InAppNotifier.instance.show(
          title: context.l10n.contactsUsernameUnavailable,
          message: context.l10n.contactsTrySigningOutIn,
          variant: InAppNotificationVariant.error,
        );
        return;
      }

      final handle = isCustomHomeserver()
          ? myUserId
          : '@${utils.localpart(myUserId)}';
      final message = context.l10n.invitesShareMessage(handle);

      final box = context.findRenderObject() as RenderBox?;
      await Share.share(
        message,
        subject: context.l10n.invitesShareSubject,
        sharePositionOrigin:
            box != null ? box.localToGlobal(Offset.zero) & box.size : null,
      );
    } catch (e) {
      print('Error sharing invite link: $e');
      if (mounted) {
        InAppNotifier.instance.show(
          title: context.l10n.invitesShareFailed,
          message: context.l10n.contactsPleaseTryAgain,
          variant: InAppNotificationVariant.error,
        );
      }
    }
  }

  // ─────────────────────────────────────────────────────────────────────
  // Build
  // ─────────────────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;

    return Material(
      color: Colors.transparent,
      child: AnimatedPadding(
        padding: EdgeInsets.only(bottom: bottomInset),
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
        child: Container(
          decoration: BoxDecoration(
            color: context.gridColors.bg,
            borderRadius: BorderRadius.only(
              topLeft: Radius.circular(GridTokens.r2Xl),
              topRight: Radius.circular(GridTokens.r2Xl),
            ),
          ),
          child: SafeArea(
            top: false,
            child: _buildCurrentView(),
          ),
        ),
      ),
    );
  }

  Widget _buildCurrentView() {
    switch (_view) {
      case _AddFriendView.scan:
        return _buildScanView();
      case _AddFriendView.handle:
        return _buildHandleView();
      case _AddFriendView.groupCreate:
        return _buildGroupCreateView();
      case _AddFriendView.hub:
        return _buildHubView();
    }
  }

  // ─────────────────────────────────────────────────────────────────────
  // §5.10  Add friend (hub)
  // ─────────────────────────────────────────────────────────────────────
  Widget _buildHubView() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _buildTopBar(
          title: context.l10n.invitesAddAFriend,
          onClose: () => Navigator.of(context).pop(),
          // Create-group lives on the Groups pill's drawer header
          // now — the contextual icon swaps between Add Friend and
          // Create Group based on which pill is active.
        ),
        Flexible(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
            child: FadeTransition(
              opacity: _fadeAnimation,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _buildQrHeroCard(),
                  const SizedBox(height: 24),
                  _buildOrDivider(),
                  const SizedBox(height: 20),
                  _buildMethodRow(
                    icon: Icons.qr_code_scanner_rounded,
                    title: context.l10n.invitesScanFriendsCode,
                    subtitle: context.l10n.invitesOpenCamera,
                    onTap: _openScanner,
                  ),
                  const SizedBox(height: 10),
                  _buildMethodRow(
                    icon: Icons.search_rounded,
                    title: context.l10n.invitesTypeAHandle,
                    subtitle: isCustomHomeserver()
                        ? '@user:homeserver.io'
                        : context.l10n.invitesUsernameOnThisServer,
                    onTap: () {
                      setState(() {
                        _view = _AddFriendView.handle;
                      });
                    },
                  ),
                  const SizedBox(height: 24),
                  _buildSafetyTip(),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  // QR hero card — surface gradient, white tile, mono caption, handle.
  Widget _buildQrHeroCard() {
    final handle = _myHandle ?? '@…';
    final qrData = _myUserId ?? handle;

    return Container(
      padding: const EdgeInsets.fromLTRB(20, 24, 20, 22),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [context.gridColors.surface2, context.gridColors.surface],
        ),
        borderRadius: BorderRadius.circular(GridTokens.rXl),
        border: Border.all(color: context.gridColors.hairline),
      ),
      child: Column(
        children: [
          // White rounded-16 QR tile with center Grid-mark.
          LayoutBuilder(builder: (context, constraints) {
            final tile =
                (constraints.maxWidth * 0.62).clamp(180.0, 240.0).toDouble();
            return Container(
              width: tile,
              height: tile,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(GridTokens.rLg),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.32),
                    blurRadius: 20,
                    offset: const Offset(0, 10),
                  ),
                ],
              ),
              child: Stack(
                alignment: Alignment.center,
                children: [
                  QrImageView(
                    data: qrData,
                    version: QrVersions.auto,
                    size: tile - 28,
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
                  // Center Grid-mark badge.
                  Container(
                    width: (tile - 28) * 0.16,
                    height: (tile - 28) * 0.16,
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    alignment: Alignment.center,
                    child: Container(
                      width: (tile - 28) * 0.10,
                      height: (tile - 28) * 0.10,
                      decoration: BoxDecoration(
                        color: context.gridColors.mint,
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(
                        Icons.location_on_rounded,
                        size: 12,
                        color: Color(0xFF04201A),
                      ),
                    ),
                  ),
                ],
              ),
            );
          }),
          const SizedBox(height: 18),
          GridMono(
            context.l10n.contactsYourHandle,
            size: 10,
            color: context.gridColors.text3,
            letterSpacing: 0.12,
          ),
          const SizedBox(height: 6),
          Text(
            handle,
            style: GoogleFonts.getFont(
              'Geist',
              fontSize: 18,
              fontWeight: FontWeight.w600,
              letterSpacing: -0.01,
              color: context.gridColors.text,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildOrDivider() {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(child: Container(height: 1, color: context.gridColors.hairline)),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: GridMono(context.l10n.invitesOr,
              size: 10, color: context.gridColors.text3, letterSpacing: 0.16),
        ),
        Expanded(child: Container(height: 1, color: context.gridColors.hairline)),
      ],
    );
  }

  Widget _buildMethodRow({
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(GridTokens.rLg),
        child: Ink(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          decoration: BoxDecoration(
            color: context.gridColors.surface,
            borderRadius: BorderRadius.circular(GridTokens.rLg),
            border: Border.all(color: context.gridColors.hairline),
          ),
          child: Row(
            children: [
              Container(
                width: 36,
                height: 36,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: context.gridColors.surface2,
                  borderRadius: BorderRadius.circular(GridTokens.rMd),
                  border: Border.all(color: context.gridColors.hairline),
                ),
                child: Icon(icon, color: context.gridColors.text, size: 18),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      style: GoogleFonts.getFont(
                        'Geist',
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        letterSpacing: -0.01,
                        color: context.gridColors.text,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: GoogleFonts.getFont(
                        'Geist',
                        fontSize: 13,
                        fontWeight: FontWeight.w400,
                        color: context.gridColors.text3,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Icon(Icons.chevron_right_rounded,
                  color: context.gridColors.text3, size: 22),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSafetyTip() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: context.gridColors.surface,
        borderRadius: BorderRadius.circular(GridTokens.rMd),
        border: Border.all(color: context.gridColors.hairline),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.verified_user_outlined,
              color: context.gridColors.mint, size: 16),
          const SizedBox(width: 10),
          Expanded(
            child: RichText(
              text: TextSpan(
                style: GoogleFonts.getFont(
                  'Geist',
                  fontSize: 12.5,
                  height: 1.45,
                  color: context.gridColors.text2,
                ),
                children: _emphasisSpans(
                  context.l10n.invitesSafetyTip(
                      context.l10n.invitesSafetyTipEmphasis),
                  context.l10n.invitesSafetyTipEmphasis,
                  TextStyle(
                    color: context.gridColors.text,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ─────────────────────────────────────────────────────────────────────
  // Shared top bar
  // ─────────────────────────────────────────────────────────────────────
  Widget _buildTopBar({
    required String title,
    required VoidCallback onClose,
    Widget? trailing,
    Color? foreground,
    bool transparent = false,
  }) {
    final fg = foreground ?? context.gridColors.text;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        12,
        MediaQuery.of(context).padding.top + 8,
        12,
        8,
      ),
      child: Row(
        children: [
          _topBarButton(
            icon: Icons.close_rounded,
            onTap: onClose,
            fg: fg,
            transparent: transparent,
          ),
          Expanded(
            child: Center(
              child: Text(
                title,
                style: GoogleFonts.getFont(
                  'Geist',
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                  letterSpacing: -0.01,
                  color: fg,
                ),
              ),
            ),
          ),
          if (trailing != null)
            SizedBox(width: 44, height: 44, child: Center(child: trailing))
          else
            const SizedBox(width: 44),
        ],
      ),
    );
  }

  Widget _topBarButton({
    required IconData icon,
    required VoidCallback onTap,
    Color? fg,
    bool transparent = false,
  }) {
    fg ??= context.gridColors.text;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(GridTokens.rMd),
        child: Ink(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: transparent
                ? Colors.black.withValues(alpha: 0.32)
                : context.gridColors.surface,
            borderRadius: BorderRadius.circular(GridTokens.rMd),
            border: Border.all(
              color: transparent
                  ? Colors.white.withValues(alpha: 0.16)
                  : context.gridColors.hairline,
            ),
          ),
          child: Icon(icon, color: fg, size: 20),
        ),
      ),
    );
  }

  // ─────────────────────────────────────────────────────────────────────
  // §5.11  Scan QR (full-screen camera with overlay)
  // ─────────────────────────────────────────────────────────────────────
  Widget _buildScanView() {
    final size = MediaQuery.of(context).size;
    const viewfinder = 240.0;
    return SizedBox(
      width: double.infinity,
      height: size.height * 0.92,
      child: Stack(
        children: [
          // Camera feed.
          Positioned.fill(
            child: ClipRRect(
              borderRadius: const BorderRadius.only(
                topLeft: Radius.circular(GridTokens.r2Xl),
                topRight: Radius.circular(GridTokens.r2Xl),
              ),
              child: QRView(
                key: qrKey,
                onQRViewCreated: _onQRViewCreated,
                overlay: QrScannerOverlayShape(
                  borderColor: Colors.transparent,
                  borderWidth: 0,
                  cutOutSize: viewfinder,
                  overlayColor: Colors.black.withValues(alpha: 0.55),
                ),
              ),
            ),
          ),
          // Mint corner brackets + animated scan line, perfectly centered.
          Center(
            child: SizedBox(
              width: viewfinder,
              height: viewfinder,
              child: Stack(
                children: [
                  // Four mint corner brackets.
                  ..._buildCornerBrackets(),
                  // Animated horizontal scan line.
                  AnimatedBuilder(
                    animation: _scanLineController,
                    builder: (context, _) {
                      final t = _scanLineController.value;
                      return Positioned(
                        left: 0,
                        right: 0,
                        top: (viewfinder - 2) * t,
                        child: Container(
                          height: 2,
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              colors: [
                                context.gridColors.mint.withValues(alpha: 0.0),
                                context.gridColors.mint,
                                context.gridColors.mint.withValues(alpha: 0.0),
                              ],
                            ),
                            boxShadow: [
                              BoxShadow(
                                color:
                                    context.gridColors.mint.withValues(alpha: 0.55),
                                blurRadius: 10,
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
          // Top bar (transparent over camera).
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: _buildTopBar(
              title: context.l10n.invitesScanACode,
              onClose: _closeScanner,
              transparent: true,
              foreground: Colors.white,
              trailing: _topBarButton(
                icon: _flashOn
                    ? Icons.flash_on_rounded
                    : Icons.flash_off_rounded,
                onTap: _toggleFlash,
                fg: Colors.white,
                transparent: true,
              ),
            ),
          ),
          // Bottom hint pill + secondary controls.
          Positioned(
            left: 0,
            right: 0,
            bottom: 20,
            child: Column(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 14, vertical: 8),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.45),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.16),
                    ),
                  ),
                  child: GridMono(
                    context.l10n.invitesHoldSteady,
                    size: 10,
                    color: Colors.white.withValues(alpha: 0.85),
                    letterSpacing: 0.14,
                  ),
                ),
                const SizedBox(height: 20),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: GridButton(
                    label: context.l10n.invitesShowMyCode,
                    icon: Icons.qr_code_rounded,
                    style: GridButtonStyle.secondary,
                    onPressed: _closeScanner,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _buildCornerBrackets() {
    const length = 26.0;
    const thickness = 3.0;
    const radius = 2.0;
    Widget corner({required Alignment alignment, required bool horizontal}) {
      return Align(
        alignment: alignment,
        child: Container(
          width: horizontal ? length : thickness,
          height: horizontal ? thickness : length,
          decoration: BoxDecoration(
            color: context.gridColors.mint,
            borderRadius: BorderRadius.circular(radius),
          ),
        ),
      );
    }

    return [
      // Top-left
      corner(alignment: Alignment.topLeft, horizontal: true),
      corner(alignment: Alignment.topLeft, horizontal: false),
      // Top-right
      corner(alignment: Alignment.topRight, horizontal: true),
      corner(alignment: Alignment.topRight, horizontal: false),
      // Bottom-left
      corner(alignment: Alignment.bottomLeft, horizontal: true),
      corner(alignment: Alignment.bottomLeft, horizontal: false),
      // Bottom-right
      corner(alignment: Alignment.bottomRight, horizontal: true),
      corner(alignment: Alignment.bottomRight, horizontal: false),
    ];
  }

  // ─────────────────────────────────────────────────────────────────────
  // Handle-input sub-view (reachable from "Type a handle")
  // Visual style mirrors §3 "Pick a handle." onboarding card: mint-bordered
  // input with subtle glow, @-prefix inside, inline error block underneath.
  // ─────────────────────────────────────────────────────────────────────
  Widget _buildHandleView() {
    final hasError = _contactError != null;
    final isFocused = _handleFocus.hasFocus;
    final borderColor = hasError
        ? context.gridColors.danger
        : (isFocused ? context.gridColors.mint : context.gridColors.hairlineStrong);
    final showGlow = !hasError && isFocused;
    final helperText = isCustomHomeserver()
        ? context.l10n.invitesHelperMatrixId
        : context.l10n.invitesHelperLowercase;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _buildTopBar(
          title: context.l10n.invitesAddByHandle,
          onClose: () {
            setState(() {
              _view = _AddFriendView.hub;
              _contactError = null;
              _controller.clear();
              _friendQrCodeScan = null;
            });
          },
        ),
        Flexible(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Heading mirrors the onboarding "Pick a handle." vibe.
                Text(
                  context.l10n.invitesWhosTheFriend,
                  style: GoogleFonts.getFont(
                    'Geist',
                    fontSize: 24,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.02,
                    color: context.gridColors.text,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  context.l10n.invitesEnterHandleBody,
                  style: GoogleFonts.getFont(
                    'Geist',
                    fontSize: 14,
                    height: 1.4,
                    color: context.gridColors.text2,
                  ),
                ),
                const SizedBox(height: 22),
                // Mint-bordered input card (matches §3 signup).
                AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  curve: Curves.easeOut,
                  padding: const EdgeInsets.symmetric(
                      horizontal: 16, vertical: 14),
                  decoration: BoxDecoration(
                    color: context.gridColors.surface2,
                    borderRadius: BorderRadius.circular(GridTokens.rMd),
                    border: Border.all(color: borderColor, width: 1.5),
                    boxShadow: showGlow
                        ? [
                            BoxShadow(
                              color: context.gridColors.mint.withValues(alpha: 0.18),
                              blurRadius: 14,
                              spreadRadius: 1,
                            ),
                          ]
                        : null,
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Text(
                        '@',
                        style: GoogleFonts.getFont(
                          'Geist',
                          fontSize: 18,
                          fontWeight: FontWeight.w500,
                          color: context.gridColors.text3,
                          height: 1.0,
                        ),
                      ),
                      const SizedBox(width: 4),
                      Expanded(
                        child: TextField(
                          controller: _controller,
                          focusNode: _handleFocus,
                          autofocus: true,
                          autocorrect: false,
                          enableSuggestions: false,
                          textCapitalization: TextCapitalization.none,
                          textInputAction: TextInputAction.done,
                          onSubmitted: (_) => _addContact(),
                          cursorColor: context.gridColors.mint,
                          cursorWidth: 2,
                          style: GoogleFonts.getFont(
                            'Geist',
                            fontSize: 18,
                            fontWeight: FontWeight.w500,
                            color: context.gridColors.text,
                            height: 1.0,
                          ),
                          decoration: InputDecoration(
                            isDense: true,
                            contentPadding: EdgeInsets.zero,
                            hintText: isCustomHomeserver()
                                ? 'user:homeserver.io'
                                : 'anya.beech',
                            hintStyle: GoogleFonts.getFont(
                              'Geist',
                              fontSize: 18,
                              fontWeight: FontWeight.w500,
                              color: context.gridColors.text3,
                            ),
                            border: InputBorder.none,
                            enabledBorder: InputBorder.none,
                            focusedBorder: InputBorder.none,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Text(
                    helperText,
                    style: GoogleFonts.getFont(
                      'Geist',
                      fontSize: 12,
                      color: context.gridColors.text3,
                    ),
                  ),
                ),
                if (_contactError != null) ...[
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(
                      color: context.gridColors.dangerSoft,
                      borderRadius: BorderRadius.circular(GridTokens.rMd),
                      border: Border.all(
                        color: context.gridColors.danger.withValues(alpha: 0.45),
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Icon(Icons.error_outline_rounded,
                            color: context.gridColors.danger, size: 16),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            _contactError!,
                            style: GoogleFonts.getFont(
                              'Geist',
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                              height: 1.35,
                              color: context.gridColors.danger,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 18),
                _buildSafetyTip(),
                const SizedBox(height: 22),
                GridButton(
                  label: _isProcessing
                      ? context.l10n.invitesSending
                      : context.l10n.invitesSendFriendRequest,
                  icon: Icons.send_rounded,
                  onPressed: _isProcessing ? null : _addContact,
                ),
                if (_isProcessing) ...[
                  const SizedBox(height: 14),
                  Center(
                    child: SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: context.gridColors.mint,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }

  // ─────────────────────────────────────────────────────────────────────
  // Group creation sub-view (logic preserved; lightly restyled with tokens)
  // ─────────────────────────────────────────────────────────────────────
  Widget _buildGroupCreateView() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _buildTopBar(
          title: context.l10n.contactsGroupCreateTitle,
          onClose: () {
            if (widget.startInGroupCreate) {
              Navigator.of(context).pop();
            } else {
              setState(() {
                _view = _AddFriendView.hub;
              });
            }
          },
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
          child: _buildStepIndicator(),
        ),
        Flexible(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
            child: SlideTransition(
              position: _slideAnimation,
              child: _buildGroupStepContent(),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
          child: Row(
            children: [
              Expanded(
                child: GridButton(
                  label: _currentGroupStep == 0
                      ? context.l10n.commonCancel
                      : context.l10n.commonBack,
                  style: GridButtonStyle.secondary,
                  onPressed: _isProcessing
                      ? null
                      : () {
                          if (_currentGroupStep == 0) {
                            if (widget.startInGroupCreate) {
                              Navigator.of(context).pop();
                            } else {
                              setState(() {
                                _view = _AddFriendView.hub;
                              });
                            }
                          } else {
                            _previousGroupStep();
                          }
                        },
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: (_currentGroupStep == 3 && _isProcessing)
                    ? const _LoadingButton()
                    : GridButton(
                        label:
                            _currentGroupStep == 3
                                ? context.l10n.contactsGroupCreateButton
                                : context.l10n.commonNext,
                        icon: _currentGroupStep == 3
                            ? Icons.check_rounded
                            : Icons.arrow_forward_rounded,
                        onPressed: _isProcessing
                            ? null
                            : (_currentGroupStep == 3
                                ? (_canProceedFromStep(_currentGroupStep)
                                    ? _createGroup
                                    : null)
                                : (_canProceedFromStep(_currentGroupStep)
                                    ? _nextGroupStep
                                    : null)),
                      ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildStepIndicator() {
    final labels = [
      context.l10n.contactsGroupStepName,
      context.l10n.contactsGroupStepDuration,
      context.l10n.contactsGroupStepMembers,
      context.l10n.contactsGroupStepReview,
    ];
    return Column(
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: List.generate(4, (index) {
            final isActive = index <= _currentGroupStep;
            final isCurrent = index == _currentGroupStep;

            return Container(
              margin: const EdgeInsets.symmetric(horizontal: 4),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 300),
                width: isCurrent ? 24 : 8,
                height: 6,
                decoration: BoxDecoration(
                  color:
                      isActive ? context.gridColors.mint : context.gridColors.hairlineStrong,
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
            );
          }),
        ),
        const SizedBox(height: 10),
        GridMono(
          context.l10n.contactsGroupStepIndicator(
              _currentGroupStep + 1, 4, labels[_currentGroupStep]),
          size: 10,
          color: context.gridColors.text3,
          letterSpacing: 0.18,
        ),
      ],
    );
  }

  Widget _buildGroupStepContent() {
    switch (_currentGroupStep) {
      case 0:
        return _buildGroupNameStep();
      case 1:
        return _buildGroupDurationStep();
      case 2:
        return _buildGroupMembersStep();
      case 3:
        return _buildGroupSummaryStep();
      default:
        return _buildGroupNameStep();
    }
  }

  Widget _buildGroupNameStep() {
    final count = _groupNameController.text.characters.length;
    return _buildGroupCard(
      title: context.l10n.contactsGroupNameTitle,
      subtitle: context.l10n.contactsGroupNameSubtitle,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _groupNameController,
            maxLength: 14,
            autofocus: true,
            textCapitalization: TextCapitalization.words,
            onChanged: (value) => setState(() {}),
            onSubmitted: (_) {
              if (_canProceedFromStep(0)) _nextGroupStep();
            },
            cursorColor: context.gridColors.mint,
            style: GoogleFonts.getFont(
              'Geist',
              fontSize: 16,
              fontWeight: FontWeight.w500,
              color: context.gridColors.text,
            ),
            decoration: _groupInputDecoration(
              hintText: context.l10n.contactsGroupNameHint,
              counterText: '',
            ),
          ),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              GridMono(
                context.l10n.contactsGroupNameMaxChars(14),
                size: 10,
                color: context.gridColors.text3,
                letterSpacing: 0.14,
              ),
              GridMono(
                '$count / 14',
                size: 10,
                color: count >= 14 ? context.gridColors.mint : context.gridColors.text3,
                letterSpacing: 0.14,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildGroupDurationStep() {
    return _buildGroupCard(
      title: context.l10n.contactsGroupDurationTitle,
      subtitle: context.l10n.contactsGroupDurationSubtitle,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              _buildDurationChip(context.l10n.contactsDurationHoursShort(12), 12),
              _buildDurationChip(context.l10n.contactsDurationHoursShort(24), 24),
              _buildDurationChip(context.l10n.contactsDurationHoursShort(72), 72),
              _buildDurationChip(context.l10n.contactsGroupDurationForever, 0),
              _buildDurationChip(context.l10n.contactsGroupDurationCustom, -1),
            ],
          ),
          if (_isCustomDuration && _customEndDate != null) ...[
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: context.gridColors.mintFaint,
                borderRadius: BorderRadius.circular(GridTokens.rMd),
                border: Border.all(color: context.gridColors.mintSoft),
              ),
              child: Row(
                children: [
                  Icon(Icons.schedule_rounded,
                      color: context.gridColors.mint, size: 18),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          context.l10n.contactsGroupCustomEndTime,
                          style: GoogleFonts.getFont(
                            'Geist',
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: context.gridColors.text,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          _formatCustomDateTime(_customEndDate!),
                          style: GoogleFonts.getFont(
                            'Geist',
                            fontSize: 12,
                            color: context.gridColors.text2,
                          ),
                        ),
                      ],
                    ),
                  ),
                  TextButton(
                    onPressed: _showCustomDatePicker,
                    child: Text(
                      context.l10n.contactsGroupChange,
                      style: GoogleFonts.getFont(
                        'Geist',
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: context.gridColors.mint,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildDurationChip(String label, int hours) {
    bool isSelected;
    final isCustom = hours == -1;
    if (isCustom) {
      isSelected = _isCustomDuration;
    } else {
      isSelected = !_isCustomDuration &&
          (_sliderValue == hours || (hours == 0 && _isForever));
    }

    return GestureDetector(
      onTap: () {
        if (isCustom) {
          _showCustomDatePicker();
        } else {
          setState(() {
            _sliderValue = hours.toDouble();
            _isForever = hours == 0;
            _isCustomDuration = false;
            _customEndDate = null;
          });
        }
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        decoration: BoxDecoration(
          color: isSelected ? context.gridColors.mintFaint : context.gridColors.surface,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: isSelected ? context.gridColors.mint : context.gridColors.hairline,
            width: 1,
          ),
        ),
        child: Text(
          label,
          style: GoogleFonts.getFont(
            'Geist',
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: isSelected ? context.gridColors.mint : context.gridColors.text,
          ),
        ),
      ),
    );
  }

  Widget _buildGroupMembersStep() {
    final errorMessage = _usernameError ?? _memberLimitError;
    return _buildGroupCard(
      title: context.l10n.contactsGroupMembersTitle,
      subtitle: context.l10n.contactsGroupMembersSubtitle,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _memberInputController,
            textInputAction: TextInputAction.done,
            autocorrect: false,
            enableSuggestions: false,
            textCapitalization: TextCapitalization.none,
            onSubmitted: (_) => _addMember(),
            cursorColor: context.gridColors.mint,
            style: GoogleFonts.getFont(
              'Geist',
              fontSize: 15,
              fontWeight: FontWeight.w500,
              color: context.gridColors.text,
            ),
            decoration: _groupInputDecoration(
              hintText: isCustomHomeserver()
                  ? 'user:homeserver.io'
                  : context.l10n.contactsUsernameHint,
              prefixText: '@',
              suffix: Material(
                color: Colors.transparent,
                child: InkWell(
                  borderRadius: BorderRadius.circular(999),
                  onTap: _addMember,
                  child: Padding(
                    padding: EdgeInsets.all(4),
                    child: Icon(Icons.add_circle_rounded,
                        color: context.gridColors.mint, size: 24),
                  ),
                ),
              ),
            ),
          ),
          if (errorMessage != null) ...[
            const SizedBox(height: 10),
            Container(
              padding:
                  const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: context.gridColors.dangerSoft,
                borderRadius: BorderRadius.circular(GridTokens.rMd),
                border: Border.all(
                  color: context.gridColors.danger.withValues(alpha: 0.45),
                ),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Icon(Icons.error_outline_rounded,
                      color: context.gridColors.danger, size: 16),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      errorMessage,
                      style: GoogleFonts.getFont(
                        'Geist',
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                        height: 1.35,
                        color: context.gridColors.danger,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 14),
          if (_members.isEmpty)
            Container(
              padding: const EdgeInsets.symmetric(vertical: 20),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: context.gridColors.bg,
                borderRadius: BorderRadius.circular(GridTokens.rMd),
                border: Border.all(color: context.gridColors.hairline),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.people_outline_rounded,
                      color: context.gridColors.text3, size: 28),
                  const SizedBox(height: 8),
                  Text(
                    context.l10n.contactsGroupNoMembers,
                    style: GoogleFonts.getFont(
                      'Geist',
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      color: context.gridColors.text2,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    context.l10n.contactsGroupTypeHandleHint,
                    style: GoogleFonts.getFont(
                      'Geist',
                      fontSize: 12,
                      color: context.gridColors.text3,
                    ),
                  ),
                ],
              ),
            )
          else
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: _members
                  .map((username) => _buildMemberChip(username))
                  .toList(),
            ),
          const SizedBox(height: 12),
          GridMono(
            context.l10n.contactsGroupMemberCount(_members.length, 5),
            size: 10,
            color: _members.length >= 5
                ? context.gridColors.mint
                : context.gridColors.text3,
            letterSpacing: 0.16,
          ),
        ],
      ),
    );
  }

  Widget _buildMemberChip(String username) {
    return Container(
      padding: const EdgeInsetsDirectional.fromSTEB(10, 6, 6, 6),
      decoration: BoxDecoration(
        color: context.gridColors.surface,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: context.gridColors.hairline),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '@${username.toLowerCase()}',
            style: GoogleFonts.getFont(
              'Geist',
              fontSize: 13,
              fontWeight: FontWeight.w500,
              color: context.gridColors.text,
            ),
          ),
          const SizedBox(width: 6),
          GestureDetector(
            onTap: () => _removeMember(username),
            child: Container(
              width: 22,
              height: 22,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: context.gridColors.dangerSoft,
                shape: BoxShape.circle,
              ),
              child: Icon(Icons.close_rounded,
                  color: context.gridColors.danger, size: 14),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildGroupSummaryStep() {
    String durationText;
    if (_isForever) {
      durationText = context.l10n.contactsGroupPermanent;
    } else if (_isCustomDuration && _customEndDate != null) {
      durationText =
          context.l10n.contactsGroupUntil(_formatCustomDateTime(_customEndDate!));
    } else {
      durationText = context.l10n.contactsGroupHours(_sliderValue.toInt());
    }

    return _buildGroupCard(
      title: context.l10n.contactsGroupReviewTitle,
      subtitle: context.l10n.contactsGroupReviewSubtitle,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildSummaryRow(
              icon: Icons.group_rounded,
              label: context.l10n.contactsGroupSummaryName,
              value: _groupNameController.text.trim()),
          const SizedBox(height: 14),
          _buildSummaryRow(
              icon: Icons.schedule_rounded,
              label: context.l10n.contactsGroupSummaryDuration,
              value: durationText),
          const SizedBox(height: 14),
          _buildSummaryRow(
              icon: Icons.people_alt_rounded,
              label: context.l10n.contactsGroupSummaryMembers,
              value: context.l10n.contactsGroupInvitedCount(_members.length)),
          if (_members.isNotEmpty) ...[
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: _members
                  .map(
                    (username) => Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 6),
                      decoration: BoxDecoration(
                        color: context.gridColors.mintFaint,
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(color: context.gridColors.mintSoft),
                      ),
                      child: Text(
                        '@$username',
                        style: GoogleFonts.getFont(
                          'Geist',
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: context.gridColors.mint,
                        ),
                      ),
                    ),
                  )
                  .toList(),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildSummaryRow({
    required IconData icon,
    required String label,
    required String value,
  }) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: context.gridColors.surface,
        borderRadius: BorderRadius.circular(GridTokens.rMd),
        border: Border.all(color: context.gridColors.hairline),
      ),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: context.gridColors.surface2,
              borderRadius: BorderRadius.circular(GridTokens.rMd),
              border: Border.all(color: context.gridColors.hairline),
            ),
            child: Icon(icon, color: context.gridColors.mint, size: 18),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                GridMono(label,
                    size: 10,
                    color: context.gridColors.text3,
                    letterSpacing: 0.14),
                const SizedBox(height: 4),
                Text(
                  value.isEmpty ? '—' : value,
                  style: GoogleFonts.getFont(
                    'Geist',
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: context.gridColors.text,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildGroupCard({
    required String title,
    required String subtitle,
    required Widget child,
  }) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: context.gridColors.surface,
        borderRadius: BorderRadius.circular(GridTokens.rXl),
        border: Border.all(color: context.gridColors.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: GoogleFonts.getFont(
              'Geist',
              fontSize: 18,
              fontWeight: FontWeight.w600,
              letterSpacing: -0.01,
              color: context.gridColors.text,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            subtitle,
            style: GoogleFonts.getFont(
              'Geist',
              fontSize: 13,
              color: context.gridColors.text3,
            ),
          ),
          const SizedBox(height: 18),
          child,
        ],
      ),
    );
  }

  InputDecoration _groupInputDecoration({
    required String hintText,
    String? prefixText,
    String? errorText,
    Widget? suffix,
    String? counterText,
  }) {
    final base = OutlineInputBorder(
      borderRadius: BorderRadius.circular(GridTokens.rMd),
      borderSide: BorderSide(color: context.gridColors.hairline),
    );
    return InputDecoration(
      hintText: hintText,
      hintStyle: GoogleFonts.getFont(
        'Geist',
        fontSize: 15,
        color: context.gridColors.text4,
      ),
      prefixText: prefixText,
      prefixStyle: GoogleFonts.getFont(
        'Geist',
        fontSize: 15,
        fontWeight: FontWeight.w500,
        color: context.gridColors.text3,
      ),
      errorText: errorText,
      errorStyle: GoogleFonts.getFont(
        'Geist',
        fontSize: 12,
        color: context.gridColors.danger,
      ),
      filled: true,
      fillColor: context.gridColors.bg,
      counterText: counterText,
      contentPadding:
          const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      border: base,
      enabledBorder: base,
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(GridTokens.rMd),
        borderSide: BorderSide(color: context.gridColors.mint, width: 1.5),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(GridTokens.rMd),
        borderSide: BorderSide(color: context.gridColors.danger),
      ),
      focusedErrorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(GridTokens.rMd),
        borderSide: BorderSide(color: context.gridColors.danger, width: 1.5),
      ),
      suffixIcon: suffix,
    );
  }
}

/// Disabled, loading-state mirror of [GridButton] primary style. Renders a
/// mint [CircularProgressIndicator] in place of the label so users get
/// immediate feedback on tap while the underlying async work runs. Outer
/// dimensions match `GridButton(height: 52, expand: true)` so swapping in
/// this widget doesn't cause layout jump.
class _LoadingButton extends StatelessWidget {
  const _LoadingButton();

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: double.infinity,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: null,
          borderRadius: BorderRadius.circular(14),
          child: Ink(
            height: 52,
            decoration: BoxDecoration(
              color: context.gridColors.surface2,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: context.gridColors.mint, width: 1.5),
            ),
            child: Center(
              child: SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  valueColor: AlwaysStoppedAnimation<Color>(context.gridColors.mint),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Splits [text] around the first occurrence of [emphasis] so that part can
/// be styled differently. Falls back to a single plain span if the
/// translation doesn't contain it.
List<InlineSpan> _emphasisSpans(
    String text, String emphasis, TextStyle emphasisStyle) {
  final i = emphasis.isEmpty ? -1 : text.indexOf(emphasis);
  if (i < 0) return [TextSpan(text: text)];
  return [
    if (i > 0) TextSpan(text: text.substring(0, i)),
    TextSpan(text: emphasis, style: emphasisStyle),
    if (i + emphasis.length < text.length)
      TextSpan(text: text.substring(i + emphasis.length)),
  ];
}
