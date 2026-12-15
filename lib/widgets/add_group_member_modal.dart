import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:grid_frontend/l10n/l10n.dart';
import 'package:grid_frontend/utilities/utils.dart' as utils;
import 'package:qr_code_scanner_plus/qr_code_scanner_plus.dart';
import 'package:grid_frontend/services/in_app_notifier.dart';
import 'package:grid_frontend/services/user_service.dart';
import 'package:grid_frontend/services/room_service.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:grid_frontend/blocs/groups/groups_bloc.dart';
import 'package:share_plus/share_plus.dart';

import '../repositories/user_repository.dart';
import '../services/linked_agent_service.dart';
import '../styles/tokens.dart';
import '../styles/grid_colors.dart';
import 'grid/grid_avatar.dart';
import 'grid/grid_button.dart';
import 'grid/grid_mono.dart';

class AddGroupMemberModal extends StatefulWidget {
  final String roomId;
  final String? groupName;
  final UserService userService;
  final RoomService roomService;
  final UserRepository userRepository;
  final VoidCallback? onInviteSent;

  AddGroupMemberModal({
    required this.roomId,
    this.groupName,
    required this.userService,
    required this.roomService,
    required this.userRepository,
    required this.onInviteSent,
  });

  @override
  _AddGroupMemberModalState createState() => _AddGroupMemberModalState();
}

class _AddGroupMemberModalState extends State<AddGroupMemberModal>
    with TickerProviderStateMixin {
  final TextEditingController _controller = TextEditingController();
  final FocusNode _handleFocus = FocusNode();
  bool _isProcessing = false;

  // QR code scanning variables
  bool _isScanning = false;
  final GlobalKey qrKey = GlobalKey(debugLabel: 'QR');
  QRViewController? _qrController;
  bool hasScanned = false;
  String? _matrixUserId = "";
  String? _contactError;

  late AnimationController _fadeController;
  late Animation<double> _fadeAnimation;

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

    _controller.addListener(() {
      if (_contactError != null) {
        setState(() {
          _contactError = null;
        });
      }
      // Reset _matrixUserId if the user types in the text field
      if (_controller.text.isNotEmpty) {
        _matrixUserId = null;
      }
      // Re-render so the preview avatar tracks the handle.
      if (mounted) setState(() {});
    });

    _handleFocus.addListener(() {
      if (mounted) setState(() {});
    });

    _fadeController.forward();
  }

  @override
  void dispose() {
    _fadeController.dispose();
    _controller.dispose();
    _handleFocus.dispose();
    _qrController?.dispose();
    super.dispose();
  }

  bool isCustomHomeserver() {
    final homeserver = this.widget.roomService.getMyHomeserver();
    return utils.isCustomHomeserver(homeserver);
  }

  void _shareGroupInvite() async {
    try {
      final groupName = widget.groupName;
      final message = groupName == null
          ? context.l10n.groupsShareInviteMessageNoName
          : context.l10n.groupsShareInviteMessage(groupName);

      await Share.share(
        message,
        subject: context.l10n.groupsShareInviteSubject,
      );
    } catch (e) {
      print('Error sharing group invite: $e');
      if (mounted) {
        InAppNotifier.instance.show(
          title: context.l10n.groupsShareInviteError,
          message: e.toString(),
          variant: InAppNotificationVariant.error,
        );
      }
    }
  }

  void _addMember() async {
    // No hard limit on group members
    // const int MAX_GROUP_MEMBERS = 15;

    var username = _controller.text.trim().toLowerCase();
    bool isCustomServer = isCustomHomeserver();

    if (username.isEmpty) {
      if (mounted) {
        setState(() {
          _contactError = context.l10n.groupsErrorEnterUsername;
        });
      }
      return;
    }

    if (isCustomServer) {
      // For custom homeservers, expect full matrix ID without @ prefix
      if (!username.contains(':')) {
        setState(() {
          _contactError = context.l10n.groupsErrorEnterMatrixId;
        });
        return;
      }
      username = '@$username';
    } else {
      // For default homeserver, just add local part
      final homeserver = this.widget.roomService.getMyHomeserver().replaceFirst('https://', '');
      username = '@$username:$homeserver';
    }

    if (mounted) {
      setState(() {
        _isProcessing = true;
        _contactError = null;
      });
    }

    try {
      // check if inviting self
      final isSelf = (await widget.roomService.getMyUserId() == username);
      if (isSelf) {
        if (mounted) {
          setState(() {
            _contactError = context.l10n.groupsErrorInviteSelf;
            _isProcessing = false;
          });
        }
        return;
      }

      // Get and validate room
      final room = widget.roomService.client.getRoomById(widget.roomId);
      if (room == null) {
        throw Exception('Room not found');
      }

      // Check invite permissions
      if (!room.canInvite) {
        if (mounted) {
          setState(() {
            _contactError = context.l10n.groupsErrorNoInvitePermission;
            _isProcessing = false;
          });
        }
        return;
      }

      // No member limit check - groups can have unlimited members
      // Previously limited to 15, now removed per request

      // Verify user exists
      if (!await widget.userService.userExists(username)) {
        if (mounted) {
          setState(() {
            _contactError = context.l10n.groupsErrorUserNotFound(username);
            _isProcessing = false;
          });
        }
        return;
      }

      // Check if already in group
      if (await widget.roomService.isUserInRoom(widget.roomId, username)) {
        if (mounted) {
          setState(() {
            _contactError = context.l10n.groupsErrorUserAlreadyInGroup(username);
            _isProcessing = false;
          });
        }
        return;
      }

      // Send the matrix invite
      if (agentIdForUser(username) != null) {
        throw StateError('Linked agents use their own private connection, not group rooms.');
      }
      await widget.roomService.client.inviteUser(widget.roomId, username);

      // Let GroupsBloc handle the state updates
      context.read<GroupsBloc>().handleNewMemberInvited(widget.roomId, username);

      if (widget.onInviteSent != null) {
        widget.onInviteSent!();
      }

      if (mounted) {
        Navigator.pop(context);
        InAppNotifier.instance.show(
          title: context.l10n.groupsInviteSent,
          message: context.l10n.groupsInviteSentTo(utils.localpart(username)),
          variant: InAppNotificationVariant.success,
        );
      }

      _matrixUserId = null;
    } catch (e) {
      print('Error adding member: $e');
      if (mounted) {
        setState(() {
          _contactError = context.l10n.groupsErrorInviteFailed;
          _isProcessing = false;
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _isProcessing = false;
        });
      }
    }
  }

  // QR code scanning methods
  void _scanQRCode() {
    setState(() {
      _isScanning = true;
    });
  }

  void _onQRViewCreated(QRViewController controller) {
    _qrController = controller;
    bool isCustomServ = isCustomHomeserver();
    controller.scannedDataStream.listen((scanData) async {
      if (!hasScanned) {
        String scannedUserId = scanData.code ?? '';
        print('Scanned QR Code: $scannedUserId');

        if (scannedUserId.isNotEmpty) {
          hasScanned = true;
          controller.pauseCamera(); // Pause the camera to avoid rescanning
          setState(() {
            _isScanning = false;
            // For custom homeservers, preserve the full matrix ID (without @)
            // For default homeserver, extract just the localpart
            if (isCustomServ && scannedUserId.contains(':')) {
              _controller.text = scannedUserId.replaceFirst('@', '');
            } else {
              _controller.text = scannedUserId.split(":").first.replaceFirst('@', '');
            }
          });

          _addMember();
        } else {
          print('QR Code data is empty');
        }
      }
    });
  }

  void _resetScan() {
    hasScanned = false;
    _qrController?.resumeCamera();
  }

  // ── Build ────────────────────────────────────────────────────────────────

  String get _handle => _controller.text.trim().toLowerCase();

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: _fadeAnimation,
      child: AnimatedPadding(
        // Track the keyboard so the action buttons stay pinned above it.
        padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
        child: Container(
        decoration: BoxDecoration(
          color: context.gridColors.surface,
          borderRadius: BorderRadius.only(
            topLeft: Radius.circular(GridTokens.r2Xl),
            topRight: Radius.circular(GridTokens.r2Xl),
          ),
          border: Border(
            top: BorderSide(color: context.gridColors.hairlineStrong, width: 1),
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.max,
          children: [
            // Sheet grabber
            Container(
              margin: const EdgeInsets.only(top: 10),
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: context.gridColors.hairlineStrong,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.only(
                  left: 24,
                  right: 24,
                  top: 20,
                  bottom: 24,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _buildHeader(),
                    const SizedBox(height: 24),
                    if (_isScanning)
                      _buildQRScanner()
                    else ...[
                      _buildPreview(),
                      const SizedBox(height: 20),
                      GridMono(context.l10n.groupsUsernameLabel,
                          color: context.gridColors.text3,
                          size: 10,
                          letterSpacing: 0.12),
                      const SizedBox(height: 10),
                      _buildHandleInput(),
                      const SizedBox(height: 10),
                      _buildHelperLine(),
                      if (_contactError != null) ...[
                        const SizedBox(height: 14),
                        _buildErrorCard(),
                      ],
                      const SizedBox(height: 24),
                      _buildSecondaryRow(),
                    ],
                  ],
                ),
              ),
            ),
            if (!_isScanning) _buildActionButtons(),
          ],
        ),
      ),
      ),
    );
  }

  // ── Header ──────────────────────────────────────────────────────────────

  Widget _buildHeader() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        GridMono(context.l10n.groupsAddMember,
            color: context.gridColors.text3, size: 10, letterSpacing: 0.14),
        const SizedBox(height: 6),
        Text(
          widget.groupName == null
              ? context.l10n.groupsInviteToGroup
              : context.l10n.groupsInviteToNamedGroup(widget.groupName!),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: GoogleFonts.getFont(
            'Geist',
            fontSize: 26,
            fontWeight: FontWeight.w600,
            letterSpacing: -0.025 * 26,
            color: context.gridColors.text,
            height: 1.15,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          context.l10n.groupsInviteSharingNote,
          style: GoogleFonts.getFont(
            'Geist',
            fontSize: 13,
            fontWeight: FontWeight.w400,
            color: context.gridColors.text2,
            height: 1.4,
          ),
        ),
      ],
    );
  }

  // ── Member preview card ─────────────────────────────────────────────────

  Widget _buildPreview() {
    final hasHandle = _handle.isNotEmpty;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: context.gridColors.surface2,
        borderRadius: BorderRadius.circular(GridTokens.rLg),
        border: Border.all(color: context.gridColors.hairline, width: 1),
      ),
      child: Row(
        children: [
          GridAvatar(
            name: hasHandle ? _handle : '·',
            size: 44,
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  hasHandle ? '@$_handle' : context.l10n.groupsNewMember,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.getFont(
                    'Geist Mono',
                    fontSize: 15,
                    fontWeight: FontWeight.w500,
                    color: context.gridColors.text,
                    height: 1.1,
                  ),
                ),
                if (hasHandle) ...[
                  const SizedBox(height: 4),
                  GridMono(
                    context.l10n.groupsPendingInvite,
                    color: context.gridColors.text3,
                    size: 10,
                    letterSpacing: 0.12,
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ── Handle input (mint border, surface2 well, @ prefix) ─────────────────

  Widget _buildHandleInput() {
    final hasContent = _handle.isNotEmpty;
    final hasError = _contactError != null;
    final isFocused = _handleFocus.hasFocus;
    // Exactly one border: error = danger, focused/valid = mint, else hairline.
    final borderColor = hasError
        ? context.gridColors.danger
        : (isFocused ? context.gridColors.mint : context.gridColors.hairlineStrong);
    final showGlow = !hasError && isFocused;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOut,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: context.gridColors.surface2,
        borderRadius: BorderRadius.circular(GridTokens.rMd),
        border: Border.all(color: borderColor, width: 1.5),
        boxShadow: showGlow
            ? [
                BoxShadow(
                  color: context.gridColors.mint.withOpacity(0.18),
                  blurRadius: 14,
                  spreadRadius: 1,
                ),
              ]
            : null,
      ),
      child: Row(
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
              autocorrect: false,
              enableSuggestions: false,
              textCapitalization: TextCapitalization.none,
              cursorColor: context.gridColors.mint,
              cursorWidth: 2,
              style: GoogleFonts.getFont(
                'Geist',
                fontSize: 18,
                fontWeight: FontWeight.w500,
                color: context.gridColors.text,
              ),
              decoration: InputDecoration(
                isDense: true,
                contentPadding: EdgeInsets.zero,
                border: InputBorder.none,
                filled: false,
                fillColor: Colors.transparent,
                hintText: hasContent
                    ? null
                    : (isCustomHomeserver()
                        ? 'john:homeserver.io'
                        : context.l10n.groupsUsernameHint),
                hintStyle: GoogleFonts.getFont(
                  'Geist',
                  fontSize: 18,
                  fontWeight: FontWeight.w500,
                  color: context.gridColors.text3,
                ),
              ),
              onSubmitted: (_) {
                if (!_isProcessing) _addMember();
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHelperLine() {
    final body = GoogleFonts.getFont(
      'Geist',
      fontSize: 12,
      fontWeight: FontWeight.w400,
      color: context.gridColors.text3,
    );
    final mono = GoogleFonts.getFont(
      'Geist Mono',
      fontSize: 12,
      fontWeight: FontWeight.w500,
      color: context.gridColors.text3,
    );
    if (isCustomHomeserver()) {
      return Text(
        context.l10n.groupsHelperMatrixId,
        style: body,
      );
    }
    return Text(
      context.l10n.groupsHelperHandle,
      style: body,
    );
  }

  // ── Inline error card (danger / dangerSoft) ─────────────────────────────

  Widget _buildErrorCard() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: context.gridColors.dangerSoft,
        borderRadius: BorderRadius.circular(GridTokens.rSm),
        border: Border.all(color: context.gridColors.danger.withOpacity(0.4)),
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline_rounded,
              color: context.gridColors.danger, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _contactError!,
              style: GoogleFonts.getFont(
                'Geist',
                fontSize: 13,
                fontWeight: FontWeight.w500,
                color: context.gridColors.danger,
                height: 1.3,
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ── Secondary row: scan QR ──────────────────────────────────────────────

  Widget _buildSecondaryRow() {
    return _SecondaryAction(
      icon: Icons.qr_code_scanner_rounded,
      label: context.l10n.groupsScanQr,
      onTap: _scanQRCode,
    );
  }

  // ── QR Scanner panel ────────────────────────────────────────────────────

  Widget _buildQRScanner() {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: context.gridColors.surface2,
        borderRadius: BorderRadius.circular(GridTokens.rLg),
        border: Border.all(color: context.gridColors.hairline, width: 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Material(
                color: Colors.transparent,
                child: InkWell(
                  onTap: () {
                    _qrController?.pauseCamera();
                    setState(() {
                      _isScanning = false;
                    });
                  },
                  borderRadius: BorderRadius.circular(GridTokens.rMd),
                  child: Ink(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: context.gridColors.surface,
                      borderRadius: BorderRadius.circular(GridTokens.rMd),
                      border: Border.all(
                          color: context.gridColors.hairlineStrong, width: 1),
                    ),
                    child: Icon(Icons.arrow_back_rounded,
                        size: 18, color: context.gridColors.text),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Text(
                context.l10n.groupsScanQrTitle,
                style: GoogleFonts.getFont(
                  'Geist',
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                  color: context.gridColors.text,
                  letterSpacing: -0.01,
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Container(
            height: 300,
            decoration: BoxDecoration(
              color: context.gridColors.bg,
              borderRadius: BorderRadius.circular(GridTokens.rMd),
              border: Border.all(color: context.gridColors.hairlineStrong),
            ),
            clipBehavior: Clip.antiAlias,
            child: QRView(
              key: qrKey,
              onQRViewCreated: _onQRViewCreated,
              overlay: QrScannerOverlayShape(
                borderColor: context.gridColors.mint,
                borderRadius: 12,
                borderLength: 30,
                borderWidth: 4,
                cutOutSize: 250,
              ),
            ),
          ),
          const SizedBox(height: 14),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.info_outline_rounded,
                  size: 14, color: context.gridColors.text3),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  context.l10n.groupsScanQrHint,
                  style: GoogleFonts.getFont(
                    'Geist',
                    fontSize: 12,
                    fontWeight: FontWeight.w400,
                    color: context.gridColors.text3,
                    height: 1.3,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  // ── Bottom action bar ───────────────────────────────────────────────────

  Widget _buildActionButtons() {
    // AnimatedPadding lifts the sheet above the keyboard; drop safe-area
    // padding while it's open so buttons sit just above the keys.
    final keyboardOpen = MediaQuery.of(context).viewInsets.bottom > 0;
    return Container(
      padding: EdgeInsets.fromLTRB(
        24,
        12,
        24,
        (keyboardOpen ? 0 : MediaQuery.of(context).padding.bottom) + 16,
      ),
      decoration: BoxDecoration(
        color: context.gridColors.surface,
        border: Border(
          top: BorderSide(color: context.gridColors.hairline, width: 1),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: GridButton(
              label: context.l10n.commonCancel,
              style: GridButtonStyle.secondary,
              onPressed: _isProcessing
                  ? null
                  : () => Navigator.of(context).pop(),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: _isProcessing
                ? _buildLoadingButton()
                : GridButton(
                    label: context.l10n.groupsAddToGroup,
                    onPressed: _addMember,
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildLoadingButton() {
    return Container(
      height: 52,
      width: double.infinity,
      decoration: BoxDecoration(
        color: context.gridColors.mint.withOpacity(0.5),
        borderRadius: BorderRadius.circular(14),
      ),
      alignment: Alignment.center,
      child: const SizedBox(
        width: 22,
        height: 22,
        child: CircularProgressIndicator(
          strokeWidth: 2.4,
          valueColor: AlwaysStoppedAnimation<Color>(Color(0xFF04201A)),
        ),
      ),
    );
  }
}

// ── Tiny private widgets ────────────────────────────────────────────────────

class _SecondaryAction extends StatelessWidget {
  const _SecondaryAction({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(GridTokens.rMd),
        child: Ink(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            color: context.gridColors.surface2,
            borderRadius: BorderRadius.circular(GridTokens.rMd),
            border: Border.all(color: context.gridColors.hairline, width: 1),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 16, color: context.gridColors.mint),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.getFont(
                    'Geist',
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: context.gridColors.text,
                    letterSpacing: -0.005,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
