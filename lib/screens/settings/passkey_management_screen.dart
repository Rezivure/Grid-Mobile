import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:grid_frontend/l10n/l10n.dart';
import 'package:intl/intl.dart';
import 'package:passkeys/types.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:grid_frontend/services/in_app_notifier.dart';
import 'package:grid_frontend/services/passkey_service.dart';
import 'package:grid_frontend/styles/tokens.dart';
import 'package:grid_frontend/styles/grid_colors.dart';
import 'package:grid_frontend/widgets/grid/grid_button.dart';
import 'package:grid_frontend/widgets/grid/grid_mono.dart';
import 'package:grid_frontend/widgets/grid/grid_segmented.dart';

class PasskeyManagementScreen extends StatefulWidget {
  const PasskeyManagementScreen({Key? key}) : super(key: key);

  @override
  State<PasskeyManagementScreen> createState() =>
      _PasskeyManagementScreenState();
}

class _PasskeyManagementScreenState extends State<PasskeyManagementScreen> {
  final PasskeyService _passkeyService = PasskeyService();
  List<PasskeyInfo> _passkeys = [];
  bool _isLoading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadPasskeys();
  }

  Future<String?> _getJwt() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString('loginToken');
  }

  Future<void> _loadPasskeys() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });

    try {
      final jwt = await _getJwt();
      if (jwt == null) {
        setState(() {
          _error = L10n.current.accountNotAuthenticated;
          _isLoading = false;
        });
        return;
      }

      final passkeys = await _passkeyService.listPasskeys(jwt);
      setState(() {
        _passkeys = passkeys;
        _isLoading = false;
      });
    } catch (e) {
      debugPrint('Load passkeys error: $e');
      setState(() {
        _error = L10n.current.passkeyLoadFailed;
        _isLoading = false;
      });
    }
  }

  Future<void> _addPasskey() async {
    try {
      final jwt = await _getJwt();
      if (jwt == null) return;

      setState(() => _isLoading = true);
      await _passkeyService.registerPasskey(jwt);

      _showStyledSnackBar(L10n.current.passkeyAdded,
          subtext: L10n.current.passkeyAddedSubtext);

      await _loadPasskeys();
    } on ExcludeCredentialsCanNotBeRegisteredException {
      setState(() => _isLoading = false);
      _showStyledSnackBar(L10n.current.passkeyAlreadyRegistered,
          subtext: L10n.current.passkeyAlreadyRegisteredSubtext);
    } on PasskeyAuthCancelledException {
      setState(() => _isLoading = false);
    } catch (e) {
      setState(() => _isLoading = false);
      final isUnsupported = e.toString().contains('not expected challenge');
      final message = isUnsupported
          ? L10n.current.passkeyProviderUnsupported
          : L10n.current.passkeyAddFailed;
      _showStyledSnackBar(
        message,
        isError: true,
        subtext: isUnsupported ? null : L10n.current.passkeyPleaseTryAgain,
      );
    }
  }

  void _showStyledSnackBar(String message, {bool isError = false, String? subtext}) {
    InAppNotifier.instance.show(
      title: message,
      message: subtext,
      variant: isError
          ? InAppNotificationVariant.error
          : InAppNotificationVariant.success,
    );
  }

  Future<void> _deletePasskey(PasskeyInfo passkey) async {
    final confirmed = await showDialog<bool>(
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
                    borderRadius: const BorderRadius.only(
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
                          borderRadius: BorderRadius.circular(GridTokens.rMd),
                        ),
                        alignment: Alignment.center,
                        child: Icon(
                          Icons.delete_outline,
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
                              context.l10n.passkeyDeleteTitle,
                              style: GoogleFonts.getFont(
                                'Geist',
                                fontSize: 17,
                                fontWeight: FontWeight.w600,
                                color: context.gridColors.text,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              context.l10n.passkeyDeleteSubtitle,
                              style: GoogleFonts.getFont(
                                'Geist',
                                fontSize: 13,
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
                  padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
                  child: Column(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: context.gridColors.surface2,
                          borderRadius:
                              BorderRadius.circular(GridTokens.rMd),
                          border: Border.all(color: context.gridColors.hairline),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.warning_amber_rounded,
                              color: context.gridColors.amber,
                              size: 18,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                context.l10n.passkeyDeleteWarning,
                                style: GoogleFonts.getFont(
                                  'Geist',
                                  fontSize: 13,
                                  color: context.gridColors.text2,
                                  height: 1.35,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 18),
                      Row(
                        children: [
                          Expanded(
                            child: GridButton(
                              label: context.l10n.commonCancel,
                              style: GridButtonStyle.secondary,
                              onPressed: () =>
                                  Navigator.pop(context, false),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: GridButton(
                              label: context.l10n.commonDelete,
                              style: GridButtonStyle.danger,
                              onPressed: () =>
                                  Navigator.pop(context, true),
                            ),
                          ),
                        ],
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

    if (confirmed != true) return;

    try {
      final jwt = await _getJwt();
      if (jwt == null) return;

      setState(() => _isLoading = true);
      await _passkeyService.deletePasskey(jwt, passkey.credentialId);
      _showStyledSnackBar(L10n.current.passkeyDeleted,
          subtext: L10n.current.passkeyDeletedSubtext);
      await _loadPasskeys();
    } catch (e) {
      setState(() => _isLoading = false);
      final isOnlyPasskey = e.toString().contains('only passkey');
      final message = isOnlyPasskey
          ? L10n.current.passkeyCannotDeleteOnly
          : L10n.current.passkeyDeleteFailed;
      _showStyledSnackBar(
        message,
        isError: true,
        subtext: isOnlyPasskey
            ? L10n.current.passkeyCannotDeleteOnlySubtext
            : L10n.current.passkeyPleaseTryAgain,
      );
    }
  }

  Future<void> _renamePasskey(PasskeyInfo passkey) async {
    final controller = TextEditingController(text: passkey.name ?? '');
    final name = await showDialog<String>(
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
                    color: context.gridColors.mintFaint,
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
                          color: context.gridColors.mintSoft,
                          borderRadius: BorderRadius.circular(GridTokens.rMd),
                        ),
                        alignment: Alignment.center,
                        child: Icon(
                          Icons.edit,
                          color: context.gridColors.mint,
                          size: 20,
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              context.l10n.passkeyRenameTitle,
                              style: GoogleFonts.getFont(
                                'Geist',
                                fontSize: 17,
                                fontWeight: FontWeight.w600,
                                color: context.gridColors.text,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              context.l10n.passkeyRenameSubtitle,
                              style: GoogleFonts.getFont(
                                'Geist',
                                fontSize: 13,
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
                  padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
                  child: Column(
                    children: [
                      TextField(
                        controller: controller,
                        autofocus: true,
                        style: GoogleFonts.getFont(
                          'Geist',
                          fontSize: 15,
                          color: context.gridColors.text,
                        ),
                        cursorColor: context.gridColors.mint,
                        decoration: InputDecoration(
                          hintText: context.l10n.passkeyRenameHint,
                          hintStyle: GoogleFonts.getFont(
                            'Geist',
                            color: context.gridColors.text3,
                            fontSize: 15,
                          ),
                          filled: true,
                          fillColor: context.gridColors.surface2,
                          border: OutlineInputBorder(
                            borderRadius:
                                BorderRadius.circular(GridTokens.rMd),
                            borderSide:
                                BorderSide(color: context.gridColors.hairline),
                          ),
                          enabledBorder: OutlineInputBorder(
                            borderRadius:
                                BorderRadius.circular(GridTokens.rMd),
                            borderSide:
                                BorderSide(color: context.gridColors.hairline),
                          ),
                          focusedBorder: OutlineInputBorder(
                            borderRadius:
                                BorderRadius.circular(GridTokens.rMd),
                            borderSide: BorderSide(
                              color: context.gridColors.mint,
                              width: 1.5,
                            ),
                          ),
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 14,
                          ),
                        ),
                        onSubmitted: (value) =>
                            Navigator.pop(context, value.trim()),
                      ),
                      const SizedBox(height: 18),
                      Row(
                        children: [
                          Expanded(
                            child: GridButton(
                              label: context.l10n.commonCancel,
                              style: GridButtonStyle.secondary,
                              onPressed: () => Navigator.pop(context),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: GridButton(
                              label: context.l10n.commonSave,
                              style: GridButtonStyle.primary,
                              onPressed: () => Navigator.pop(
                                context,
                                controller.text.trim(),
                              ),
                            ),
                          ),
                        ],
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

    if (name == null || name.isEmpty) return;

    try {
      final jwt = await _getJwt();
      if (jwt == null) return;

      await _passkeyService.renamePasskey(jwt, passkey.credentialId, name);
      await _loadPasskeys();
    } catch (e) {
      _showStyledSnackBar(L10n.current.passkeyRenameFailed,
          isError: true, subtext: L10n.current.passkeyPleaseTryAgain);
    }
  }

  Future<void> _showPasskeyMenu(PasskeyInfo passkey) async {
    final action = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (context) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            child: Container(
              decoration: BoxDecoration(
                color: context.gridColors.surface,
                borderRadius: BorderRadius.circular(GridTokens.rLg),
                border: Border.all(color: context.gridColors.hairline),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _menuRow(
                    icon: Icons.edit_outlined,
                    label: context.l10n.passkeyRename,
                    onTap: () => Navigator.pop(context, 'rename'),
                  ),
                  Divider(
                    height: 1,
                    thickness: 1,
                    color: context.gridColors.hairline,
                  ),
                  _menuRow(
                    icon: Icons.delete_outline,
                    label: context.l10n.commonDelete,
                    color: context.gridColors.danger,
                    onTap: () => Navigator.pop(context, 'delete'),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );

    if (action == 'rename') {
      await _renamePasskey(passkey);
    } else if (action == 'delete') {
      await _deletePasskey(passkey);
    }
  }

  Widget _menuRow({
    required IconData icon,
    required String label,
    Color? color,
    required VoidCallback onTap,
  }) {
    final fg = color ?? context.gridColors.text;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
          child: Row(
            children: [
              Icon(icon, size: 20, color: fg),
              const SizedBox(width: 14),
              Text(
                label,
                style: GoogleFonts.getFont(
                  'Geist',
                  fontSize: 15,
                  fontWeight: FontWeight.w500,
                  color: fg,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.gridColors.bg,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: true,
        title: Text(
          context.l10n.passkeyTitle,
          style: GoogleFonts.getFont(
            'Geist',
            fontSize: 17,
            fontWeight: FontWeight.w600,
            color: context.gridColors.text,
            letterSpacing: -0.01,
          ),
        ),
        leading: IconButton(
          icon: Icon(Icons.arrow_back, color: context.gridColors.text),
          onPressed: () => Navigator.pop(context),
        ),
        actions: [
          if (!_isLoading && _error == null)
            Padding(
              padding: const EdgeInsetsDirectional.only(end: 8),
              child: IconButton(
                tooltip: context.l10n.passkeyAddTooltip,
                icon: Icon(Icons.add, color: context.gridColors.mint),
                onPressed: _addPasskey,
              ),
            ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: _isLoading
            ? Center(
                child: CircularProgressIndicator(
                  color: context.gridColors.mint,
                ),
              )
            : _error != null
                ? _buildErrorState()
                : _buildContent(),
      ),
    );
  }

  Widget _buildErrorState() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                color: context.gridColors.dangerSoft,
                borderRadius: BorderRadius.circular(GridTokens.rLg),
              ),
              alignment: Alignment.center,
              child: Icon(
                Icons.error_outline,
                size: 28,
                color: context.gridColors.danger,
              ),
            ),
            const SizedBox(height: 16),
            Text(
              _error!,
              style: GoogleFonts.getFont(
                'Geist',
                fontSize: 15,
                color: context.gridColors.text2,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 20),
            GridButton(
              label: context.l10n.commonRetry,
              expand: false,
              onPressed: _loadPasskeys,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildContent() {
    return RefreshIndicator(
      onRefresh: _loadPasskeys,
      color: context.gridColors.mint,
      backgroundColor: context.gridColors.surface,
      strokeWidth: 2.5,
      displacement: 20,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          _buildInfoCard(),
          const SizedBox(height: 8),
          GridSectionHeader(
            text: context.l10n.passkeyYourPasskeys,
            trailing: _passkeys.isEmpty
                ? null
                : GridMono(
                    context.l10n.passkeyActiveCount(_passkeys.length),
                    color: context.gridColors.text3,
                    size: 10.5,
                    letterSpacing: 0.12,
                  ),
          ),
          if (_passkeys.isEmpty)
            _buildEmptyState()
          else
            ..._passkeys.asMap().entries.map((entry) {
              final isFirst = entry.key == 0;
              return Padding(
                padding: EdgeInsets.only(
                  top: entry.key == 0 ? 4 : 10,
                ),
                child: _buildPasskeyCard(
                  entry.value,
                  isCurrentDevice: isFirst,
                ),
              );
            }),
        ],
      ),
    );
  }

  Widget _buildInfoCard() {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: context.gridColors.mintFaint,
        borderRadius: BorderRadius.circular(GridTokens.rLg),
        border: Border.all(color: context.gridColors.mintSoft),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.shield_outlined,
            color: context.gridColors.mint,
            size: 18,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              context.l10n.passkeyInfo,
              style: GoogleFonts.getFont(
                'Geist',
                fontSize: 13,
                color: context.gridColors.text2,
                height: 1.4,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState() {
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 12),
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: context.gridColors.surface,
        borderRadius: BorderRadius.circular(GridTokens.rLg),
        border: Border.all(color: context.gridColors.hairline),
      ),
      child: Column(
        children: [
          Container(
            width: 56,
            height: 56,
            decoration: BoxDecoration(
              color: context.gridColors.mintFaint,
              borderRadius: BorderRadius.circular(GridTokens.rLg),
            ),
            alignment: Alignment.center,
            child: Icon(
              Icons.fingerprint,
              size: 28,
              color: context.gridColors.mint,
            ),
          ),
          const SizedBox(height: 14),
          Text(
            context.l10n.passkeyEmptyTitle,
            style: GoogleFonts.getFont(
              'Geist',
              fontSize: 16,
              fontWeight: FontWeight.w600,
              color: context.gridColors.text,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            context.l10n.passkeyEmptyBody,
            style: GoogleFonts.getFont(
              'Geist',
              fontSize: 13,
              color: context.gridColors.text2,
            ),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }

  Widget _buildPasskeyCard(
    PasskeyInfo passkey, {
    required bool isCurrentDevice,
  }) {
    final name = passkey.name ??
        (passkey.backedUp
            ? context.l10n.passkeyDefaultNameSynced
            : context.l10n.passkeyDefaultNameSecurityKey);
    final typeLabel = passkey.backedUp
        ? context.l10n.passkeyTypeSynced
        : context.l10n.passkeyTypeHardware;
    final tileBg =
        passkey.backedUp ? context.gridColors.mintFaint : context.gridColors.amberSoft;
    final iconColor =
        passkey.backedUp ? context.gridColors.mint : context.gridColors.amber;
    final icon = passkey.backedUp
        ? Icons.lock_outline_rounded
        : Icons.usb_rounded;

    final addedText = _formatAdded(passkey.createdAt);
    final lastUsedText = _formatLastUsed(passkey.lastUsedAt);
    final metaText = lastUsedText != null
        ? '$addedText · $lastUsedText'
        : addedText;

    final isHighlight = isCurrentDevice;
    final cardBg = isHighlight ? context.gridColors.mintFaint : context.gridColors.surface;
    final cardBorder = isHighlight
        ? Border.all(color: context.gridColors.mintSoft)
        : Border.all(color: context.gridColors.hairline);

    return Dismissible(
      key: Key(passkey.credentialId),
      direction: DismissDirection.endToStart,
      background: Container(
        alignment: AlignmentDirectional.centerEnd,
        padding: const EdgeInsets.symmetric(horizontal: 20),
        decoration: BoxDecoration(
          color: context.gridColors.dangerSoft,
          borderRadius: BorderRadius.circular(GridTokens.rLg),
        ),
        child: Icon(Icons.delete_outline, color: context.gridColors.danger),
      ),
      confirmDismiss: (_) async {
        _deletePasskey(passkey);
        return false;
      },
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: () => _renamePasskey(passkey),
          borderRadius: BorderRadius.circular(GridTokens.rLg),
          child: Ink(
            decoration: BoxDecoration(
              color: cardBg,
              borderRadius: BorderRadius.circular(GridTokens.rLg),
              border: cardBorder,
            ),
            child: Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(14, 14, 6, 14),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: tileBg,
                      borderRadius: BorderRadius.circular(GridTokens.rMd),
                    ),
                    alignment: Alignment.center,
                    child: Icon(icon, color: iconColor, size: 20),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 160),
                              child: Text(
                                name,
                                style: GoogleFonts.getFont(
                                  'Geist',
                                  fontSize: 15,
                                  fontWeight: FontWeight.w600,
                                  color: context.gridColors.text,
                                  letterSpacing: -0.01,
                                ),
                                overflow: TextOverflow.ellipsis,
                                maxLines: 1,
                              ),
                            ),
                            _MonoChip(
                              label: typeLabel,
                              bg: passkey.backedUp
                                  ? context.gridColors.mintSoft
                                  : context.gridColors.amberSoft,
                              fg: passkey.backedUp
                                  ? context.gridColors.mint
                                  : context.gridColors.amber,
                            ),
                            if (isCurrentDevice)
                              _MonoChip(
                                label: context.l10n.passkeyThisDevice,
                                bg: context.gridColors.surface2,
                                fg: context.gridColors.text2,
                              ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        GridMono(
                          metaText,
                          size: 10.5,
                          color: context.gridColors.text3,
                          letterSpacing: 0.08,
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    onPressed: () => _showPasskeyMenu(passkey),
                    icon: Icon(
                      Icons.more_horiz,
                      color: context.gridColors.text2,
                      size: 20,
                    ),
                    splashRadius: 20,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  String _formatAdded(DateTime? dt) {
    if (dt == null) return context.l10n.passkeyAddedUnknown;
    return context.l10n
        .passkeyAddedOn(DateFormat.MMMd().format(dt).toUpperCase());
  }

  String? _formatLastUsed(DateTime? dt) {
    if (dt == null) return null;
    final l10n = context.l10n;
    final now = DateTime.now();
    final diff = now.difference(dt);
    if (diff.inMinutes < 1) return l10n.passkeyLastUsedJustNow;
    if (diff.inMinutes < 60) {
      return l10n.passkeyLastUsedMinutes(diff.inMinutes);
    }
    if (diff.inHours < 24) {
      return l10n.passkeyLastUsedHours(diff.inHours);
    }
    if (diff.inDays == 1) return l10n.passkeyLastUsedYesterday;
    if (diff.inDays < 7) return l10n.passkeyLastUsedDays(diff.inDays);
    if (diff.inDays < 30) {
      return l10n.passkeyLastUsedWeeks((diff.inDays / 7).floor());
    }
    if (diff.inDays < 365) {
      return l10n.passkeyLastUsedMonths((diff.inDays / 30).floor());
    }
    return l10n.passkeyLastUsedYears((diff.inDays / 365).floor());
  }
}

class _MonoChip extends StatelessWidget {
  const _MonoChip({
    required this.label,
    required this.bg,
    required this.fg,
  });

  final String label;
  final Color bg;
  final Color fg;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(6),
      ),
      child: GridMono(
        label,
        size: 9.5,
        color: fg,
        letterSpacing: 0.12,
      ),
    );
  }
}
