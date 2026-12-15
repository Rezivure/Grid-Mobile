import 'package:flutter/material.dart';
import 'package:grid_frontend/l10n/l10n.dart';
import 'package:grid_frontend/l10n/language_names.dart';
import 'package:grid_frontend/services/locale_controller.dart';
import 'package:grid_frontend/screens/settings/language_settings_screen.dart';
import 'package:latlong2/latlong.dart' as ll;
import 'package:grid_frontend/services/room_service.dart';
import 'package:provider/provider.dart';
import 'package:matrix/matrix.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'account_deletion_screen.dart';
import '../../services/account_deletion_service.dart';
import '../../services/sync_manager.dart';
import '/services/database_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:grid_frontend/services/location_manager.dart';
import 'package:grid_frontend/services/in_app_notifier.dart';
import 'package:grid_frontend/services/sharing_state_notifier.dart';
import 'package:grid_frontend/services/theme_controller.dart';
import 'package:grid_frontend/services/location/home_geofence_service.dart';
import 'package:grid_frontend/services/location/location_dispatch.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:flutter/services.dart';
import 'package:grid_frontend/utilities/error_report.dart';
import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart' as http_parser;
import 'dart:async';
import 'dart:convert';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:grid_frontend/utilities/utils.dart' as utils;
import 'package:image_picker/image_picker.dart';
import 'package:image_cropper/image_cropper.dart';
import 'dart:io';
import 'dart:typed_data';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:encrypt/encrypt.dart' as encrypt;
import 'package:grid_frontend/services/secure_storage_provider.dart';
import 'package:grid_frontend/widgets/user_avatar.dart';
import 'package:grid_frontend/widgets/user_avatar_bloc.dart';
import 'package:grid_frontend/services/avatar_announcement_service.dart';
import 'package:grid_frontend/services/avatar_cache_service.dart';
import 'package:grid_frontend/blocs/avatar/avatar_bloc.dart';
import 'package:grid_frontend/blocs/avatar/avatar_event.dart';
import 'package:grid_frontend/blocs/contacts/contacts_bloc.dart';
import 'package:grid_frontend/blocs/contacts/contacts_event.dart';
import 'package:grid_frontend/blocs/groups/groups_bloc.dart';
import 'package:grid_frontend/blocs/groups/groups_event.dart';
import 'package:grid_frontend/blocs/invitations/invitations_bloc.dart';
import 'package:grid_frontend/blocs/invitations/invitations_event.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:grid_frontend/screens/settings/subscription_screen.dart';
import 'package:grid_frontend/screens/settings/passkey_management_screen.dart';
import 'linked_agents_screen.dart';
import 'package:grid_frontend/screens/settings/password_setup_screen.dart';
import 'package:grid_frontend/services/password_auth_service.dart';
import 'package:grid_frontend/screens/settings/developer_tools_screen.dart';
import 'package:grid_frontend/screens/settings/encryption_keys_screen.dart';
import 'package:grid_frontend/screens/settings/home_location_picker_screen.dart';
import 'package:grid_frontend/services/home_location_signals.dart';
import 'package:grid_frontend/screens/settings/profile_photo_screen.dart';
import 'package:grid_frontend/screens/settings/appearance_settings_screen.dart';
import 'package:grid_frontend/screens/map/grid_map_style.dart';
import 'package:grid_frontend/screens/settings/sharing_mode_screen.dart';
import 'package:grid_frontend/screens/settings/speed_units_screen.dart';
import 'package:grid_frontend/services/units_controller.dart';
import 'dart:io' show Platform;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../styles/tokens.dart';
import '../../styles/grid_colors.dart';
import '../../widgets/grid/grid_avatar.dart';
import '../../widgets/grid/grid_button.dart';
import '../../widgets/grid/grid_mono.dart';
import '../../widgets/grid/grid_segmented.dart';

class SettingsPage extends StatefulWidget {
  @override
  _SettingsPageState createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  // Static cache for avatar to persist across widget recreations
  static final Map<String, Uint8List> _avatarCache = {};
  static final Map<String, String> _avatarUriCache = {};

  String? deviceID;
  String? identityKey;
  String _selectedProxy = 'None';
  TextEditingController _customProxyController = TextEditingController();
  String _appVersion = '';
  String _buildNumber = '';
  bool _incognitoMode = false;
  SharingMode _sharingMode = SharingMode.balanced;
  bool _autoPauseAtHome = false;
  bool _homeLocationSet = false;

  /// Whether this account already has a password, so the tile can read
  /// "Change password" instead of "Set a password". Defaults to false so the
  /// first paint is the honest one for a passkey-only user; it is corrected as
  /// soon as /auth/password/status answers.
  bool _hasPassword = false;
  String? _userID;
  String? _username;
  String? _localpart;
  String? _displayName;
  bool _isEditingDisplayName = false;
  Uint8List? _avatarBytes;
  bool _isLoadingAvatar = false;
  String? _cachedAvatarUri; // Track the URI to avoid re-downloading
  bool _hasLoadedAvatar = false; // Track if we've attempted to load avatar
  int _avatarUpdateCounter = 0; // Force UserAvatar widget rebuild

  // Hidden dev-tools easter egg: 5 taps on the footer within a 3s rolling
  // window opens the Developer Tools screen.
  int _devTapCount = 0;
  DateTime? _lastDevTapAt;

  void _onFooterTapped() {
    final now = DateTime.now();
    if (_lastDevTapAt != null && now.difference(_lastDevTapAt!) <= const Duration(seconds: 3)) {
      _devTapCount += 1;
    } else {
      _devTapCount = 1;
    }
    _lastDevTapAt = now;
    if (_devTapCount >= 5) {
      _devTapCount = 0;
      _lastDevTapAt = null;
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => const DeveloperToolsScreen(),
        ),
      );
    }
  }

  @override
  void initState() {
    super.initState();
    _getDeviceAndIdentityKey();
    _loadUser();
    _loadPasswordStatus();
    _loadIncognitoState();
    _loadSharingMode();
    _loadAutoPauseAtHomeState();
    _loadCachedAvatar();
    _loadAppVersion();
  }

  /// Best-effort: if GAUTH is unreachable the tile just keeps saying
  /// "Set a password", which the setup screen re-checks anyway.
  Future<void> _loadPasswordStatus() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final jwt = prefs.getString('loginToken');
      if (jwt == null) return;
      final status = await PasswordAuthService().status(jwt);
      if (!mounted) return;
      setState(() => _hasPassword = status.hasPassword);
    } catch (e) {
      debugPrint('Could not load password status: $e');
    }
  }

  Future<void> _loadAppVersion() async {
    final packageInfo = await PackageInfo.fromPlatform();
    setState(() {
      _appVersion = 'v${packageInfo.version}';
      _buildNumber = packageInfo.buildNumber;
    });
  }

  bool isCustomHomeserver() {
    final roomService = Provider.of<RoomService>(context, listen: false);
    final homeserver = roomService.getMyHomeserver();
    return utils.isCustomHomeserver(homeserver);
  }

  Future<void> _loadUser() async {
    try {
      final client = Provider.of<Client>(context, listen: false);
      final prefs = await SharedPreferences.getInstance();
      bool isCustomServer = isCustomHomeserver();
      setState(() {
        _userID = client.userID?.replaceAll('@', '');
        _localpart = _userID?.split(':')[0].replaceAll('@', '') ?? L10n.current.settingsUnknownUser;
        _username = isCustomServer ? _userID : _userID?.split(':')[0].replaceAll('@', '') ?? L10n.current.settingsUnknownUser;
        _displayName = prefs.getString('displayName') ?? _username;
      });
    } catch (e) {
      print('Error loading user: $e');
      setState(() {
        _username = L10n.current.settingsUnknownUser;
        _displayName = L10n.current.settingsUnknownUser;
      });
    }
  }

  Future<void> _loadIncognitoState() async {
    final sharingState = context.read<SharingStateNotifier>();
    if (!mounted) return;
    setState(() {
      _incognitoMode = sharingState.userIncognito;
    });
  }

  Future<void> _loadSharingMode() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      _sharingMode = SharingModePref.fromPrefValue(prefs.getString('sharing_mode'));
    });
  }

  Future<void> _loadAutoPauseAtHomeState() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString('home_location');
    setState(() {
      _autoPauseAtHome = prefs.getBool('auto_pause_at_home_enabled') ?? false;
      _homeLocationSet = saved != null && saved.trim().isNotEmpty;
    });
  }

  void _showExpandedAvatar(BuildContext context) {
    final client = Provider.of<Client>(context, listen: false);
    showDialog(
      context: context,
      barrierColor: Colors.black87,
      builder: (BuildContext context) {
        return Dialog(
          backgroundColor: Colors.transparent,
          insetPadding: EdgeInsets.all(20),
          child: GestureDetector(
            onTap: () => Navigator.of(context).pop(),
            child: Container(
              color: Colors.transparent,
              child: Center(
                child: Hero(
                  tag: 'settings_avatar_${client.userID}',
                  child: Container(
                    width: MediaQuery.of(context).size.width * 0.8,
                    height: MediaQuery.of(context).size.width * 0.8,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: Theme.of(context).colorScheme.surface,
                    ),
                    child: ClipOval(
                      child: UserAvatarBloc(
                        userId: client.userID ?? '',
                        size: MediaQuery.of(context).size.width * 0.8,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// Drives the user-facing 'Sharing mode' slider. [LocationDispatch.setMode]
  /// persists the choice to `sharing_mode` and swaps the `libre_location`
  /// preset; LocationManager is then told to re-apply its tracking config so
  /// the two do not push conflicting presets (#341).
  Future<void> _setSharingMode(SharingMode mode) async {
    if (_sharingMode == mode) return;
    final locationManager = Provider.of<LocationManager>(context, listen: false);
    try {
      await context.read<LocationDispatch>().setMode(mode);
    } catch (_) {}
    try {
      locationManager.setTrackingMode(mode.trackingMode);
    } catch (_) {}
    if (mounted) setState(() => _sharingMode = mode);
  }

  Future<void> _toggleIncognitoMode(bool value) async {
    final locationManager = Provider.of<LocationManager>(context, listen: false);
    final sharingState = context.read<SharingStateNotifier>();
    final homeGeofence = context.read<HomeGeofenceService>();

    setState(() {
      _incognitoMode = value;
    });

    // Read strings before the awaits; the page may be gone afterwards.
    final l10n = context.l10n;
    await sharingState.setUserIncognito(value);

    // Re-sync the home geofence: removed while sharing is off (region
    // monitoring otherwise keeps the OS location indicator on), restored
    // when sharing resumes.
    await homeGeofence.syncFromPrefs();

    if (value) {
      locationManager.stopTracking();
      InAppNotifier.instance.show(
        title: l10n.settingsSharingPausedTitle,
        message: l10n.settingsSharingPausedBody,
        variant: InAppNotificationVariant.info,
      );
    } else {
      locationManager.startTracking();
      InAppNotifier.instance.show(
        title: l10n.settingsSharingResumedTitle,
        message: l10n.settingsSharingResumedBody,
        variant: InAppNotificationVariant.success,
      );
    }
  }

  // ── Auto-pause at home ─────────────────────────────────
  //
  // Toggle + home-location prefs are owned here; the actual platform
  // geofence is registered by HomeGeofenceService, which we resync any
  // time any of these prefs change so add/remove happens immediately.
  Future<void> _syncHomeGeofence() async {
    try {
      await context.read<HomeGeofenceService>().syncFromPrefs();
    } catch (_) {
      // Provider may not be mounted in some test/preview surfaces — fine.
    }
  }

  Future<void> _onAutoPauseAtHomeToggled(bool requested) async {
    final prefs = await SharedPreferences.getInstance();

    if (!requested) {
      // Turning off: keep the saved home location, just clear the enabled flag.
      await prefs.setBool('auto_pause_at_home_enabled', false);
      await _syncHomeGeofence();
      if (!mounted) return;
      setState(() => _autoPauseAtHome = false);
      return;
    }

    // Turning on: ensure we have a saved home location first.
    final existing = prefs.getString('home_location');
    if (existing != null && existing.trim().isNotEmpty) {
      await prefs.setBool('auto_pause_at_home_enabled', true);
      await _syncHomeGeofence();
      if (!mounted) return;
      setState(() => _autoPauseAtHome = true);
      return;
    }

    // No home set — prompt the user to pick one on the map.
    final saved = await _promptSetHomeLocation();
    if (!mounted) return;
    if (!saved) {
      // User cancelled — leave the toggle off.
      setState(() => _autoPauseAtHome = false);
      return;
    }

    await prefs.setBool('auto_pause_at_home_enabled', true);
    await _syncHomeGeofence();
    if (!mounted) return;
    setState(() {
      _autoPauseAtHome = true;
      _homeLocationSet = true;
    });
  }

  /// Pushes the home-location picker so the user can re-pick their saved
  /// home spot. Overwrites the `home_location` + `home_radius` preferences.
  Future<void> _changeHomeLocation() async {
    final prefs = await SharedPreferences.getInstance();
    final initialRadius = prefs.getDouble('home_radius') ?? 25;
    final saved = prefs.getString('home_location')?.split(',');
    final initialCenter = saved != null && saved.length == 2
        ? ll.LatLng(double.tryParse(saved[0]) ?? double.nan,
            double.tryParse(saved[1]) ?? double.nan)
        : null;
    final picked = await Navigator.of(context).push<HomeLocationResult>(
      MaterialPageRoute(
        builder: (_) => HomeLocationPickerScreen(
          initialRadiusMeters: initialRadius,
          initialCenter: initialCenter,
        ),
      ),
    );
    if (picked == null || !mounted) return;

    await prefs.setString(
      'home_location',
      '${picked.latLng.latitude},${picked.latLng.longitude}',
    );
    await prefs.setDouble('home_radius', picked.radiusMeters);
    await _syncHomeGeofence();
    HomeLocationSignals.bump();
    if (!mounted) return;
    setState(() => _homeLocationSet = true);
    InAppNotifier.instance.show(
      title: context.l10n.settingsHomeUpdatedTitle,
      message: context.l10n.settingsHomeUpdatedBody,
      variant: InAppNotificationVariant.success,
    );
  }

  /// Clears the saved home location and turns the auto-pause toggle off,
  /// since the feature can't work without a saved location.
  Future<void> _clearHomeLocation() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('home_location');
    await prefs.remove('home_radius');
    await prefs.setBool('auto_pause_at_home_enabled', false);
    await _syncHomeGeofence();
    HomeLocationSignals.bump();
    if (!mounted) return;
    setState(() {
      _homeLocationSet = false;
      _autoPauseAtHome = false;
    });
    InAppNotifier.instance.show(
      title: context.l10n.settingsHomeClearedTitle,
      message: context.l10n.settingsHomeClearedBody,
      variant: InAppNotificationVariant.info,
    );
  }

  /// Shows the "Set your home location" bottom sheet and, if the user
  /// confirms, pushes the home-location picker. Returns `true` when a home
  /// location was successfully persisted.
  Future<bool> _promptSetHomeLocation() async {
    final shouldPick = await showModalBottomSheet<bool>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (sheetContext) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            child: Container(
              decoration: BoxDecoration(
                color: context.gridColors.surface,
                borderRadius: BorderRadius.circular(GridTokens.rLg),
                border: Border.all(color: context.gridColors.hairline),
              ),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 22, 20, 20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Center(
                      child: Container(
                        width: 56,
                        height: 56,
                        decoration: BoxDecoration(
                          color: context.gridColors.mintFaint,
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: context.gridColors.mintSoft,
                            width: 1,
                          ),
                        ),
                        alignment: Alignment.center,
                        child: Icon(
                          Icons.home_outlined,
                          color: context.gridColors.mint,
                          size: 26,
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      context.l10n.settingsHomeSheetTitle,
                      textAlign: TextAlign.center,
                      style: GoogleFonts.getFont(
                        'Geist',
                        color: context.gridColors.text,
                        fontSize: 18,
                        fontWeight: FontWeight.w600,
                        letterSpacing: -0.01,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      context.l10n.settingsHomeSheetBody,
                      textAlign: TextAlign.center,
                      style: GoogleFonts.getFont(
                        'Geist',
                        color: context.gridColors.text2,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w400,
                        height: 1.35,
                        letterSpacing: -0.005,
                      ),
                    ),
                    const SizedBox(height: 20),
                    GridButton(
                      label: context.l10n.settingsHomePickOnMap,
                      icon: Icons.map_outlined,
                      onPressed: () => Navigator.of(sheetContext).pop(true),
                    ),
                    const SizedBox(height: 8),
                    GridButton(
                      label: context.l10n.commonCancel,
                      style: GridButtonStyle.ghost,
                      onPressed: () => Navigator.of(sheetContext).pop(false),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );

    if (shouldPick != true || !mounted) return false;

    final picked = await Navigator.of(context).push<HomeLocationResult>(
      MaterialPageRoute(
        builder: (_) => const HomeLocationPickerScreen(),
      ),
    );

    if (picked == null) return false;

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      'home_location',
      '${picked.latLng.latitude},${picked.latLng.longitude}',
    );
    await prefs.setDouble('home_radius', picked.radiusMeters);
    await _syncHomeGeofence();
    HomeLocationSignals.bump();
    return true;
  }

  Future<void> _getDeviceAndIdentityKey() async {
    final client = Provider.of<Client>(context, listen: false);
    final deviceId = client.deviceID; // Get device ID
    final identityKey = client.identityKey; // Get identity key

    setState(() {
      this.deviceID = deviceId ?? L10n.current.settingsDeviceIdUnavailable;
      this.identityKey = identityKey.isNotEmpty ? identityKey : L10n.current.settingsIdentityKeyUnavailable;
    });
  }

  void _showInfoModal(String title, String content, {required bool isDevice}) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    showDialog(
      context: context,
      barrierDismissible: true,
      builder: (context) {
        return Dialog(
          backgroundColor: Colors.transparent,
          child: Container(
            constraints: BoxConstraints(
              maxWidth: MediaQuery.of(context).size.width * 0.9,
              maxHeight: MediaQuery.of(context).size.height * 0.7,
            ),
            decoration: BoxDecoration(
              color: colorScheme.background,
              borderRadius: BorderRadius.circular(20),
              boxShadow: [
                BoxShadow(
                  color: colorScheme.shadow.withOpacity(0.2),
                  blurRadius: 20,
                  offset: Offset(0, 10),
                ),
              ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Header Section
                Container(
                  padding: EdgeInsets.all(24),
                  decoration: BoxDecoration(
                    color: colorScheme.primary.withOpacity(0.05),
                    borderRadius: BorderRadius.only(
                      topLeft: Radius.circular(20),
                      topRight: Radius.circular(20),
                    ),
                    border: Border(
                      bottom: BorderSide(
                        color: colorScheme.outline.withOpacity(0.1),
                        width: 1,
                      ),
                    ),
                  ),
                  child: Row(
                    children: [
                      Container(
                        padding: EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: colorScheme.primary.withOpacity(0.15),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Icon(
                          isDevice ? Icons.device_hub : Icons.key,
                          color: colorScheme.primary,
                          size: 24,
                        ),
                      ),
                      SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              title,
                              style: TextStyle(
                                fontSize: 20,
                                fontWeight: FontWeight.bold,
                                color: colorScheme.onBackground,
                              ),
                            ),
                            SizedBox(height: 4),
                            Text(
                              context.l10n.settingsInfoTapHoldToCopy,
                              style: TextStyle(
                                fontSize: 14,
                                color: colorScheme.onBackground.withOpacity(0.6),
                              ),
                            ),
                          ],
                        ),
                      ),
                      Container(
                        decoration: BoxDecoration(
                          color: colorScheme.surface,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: IconButton(
                          icon: Icon(
                            Icons.close,
                            color: colorScheme.onSurface.withOpacity(0.6),
                          ),
                          onPressed: () => Navigator.pop(context),
                        ),
                      ),
                    ],
                  ),
                ),

                // Content Section
                Flexible(
                  child: Container(
                    width: double.infinity,
                    padding: EdgeInsets.all(24),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          context.l10n.settingsInfoValue,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: colorScheme.onBackground.withOpacity(0.7),
                          ),
                        ),
                        SizedBox(height: 12),
                        Container(
                          width: double.infinity,
                          padding: EdgeInsets.all(16),
                          decoration: BoxDecoration(
                            color: colorScheme.surface,
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(
                              color: colorScheme.outline.withOpacity(0.2),
                              width: 1,
                            ),
                          ),
                          child: SelectableText(
                            content,
                            style: TextStyle(
                              fontSize: 14,
                              color: colorScheme.onSurface,
                              fontFamily: 'monospace',
                              height: 1.4,
                            ),
                          ),
                        ),
                        SizedBox(height: 20),

                        // Info Section
                        Container(
                          padding: EdgeInsets.all(16),
                          decoration: BoxDecoration(
                            color: colorScheme.primary.withOpacity(0.05),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: colorScheme.primary.withOpacity(0.2),
                              width: 1,
                            ),
                          ),
                          child: Row(
                            children: [
                              Icon(
                                Icons.info_outline,
                                color: colorScheme.primary,
                                size: 20,
                              ),
                              SizedBox(width: 12),
                              Expanded(
                                child: Text(
                                  isDevice
                                      ? context.l10n.settingsInfoDeviceExplainer
                                      : context.l10n.settingsInfoKeyExplainer,
                                  style: TextStyle(
                                    fontSize: 13,
                                    color: colorScheme.primary,
                                    height: 1.3,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

                // Actions Section
                Container(
                  padding: EdgeInsets.all(24),
                  decoration: BoxDecoration(
                    border: Border(
                      top: BorderSide(
                        color: colorScheme.outline.withOpacity(0.1),
                        width: 1,
                      ),
                    ),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Container(
                          decoration: BoxDecoration(
                            color: colorScheme.surface,
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(
                              color: colorScheme.outline.withOpacity(0.3),
                              width: 1,
                            ),
                          ),
                          child: TextButton.icon(
                            onPressed: () {
                              // Copy to clipboard functionality would go here
                              Navigator.pop(context);
                              InAppNotifier.instance.show(
                                title: context.l10n.settingsInfoCopiedTitle(title),
                                message: context.l10n.settingsInfoCopiedBody,
                                variant: InAppNotificationVariant.success,
                              );
                            },
                            icon: Icon(
                              Icons.copy,
                              color: colorScheme.onSurface,
                              size: 18,
                            ),
                            label: Text(
                              context.l10n.commonCopy,
                              style: TextStyle(
                                color: colorScheme.onSurface,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                      ),
                      SizedBox(width: 12),
                      Expanded(
                        child: Container(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              colors: [
                                colorScheme.primary,
                                colorScheme.primary.withOpacity(0.8),
                              ],
                              begin: Alignment.topLeft,
                              end: Alignment.bottomRight,
                            ),
                            borderRadius: BorderRadius.circular(16),
                            boxShadow: [
                              BoxShadow(
                                color: colorScheme.primary.withOpacity(0.3),
                                blurRadius: 8,
                                offset: Offset(0, 4),
                              ),
                            ],
                          ),
                          child: TextButton(
                            onPressed: () => Navigator.pop(context),
                            style: TextButton.styleFrom(
                              backgroundColor: Colors.transparent,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(16),
                              ),
                            ),
                            child: Text(
                              context.l10n.commonClose,
                              style: TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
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

  Widget _buildAvatar(String username) {
    return ClipOval(
      child: GridAvatarFallback(
        name: _localpart!,
        size: 100,
      ),
    );
  }

  // In SettingsPage, update the _logout method:

  Future<void> _logout() async {
    final client = Provider.of<Client>(context, listen: false);
    final databaseService = Provider.of<DatabaseService>(context, listen: false);
    final sharedPreferences = await SharedPreferences.getInstance();
    final locationManager = Provider.of<LocationManager>(context, listen: false);
    final syncManager = Provider.of<SyncManager>(context, listen: false);
    final avatarBloc = context.read<AvatarBloc>();
    final contactsBloc = context.read<ContactsBloc>();
    final groupsBloc = context.read<GroupsBloc>();
    final invitationsBloc = context.read<InvitationsBloc>();

    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: true,
      builder: (context) => _buildSignOutDialog(),
    );

    if (confirmed ?? false) {
      try {
        print("[Logout] Starting logout process...");

        // 1. Stop all active services immediately
        print("[Logout] Stopping location tracking...");
        locationManager.stopTracking();

        // 2. Stop sync manager and clear its state
        print("[Logout] Stopping sync manager...");
        await syncManager.stopSync();
        // Wait a moment to ensure sync has stopped
        await Future.delayed(Duration(milliseconds: 100));

        print("[Logout] Clearing sync state...");
        await syncManager.clearAllState();
        syncManager.clearAllRoomMessages();

        // 3. Clear all BLoC states before touching databases
        print("[Logout] Clearing BLoC states...");
        avatarBloc.add(ClearAvatarCache());
        invitationsBloc.add(ClearInvitations());

        // Clear static caches
        _avatarCache.clear();
        _avatarUriCache.clear();

        // Wait for BLoC events to process
        await Future.delayed(Duration(milliseconds: 100));

        // 4. Logout from Matrix client (this handles its own database)
        print("[Logout] Logging out from Matrix...");
        try {
          if (client.isLogged()) {
            await client.logout();
            print("[Logout] Matrix logout successful");
          } else {
            print("[Logout] Client already logged out");
          }
        } catch (e) {
          print("[Logout] Error during Matrix logout: $e");
        }

        // 5. Clear local app database AFTER Matrix logout
        print("[Logout] Clearing local database...");
        await databaseService.deleteAndReinitialize();
        print("[Logout] Database cleared");

        // 6. Clear shared preferences (but preserve some app settings if needed)
        print("[Logout] Clearing preferences...");
        final preserveKeys = ['app_theme', 'onboarding_complete', 'speed_unit', LocaleController.prefsKey]; // Add keys you want to preserve
        final keysToRemove = sharedPreferences.getKeys().where((key) => !preserveKeys.contains(key)).toList();
        for (final key in keysToRemove) {
          await sharedPreferences.remove(key);
        }
        applySavedMapsUrl(sharedPreferences);

        print("[Logout] Logout complete, navigating to welcome screen");
        // Navigate to welcome screen
        Navigator.pushNamedAndRemoveUntil(context, '/welcome', (route) => false);
      } catch (e) {
        InAppNotifier.instance.show(
          title: context.l10n.settingsSignOutFailed,
          message: '$e',
          variant: InAppNotificationVariant.error,
        );
      }
    }
  }

  Future<void> _editDisplayName() async {
    final TextEditingController controller = TextEditingController(text: _displayName ?? _username);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    String? errorText;
    bool hasError = false;

    bool isValidName(String name) {
      final trimmedName = name.trim();
      if (trimmedName.isEmpty) return false;
      if (trimmedName.length < 3 || trimmedName.length > 14) return false;

      // Allow letters, numbers, spaces, emojis, and basic punctuation
      // This regex allows Unicode characters (including emojis)
      final invalidChars = RegExp(r'[<>"/\\|?*]'); // Only block truly problematic characters
      return !invalidChars.hasMatch(trimmedName);
    }

    final String? newDisplayName = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (BuildContext context) {
        return StatefulBuilder(
          builder: (context, setState) {
            return Dialog(
              backgroundColor: Colors.transparent,
              child: Container(
                constraints: BoxConstraints(
                  maxWidth: MediaQuery.of(context).size.width * 0.9,
                  maxHeight: MediaQuery.of(context).size.height * 0.7,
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
                                  context.l10n.settingsEditNameTitle,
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
                                  context.l10n.settingsEditNameSubtitle,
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
                    Flexible(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.fromLTRB(20, 18, 20, 0),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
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
                              maxLength: 14,
                              decoration: InputDecoration(
                                hintText: context.l10n.settingsEditNameHint,
                                hintStyle: GoogleFonts.getFont(
                                  'Geist',
                                  color: context.gridColors.text3,
                                  fontSize: 15,
                                ),
                                filled: true,
                                fillColor: context.gridColors.surface2,
                                prefixIcon: Icon(
                                  Icons.person_outline,
                                  color: context.gridColors.text3,
                                  size: 20,
                                ),
                                counterText: context.l10n.settingsEditNameCounter(controller.text.trim().length, 14),
                                counterStyle: GoogleFonts.getFont(
                                  'Geist',
                                  fontSize: 11,
                                  color: hasError ? context.gridColors.danger : context.gridColors.text3,
                                ),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(GridTokens.rMd),
                                  borderSide: BorderSide(
                                    color: hasError ? context.gridColors.danger : context.gridColors.hairline,
                                  ),
                                ),
                                enabledBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(GridTokens.rMd),
                                  borderSide: BorderSide(
                                    color: hasError ? context.gridColors.danger : context.gridColors.hairline,
                                  ),
                                ),
                                focusedBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(GridTokens.rMd),
                                  borderSide: BorderSide(
                                    color: hasError ? context.gridColors.danger : context.gridColors.mint,
                                    width: 1.5,
                                  ),
                                ),
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 14,
                                ),
                              ),
                              onChanged: (value) {
                                setState(() {
                                  hasError = !isValidName(value);
                                  if (hasError) {
                                    final trimmed = value.trim();
                                    if (trimmed.isEmpty) {
                                      errorText = context.l10n.settingsEditNameEmpty;
                                    } else if (trimmed.length < 3) {
                                      errorText = context.l10n.settingsEditNameTooShort(3);
                                    } else if (trimmed.length > 14) {
                                      errorText = context.l10n.settingsEditNameTooLong(14);
                                    } else {
                                      errorText = context.l10n.settingsEditNameInvalid;
                                    }
                                  } else {
                                    errorText = null;
                                  }
                                });
                              },
                            ),
                            if (errorText != null) ...[
                              const SizedBox(height: 6),
                              Text(
                                errorText!,
                                style: GoogleFonts.getFont(
                                  'Geist',
                                  fontSize: 12,
                                  color: context.gridColors.danger,
                                ),
                              ),
                            ],
                            const SizedBox(height: 14),
                            Container(
                              padding: const EdgeInsets.all(14),
                              decoration: BoxDecoration(
                                color: context.gridColors.surface2,
                                borderRadius: BorderRadius.circular(GridTokens.rMd),
                                border: Border.all(color: context.gridColors.hairline),
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    Icons.visibility_outlined,
                                    color: context.gridColors.text2,
                                    size: 18,
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Text(
                                      context.l10n.settingsEditNameVisibility,
                                      style: GoogleFonts.getFont(
                                        'Geist',
                                        fontSize: 13,
                                        fontWeight: FontWeight.w400,
                                        color: context.gridColors.text2,
                                        height: 1.35,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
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
                              onPressed: () => Navigator.pop(context),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: GridButton(
                              label: context.l10n.commonSave,
                              style: GridButtonStyle.primary,
                              onPressed: hasError
                                  ? null
                                  : () {
                                      if (isValidName(controller.text)) {
                                        Navigator.pop(context, controller.text.trim());
                                      }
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
      },
    );

    if (newDisplayName != null && newDisplayName.isNotEmpty && isValidName(newDisplayName)) {
      setState(() {
        _isEditingDisplayName = true; // Show spinner
      });

      try {
        final client = Provider.of<Client>(context, listen: false);
        final id = client.userID ?? '';
        if (id.isNotEmpty) {
          await client.setProfileField(id, 'displayname', {'displayname': newDisplayName});
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString('displayName', newDisplayName);
        }

        setState(() {
          _displayName = newDisplayName;
        });

        InAppNotifier.instance.show(
          title: context.l10n.settingsNameUpdatedTitle,
          message: context.l10n.settingsNameUpdatedBody,
          variant: InAppNotificationVariant.success,
        );
      } catch (e) {
        InAppNotifier.instance.show(
          title: context.l10n.settingsNameUpdateFailed,
          message: '$e',
          variant: InAppNotificationVariant.error,
        );
      } finally {
        setState(() {
          _isEditingDisplayName = false; // Hide spinner
        });
      }
    }
  }

  Future<void> _pickAndUploadAvatar({ImageSource? presetSource}) async {
    final colorScheme = Theme.of(context).colorScheme;
    final ImagePicker picker = ImagePicker();

    // When called from the new ProfilePhotoScreen we already know which
    // source the user picked, so skip the legacy in-method chooser.
    final ImageSource? source = presetSource ??
        await showDialog<ImageSource>(
          context: context,
          builder: (BuildContext context) {
            final theme = Theme.of(context);
            final colorScheme = theme.colorScheme;

            return Dialog(
              backgroundColor: Colors.transparent,
              child: Container(
                constraints: BoxConstraints(maxWidth: 360),
                decoration: BoxDecoration(
                  color: colorScheme.surface,
                  borderRadius: BorderRadius.circular(24),
                  boxShadow: [
                    BoxShadow(
                      color: colorScheme.shadow.withOpacity(0.15),
                      blurRadius: 20,
                      offset: Offset(0, 10),
                    ),
                  ],
                ),
                child: Padding(
                  padding: EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // Icon
                      Container(
                        width: 64,
                        height: 64,
                        decoration: BoxDecoration(
                          color: colorScheme.primary.withOpacity(0.1),
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          Icons.account_circle,
                          color: colorScheme.primary,
                          size: 32,
                        ),
                      ),
                      SizedBox(height: 16),

                      // Title
                      Text(
                        context.l10n.settingsPhotoSheetTitle,
                        style: theme.textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.bold,
                          color: colorScheme.onSurface,
                        ),
                      ),
                      SizedBox(height: 24),

                      // Options
                      InkWell(
                        onTap: () => Navigator.pop(context, ImageSource.camera),
                        borderRadius: BorderRadius.circular(16),
                        child: Container(
                          padding: EdgeInsets.all(16),
                          decoration: BoxDecoration(
                            color: colorScheme.primary.withOpacity(0.05),
                            borderRadius: BorderRadius.circular(16),
                          ),
                          child: Row(
                            children: [
                              Container(
                                width: 48,
                                height: 48,
                                decoration: BoxDecoration(
                                  color: colorScheme.primary.withOpacity(0.1),
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                child: Icon(
                                  Icons.camera_alt,
                                  color: colorScheme.primary,
                                  size: 24,
                                ),
                              ),
                              SizedBox(width: 16),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      context.l10n.settingsPhotoSheetTake,
                                      style: theme.textTheme.bodyLarge?.copyWith(
                                        fontWeight: FontWeight.w600,
                                        color: colorScheme.onSurface,
                                      ),
                                    ),
                                    SizedBox(height: 2),
                                    Text(
                                      context.l10n.settingsPhotoTakeSubtitle,
                                      style: theme.textTheme.bodySmall?.copyWith(
                                        color: colorScheme.onSurfaceVariant,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              Icon(
                                Icons.chevron_right,
                                color: colorScheme.onSurfaceVariant.withOpacity(0.5),
                              ),
                            ],
                          ),
                        ),
                      ),
                      SizedBox(height: 12),
                      InkWell(
                        onTap: () => Navigator.pop(context, ImageSource.gallery),
                        borderRadius: BorderRadius.circular(16),
                        child: Container(
                          padding: EdgeInsets.all(16),
                          decoration: BoxDecoration(
                            color: colorScheme.primary.withOpacity(0.05),
                            borderRadius: BorderRadius.circular(16),
                          ),
                          child: Row(
                            children: [
                              Container(
                                width: 48,
                                height: 48,
                                decoration: BoxDecoration(
                                  color: colorScheme.primary.withOpacity(0.1),
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                child: Icon(
                                  Icons.photo_library,
                                  color: colorScheme.primary,
                                  size: 24,
                                ),
                              ),
                              SizedBox(width: 16),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      context.l10n.settingsPhotoSheetChoose,
                                      style: theme.textTheme.bodyLarge?.copyWith(
                                        fontWeight: FontWeight.w600,
                                        color: colorScheme.onSurface,
                                      ),
                                    ),
                                    SizedBox(height: 2),
                                    Text(
                                      context.l10n.settingsPhotoSheetChooseSubtitle,
                                      style: theme.textTheme.bodySmall?.copyWith(
                                        color: colorScheme.onSurfaceVariant,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              Icon(
                                Icons.chevron_right,
                                color: colorScheme.onSurfaceVariant.withOpacity(0.5),
                              ),
                            ],
                          ),
                        ),
                      ),
                      SizedBox(height: 24),

                      // End-to-end encryption notice
                      Container(
                        padding: EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                        decoration: BoxDecoration(
                          color: colorScheme.primary.withOpacity(0.1),
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.lock_rounded,
                              size: 14,
                              color: colorScheme.primary,
                            ),
                            SizedBox(width: 6),
                            Text(
                              context.l10n.settingsPhotoSheetEncrypted,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: colorScheme.primary,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ),
                      ),
                      SizedBox(height: 16),

                      // Cancel button
                      TextButton(
                        onPressed: () => Navigator.pop(context),
                        style: TextButton.styleFrom(
                          minimumSize: Size(double.infinity, 48),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        child: Text(
                          context.l10n.commonCancel,
                          style: TextStyle(
                            color: colorScheme.onSurfaceVariant,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );

    if (source == null) return;

    try {
      // Add small delay for Android to prevent race condition
      if (Platform.isAndroid) {
        await Future.delayed(const Duration(milliseconds: 100));
      }

      // Pick image
      print('[Avatar] Starting image picker...');
      final XFile? image = await picker.pickImage(
        source: source,
        imageQuality: 85,
        maxWidth: 1024,
        maxHeight: 1024,
      );

      if (image == null) {
        print('[Avatar] Image picker cancelled');
        return;
      }

      print('[Avatar] Image picked successfully: ${image.path}');

      // Step 2: Apply circular cropping (skip on Android due to v8.0.2 crash)
      String finalImagePath;

      if (Platform.isIOS) {
        // iOS - use the cropper as normal
        CroppedFile? croppedFile;
        try {
          croppedFile = await ImageCropper().cropImage(
            sourcePath: image.path,
            uiSettings: [
              IOSUiSettings(
                title: context.l10n.settingsCropAvatar,
                aspectRatioLockEnabled: true,
                resetAspectRatioEnabled: false,
                aspectRatioPickerButtonHidden: true,
                rotateButtonsHidden: false,
                rotateClockwiseButtonHidden: false,
                doneButtonTitle: context.l10n.commonDone,
                cancelButtonTitle: context.l10n.commonCancel,
                aspectRatioPresets: [CropAspectRatioPreset.square],
                cropStyle: CropStyle.circle,
              ),
            ],
          );
        } catch (e) {
          print('Image cropper error: $e');
          return;
        }

        if (croppedFile == null) return;
        finalImagePath = croppedFile.path;
      } else {
        // Android - skip cropping for now due to crash bug
        print('[Avatar] Skipping cropper on Android due to plugin bug');
        finalImagePath = image.path;
      }

      // Step 2: Determine server type
      final client = Provider.of<Client>(context, listen: false);
      final roomService = Provider.of<RoomService>(context, listen: false);
      final homeserver = roomService.getMyHomeserver();
      final isCustomServer = utils.isCustomHomeserver(homeserver);

      // Log for debugging
      print('Avatar upload - Homeserver: $homeserver, IsCustom: $isCustomServer');

      if (isCustomServer) {
        // Step 6: Custom homeserver - Upload to Matrix media store
        await _uploadAvatarToMatrix(finalImagePath);
      } else {
        // Step 3: Default homeserver - Encrypt and upload to R2
        await _uploadAvatarToR2(finalImagePath);
      }
    } catch (e) {
      InAppNotifier.instance.show(
        title: context.l10n.settingsImageProcessFailed,
        message: '$e',
        variant: InAppNotificationVariant.error,
      );
    }
  }

  Future<void> _uploadAvatarToR2(String imagePath) async {
    final colorScheme = Theme.of(context).colorScheme;
    final secureStorage = SecureStorageProvider.instance();

    try {
      // Show subtle loading indicator
      showDialog(
        context: context,
        barrierDismissible: false,
        barrierColor: Colors.black12,
        builder: (context) => Center(
          child: Material(
            type: MaterialType.transparency,
            child: Container(
              width: 120,
              height: 120,
              decoration: BoxDecoration(
                color: colorScheme.surface,
                borderRadius: BorderRadius.circular(16),
                boxShadow: [
                  BoxShadow(
                    color: colorScheme.shadow.withOpacity(0.1),
                    blurRadius: 10,
                    offset: Offset(0, 4),
                  ),
                ],
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  SizedBox(
                    width: 40,
                    height: 40,
                    child: CircularProgressIndicator(
                      color: colorScheme.primary,
                      strokeWidth: 3,
                    ),
                  ),
                  SizedBox(height: 12),
                  Text(
                    context.l10n.settingsUploading,
                    style: TextStyle(
                      color: colorScheme.onSurface,
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      // Read image file
      final imageFile = File(imagePath);
      final imageBytes = await imageFile.readAsBytes();

      // Generate encryption key and IV
      final key = encrypt.Key.fromSecureRandom(32); // 256-bit key
      final iv = encrypt.IV.fromSecureRandom(16); // 128-bit IV

      // Encrypt the image
      final encrypter = encrypt.Encrypter(encrypt.AES(key));
      final encrypted = encrypter.encryptBytes(imageBytes, iv: iv);

      // Get JWT token
      final prefs = await SharedPreferences.getInstance();
      final jwt = prefs.getString('loginToken');

      if (jwt == null) {
        throw Exception(L10n.current.settingsNoAuthToken);
      }

      // Get middleware URL (GAUTH_URL)
      final middlewareUrl = dotenv.env['GAUTH_URL'];

      // Create multipart request to middleware
      final request = http.MultipartRequest(
        'POST',
        Uri.parse('$middlewareUrl/upload-profile-pic'),
      );

      // Add JWT token
      request.headers['Authorization'] = 'Bearer $jwt';

      // Add encrypted file
      request.files.add(
        http.MultipartFile.fromBytes(
          'file',
          encrypted.bytes,
          filename: 'avatar.enc',
          contentType: http_parser.MediaType('application', 'octet-stream'),
        ),
      );

      // Send request
      final streamedResponse = await request.send();
      final response = await http.Response.fromStream(streamedResponse);

      // Close loading dialog
      Navigator.of(context).pop();

      if (response.statusCode == 200) {
        final responseData = json.decode(response.body);
        final filename = responseData['filename'];

        // Construct CDN URL using the filename
        final cdnBaseUrl = dotenv.env['PROFILE_PIC_CDN_URL'] ?? 'https://profile-store.mygrid.app';
        ;
        final cdnUrl = '$cdnBaseUrl/$filename';

        // Store encryption metadata in secure storage
        final client = Provider.of<Client>(context, listen: false);
        final userId = client.userID ?? '';

        final avatarData = {
          'uri': cdnUrl,
          'key': key.base64,
          'iv': iv.base64,
          'filename': filename,
        };

        await secureStorage.write(
          key: 'avatar_$userId',
          value: json.encode(avatarData),
        );

        // Also store in Shar edPreferences for quick access
        await prefs.setString('avatar_uri', cdnUrl);
        await prefs.setBool('avatar_is_matrix', false);

        InAppNotifier.instance.show(
          title: context.l10n.settingsAvatarUpdatedTitle,
          message: context.l10n.settingsAvatarUpdatedBody,
          variant: InAppNotificationVariant.success,
        );

        // Step 4: Clear cache and reload the avatar to display it
        _avatarBytes = null;
        _cachedAvatarUri = null;
        _hasLoadedAvatar = false; // Reset flag to allow reload

        // Clear static cache for this user
        _avatarCache.remove(userId);
        _avatarUriCache.remove(userId);

        // Notify AvatarBloc about the update
        final avatarBloc = context.read<AvatarBloc>();
        avatarBloc.add(AvatarUpdateReceived(
          userId: userId,
          avatarUrl: cdnUrl,
          encryptionKey: key.base64,
          encryptionIv: iv.base64,
          isMatrixUrl: false,
        ));

        // Force rebuild to show the new avatar
        setState(() {});

        // Step 5: Broadcast avatar announcement to all rooms
        print('[Avatar Upload] Broadcasting avatar announcement to all rooms');
        final avatarService = AvatarAnnouncementService(client);
        await avatarService.broadcastProfPicToAllRooms();
      } else {
        throw Exception(L10n.current.settingsUploadFailed(response.body));
      }
    } catch (e) {
      // Close loading dialog if still open
      if (Navigator.canPop(context)) {
        Navigator.of(context).pop();
      }

      InAppNotifier.instance.show(
        title: context.l10n.settingsAvatarUploadFailed,
        message: '$e',
        variant: InAppNotificationVariant.error,
      );
    }
  }

  Future<void> _uploadAvatarToMatrix(String imagePath) async {
    final colorScheme = Theme.of(context).colorScheme;
    final secureStorage = SecureStorageProvider.instance();

    try {
      // Show subtle loading indicator
      showDialog(
        context: context,
        barrierDismissible: false,
        barrierColor: Colors.black12,
        builder: (context) => Center(
          child: Material(
            type: MaterialType.transparency,
            child: Container(
              width: 120,
              height: 120,
              decoration: BoxDecoration(
                color: colorScheme.surface,
                borderRadius: BorderRadius.circular(16),
                boxShadow: [
                  BoxShadow(
                    color: colorScheme.shadow.withOpacity(0.1),
                    blurRadius: 10,
                    offset: Offset(0, 4),
                  ),
                ],
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  SizedBox(
                    width: 40,
                    height: 40,
                    child: CircularProgressIndicator(
                      color: colorScheme.primary,
                      strokeWidth: 3,
                    ),
                  ),
                  SizedBox(height: 12),
                  Text(
                    context.l10n.settingsUploading,
                    style: TextStyle(
                      color: colorScheme.onSurface,
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      // Get Matrix client
      final client = Provider.of<Client>(context, listen: false);

      // Read image file
      final imageFile = File(imagePath);
      final imageBytes = await imageFile.readAsBytes();

      // Generate encryption key and IV (same as R2)
      final key = encrypt.Key.fromSecureRandom(32); // 256-bit key
      final iv = encrypt.IV.fromSecureRandom(16); // 128-bit IV

      // Encrypt the image
      final encrypter = encrypt.Encrypter(encrypt.AES(key));
      final encrypted = encrypter.encryptBytes(imageBytes, iv: iv);

      // Upload encrypted file to Matrix media store
      print('[Matrix Avatar] Starting upload of encrypted file to Matrix media store');
      final uploadResp = await client.uploadContent(
        encrypted.bytes,
        filename: 'avatar.enc',
        contentType: 'application/octet-stream',
      );
      print('[Matrix Avatar] Upload response: $uploadResp');

      // Close loading dialog
      Navigator.of(context).pop();

      if (uploadResp != null) {
        // Optionally set the avatar URL in Matrix profile (encrypted version)
        // This is optional - you might not want to set it since it's encrypted
        // print('[Matrix Avatar] Setting avatar URL in Matrix profile');
        // await client.setAvatarUrl(
        //   client.userID!,
        //   uploadResp,
        // );
        // print('[Matrix Avatar] Avatar URL set successfully');

        // Store the mxc URL and encryption keys in secure storage
        final userId = client.userID ?? '';
        print('[Matrix Avatar] Storing encrypted avatar data for user: $userId');
        final avatarData = {
          'uri': uploadResp.toString(),
          'key': key.base64,
          'iv': iv.base64,
          'isMatrix': true, // Flag to indicate this is a Matrix URL
        };

        await secureStorage.write(
          key: 'avatar_$userId',
          value: json.encode(avatarData),
        );
        print('[Matrix Avatar] Stored in secure storage');

        // Also store in SharedPreferences for quick access
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('avatar_uri', uploadResp.toString());
        await prefs.setBool('avatar_is_matrix', true);
        print('[Matrix Avatar] Stored in SharedPreferences');

        InAppNotifier.instance.show(
          title: context.l10n.settingsAvatarUpdatedTitle,
          message: context.l10n.settingsAvatarUpdatedBody,
          variant: InAppNotificationVariant.success,
        );

        // Step 4: Clear cache and reload the avatar to display it
        print('[Matrix Avatar] Clearing cache and reloading avatar');
        _avatarBytes = null;
        _cachedAvatarUri = null;
        _hasLoadedAvatar = false; // Reset flag to allow reload

        // Clear static cache for this user
        _avatarCache.remove(userId);
        _avatarUriCache.remove(userId);

        // Notify AvatarBloc about the update
        final avatarBloc = context.read<AvatarBloc>();
        avatarBloc.add(AvatarUpdateReceived(
          userId: userId,
          avatarUrl: uploadResp.toString(),
          encryptionKey: key.base64,
          encryptionIv: iv.base64,
          isMatrixUrl: true,
        ));

        // Force rebuild to show the new avatar
        setState(() {});

        print('[Matrix Avatar] Reload complete');

        // Step 5: Broadcast avatar announcement to all rooms
        print('[Matrix Avatar] Broadcasting avatar announcement to all rooms');
        final avatarService = AvatarAnnouncementService(client);
        await avatarService.broadcastProfPicToAllRooms();
      } else {
        throw Exception(L10n.current.settingsAvatarUploadMatrixFailed);
      }
    } catch (e) {
      // Close loading dialog if still open
      if (Navigator.canPop(context)) {
        Navigator.of(context).pop();
      }

      InAppNotifier.instance.show(
        title: context.l10n.settingsAvatarUploadFailed,
        message: '$e',
        variant: InAppNotificationVariant.error,
      );
    }
  }

  /// Clears the local user's avatar everywhere we cache it and broadcasts a
  /// removal announcement to all rooms so contacts can drop their cached
  /// copy. Server-side avatar deletion isn't supported, so the photo is left
  /// orphaned in storage — the UI falls back to the deterministic GridAvatar.
  Future<void> _removeAvatar() async {
    final client = Provider.of<Client>(context, listen: false);
    final userId = client.userID ?? '';
    final secureStorage = SecureStorageProvider.instance();
    final avatarBloc = context.read<AvatarBloc>();

    try {
      await secureStorage.delete(key: 'avatar_$userId');

      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('avatar_uri');
      await prefs.remove('avatar_is_matrix');
      await prefs.remove('avatar_is_matrix_$userId');
      await prefs.remove('avatar_fallback_$userId');

      _avatarBytes = null;
      _cachedAvatarUri = null;
      _hasLoadedAvatar = false;
      _avatarCache.remove(userId);
      _avatarUriCache.remove(userId);

      avatarBloc.add(ClearAvatarCache(userId));
      await UserAvatar.clearCache(userId);

      if (!mounted) return;
      setState(() {
        _avatarUpdateCounter += 1;
      });

      InAppNotifier.instance.show(
        title: context.l10n.settingsPhotoRemovedTitle,
        message: context.l10n.settingsPhotoRemovedBody,
        variant: InAppNotificationVariant.success,
      );

      unawaited(
        AvatarAnnouncementService(client).broadcastProfPicRemovalToAllRooms(),
      );
    } catch (e) {
      if (!mounted) return;
      InAppNotifier.instance.show(
        title: context.l10n.settingsAvatarRemoveFailed,
        message: '$e',
        variant: InAppNotificationVariant.error,
      );
    }
  }

  Future<void> _loadCachedAvatar() async {
    final client = Provider.of<Client>(context, listen: false);
    final userId = client.userID ?? '';

    // Check static cache first
    if (_avatarCache.containsKey(userId)) {
      print('[Avatar Load] Using avatar from static cache');
      setState(() {
        _avatarBytes = _avatarCache[userId];
        _cachedAvatarUri = _avatarUriCache[userId];
        _isLoadingAvatar = false;
      });
      return;
    }

    // Only load once per widget lifecycle
    if (_hasLoadedAvatar) {
      print('[Avatar Load] Already attempted load, skipping');
      return;
    }

    print('[Avatar Load] Starting avatar load - not in cache');
    _hasLoadedAvatar = true;

    try {
      setState(() {
        _isLoadingAvatar = true;
      });

      final secureStorage = SecureStorageProvider.instance();

      // First check if custom server (Matrix avatar)
      final prefs = await SharedPreferences.getInstance();
      final isMatrixAvatar = prefs.getBool('avatar_is_matrix') ?? false;

      if (isMatrixAvatar) {
        // For custom servers, check secure storage for encrypted avatar
        print('[Matrix Avatar Load] Loading avatar for Matrix user: $userId');

        final avatarDataStr = await secureStorage.read(key: 'avatar_$userId');
        if (avatarDataStr != null) {
          final avatarData = json.decode(avatarDataStr);
          final uri = avatarData['uri'];
          final keyBase64 = avatarData['key'];
          final ivBase64 = avatarData['iv'];

          if (uri != null && keyBase64 != null && ivBase64 != null) {
            // Parse mxc:// URL to get server name and media ID
            final mxcUri = Uri.parse(uri);
            final serverName = mxcUri.host;
            final mediaId = mxcUri.path.substring(1); // Remove leading /

            print('[Matrix Avatar Load] Downloading encrypted file from Matrix: server=$serverName, mediaId=$mediaId');
            print('[Matrix Avatar Load] Client logged in: ${client.isLogged()}');
            print('[Matrix Avatar Load] Access token present: ${client.accessToken != null}');
            print('[Matrix Avatar Load] Homeserver: ${client.homeserver}');

            Uint8List fileData;
            try {
              final file = await client.getContent(serverName, mediaId);
              fileData = file.data;
              print('[Matrix Avatar Load] Downloaded ${fileData.length} encrypted bytes');
            } catch (e) {
              print('[Matrix Avatar Load] Failed to download: $e');
              print('[Matrix Avatar Load] Error details: ${e.toString()}');
              // Re-throw to preserve original error handling
              rethrow;
            }

            // Decrypt
            final key = encrypt.Key.fromBase64(keyBase64);
            final iv = encrypt.IV.fromBase64(ivBase64);
            final encrypter = encrypt.Encrypter(encrypt.AES(key));

            // Convert to Encrypted object and decrypt
            final encrypted = encrypt.Encrypted(fileData);
            final decrypted = encrypter.decryptBytes(encrypted, iv: iv);

            final avatarBytes = Uint8List.fromList(decrypted);

            // Update static cache
            _avatarCache[userId] = avatarBytes;
            _avatarUriCache[userId] = uri;

            setState(() {
              _avatarBytes = avatarBytes;
              _cachedAvatarUri = uri; // Cache the Matrix URI
              _isLoadingAvatar = false;
            });
            print('[Matrix Avatar Load] Avatar decrypted and set in UI and cache');
          } else {
            print('[Matrix Avatar Load] Missing encryption keys or URI');
            setState(() {
              _isLoadingAvatar = false;
            });
          }
        } else {
          print('[Matrix Avatar Load] No avatar data in secure storage');
          setState(() {
            _isLoadingAvatar = false;
          });
        }
      } else {
        // For default servers, check secure storage
        final avatarDataStr = await secureStorage.read(key: 'avatar_$userId');
        if (avatarDataStr != null) {
          final avatarData = json.decode(avatarDataStr);
          final uri = avatarData['uri'];
          final keyBase64 = avatarData['key'];
          final ivBase64 = avatarData['iv'];

          if (uri != null && keyBase64 != null && ivBase64 != null) {
            // Download encrypted file
            // print('Downloading avatar from: $uri');
            final response = await http.get(Uri.parse(uri));
            // print('Response status: ${response.statusCode}');
            // print('Response content-type: ${response.headers['content-type']}');

            if (response.statusCode == 200) {
              // Check if response is HTML (error page)
              final contentType = response.headers['content-type'] ?? '';
              if (contentType.contains('text/html')) {
                // print('Error: Received HTML instead of image data');
                // print('Response body: ${response.body.substring(0, 200)}...');
                setState(() {
                  _isLoadingAvatar = false;
                });
                return;
              }

              // Decrypt
              final key = encrypt.Key.fromBase64(keyBase64);
              final iv = encrypt.IV.fromBase64(ivBase64);
              final encrypter = encrypt.Encrypter(encrypt.AES(key));

              // Convert response bytes to Encrypted object
              final encrypted = encrypt.Encrypted(response.bodyBytes);
              final decrypted = encrypter.decryptBytes(encrypted, iv: iv);

              final avatarBytes = Uint8List.fromList(decrypted);

              // Update static cache
              _avatarCache[userId] = avatarBytes;
              _avatarUriCache[userId] = uri;

              setState(() {
                _avatarBytes = avatarBytes;
                _cachedAvatarUri = uri; // Cache the URI
                _isLoadingAvatar = false;
              });
            } else {
              print('Failed to download avatar: ${response.statusCode}');
              setState(() {
                _isLoadingAvatar = false;
              });
            }
          } else {
            setState(() {
              _isLoadingAvatar = false;
            });
          }
        } else {
          setState(() {
            _isLoadingAvatar = false;
          });
        }
      }
    } catch (e) {
      print('Error loading cached avatar: $e');
      setState(() {
        _isLoadingAvatar = false;
      });
    }
  }

  Future<void> _deleteAccount() async {
    // first check which server in use
    final client = Provider.of<Client>(context, listen: false);
    if (usesGridDeletionServer(client.homeserver, dotenv.env['MATRIX_SERVER_URL'])) {
      if (!mounted || client.userID == null) return;
      final screen = buildAccountDeletionScreen(context);
      await Navigator.of(context).push(MaterialPageRoute(builder: (_) => screen));
      return;
    }

    // currently uses API directly versus SDK
    // due to issues with SDK

    // Step 1: Confirm deactivation
    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => _buildDeleteConfirmationDialog(isCustomServer: true),
    );

    if (confirmed != true) return;

    // Step 2: Prompt for password
    final passwordController = TextEditingController();
    final password = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (context) => _buildPasswordConfirmationDialog(passwordController),
    );

    if (password == null) return;

    // Step 3: Use `http` to send the deactivation request
    final url = Uri.parse('${client.homeserver}/_matrix/client/v3/account/deactivate');
    final authData = {
      "type": "m.login.password",
      "user": client.userID,
      "password": password,
    };
    final body = jsonEncode({"auth": authData, "erase": true});

    try {
      final response = await http.post(
        url,
        headers: {"Authorization": "Bearer ${client.accessToken}", "Content-Type": "application/json"},
        body: body,
      );

      if (response.statusCode == 200) {
        print("Account successfully deleted.");
        final client = Provider.of<Client>(context, listen: false);
        final databaseService = Provider.of<DatabaseService>(context, listen: false);
        final syncManager = Provider.of<SyncManager>(context, listen: false);

        final locationManager = Provider.of<LocationManager>(context, listen: false);
        locationManager.stopTracking();
        syncManager.stopSync();
        databaseService.deleteAndReinitialize();
        final sharedPreferences = await SharedPreferences.getInstance();
        await sharedPreferences.clear();
        applySavedMapsUrl(sharedPreferences);

        try {
          if (client.isLogged()) {
            client.logout();
          } else {
            // do nothing
          }
        } catch (e) {
          print("error logging out post account deletion: $e");
        }

        Navigator.pushNamedAndRemoveUntil(context, '/welcome', (route) => false);
      } else {
        print("Failed to delete account: ${response.body}");
        InAppNotifier.instance.show(
          title: context.l10n.settingsDeleteAccountFailed,
          message: response.body,
          variant: InAppNotificationVariant.error,
        );
      }
    } catch (e) {
      InAppNotifier.instance.show(
        title: context.l10n.commonError,
        message: '$e',
        variant: InAppNotificationVariant.error,
      );
    }
  }

  Future<void> _launchURL(String url) async {
    if (await canLaunch(url)) {
      await launch(url);
    } else {
      throw 'Could not launch $url';
    }
  }

  Widget _buildInfoBubble(String label, String value, {bool isDevice = false}) {
    return GestureDetector(
      onTap: () => _showInfoModal(label, value, isDevice: isDevice),
      child: Container(
        width: double.infinity, // Ensures the bubble takes the full width
        padding: EdgeInsets.symmetric(vertical: 12, horizontal: 20),
        margin: EdgeInsets.only(top: 10),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surface.withOpacity(0.1), // Lighter background for contrast
          borderRadius: BorderRadius.circular(15),
          border: Border.all(
            color: Theme.of(context).colorScheme.onSurface.withOpacity(0.2),
            width: 1,
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              label,
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.bold,
                color: Theme.of(context).colorScheme.onSurface,
              ),
            ),
            Flexible(
              child: Text(
                value,
                style: TextStyle(
                  fontSize: 14,
                  color: Theme.of(context).colorScheme.onSurface.withOpacity(0.7),
                ),
                overflow: TextOverflow.ellipsis, // Ellipsis if text overflows
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isCustom = isCustomHomeserver();

    return Scaffold(
      backgroundColor: context.gridColors.bg,
      appBar: AppBar(
        backgroundColor: context.gridColors.bg,
        elevation: 0,
        scrolledUnderElevation: 0,
        leading: IconButton(
          icon: Icon(
            Icons.arrow_back_ios_new_rounded,
            color: context.gridColors.text,
            size: 20,
          ),
          onPressed: () => Navigator.of(context).maybePop(),
        ),
        title: Text(
          context.l10n.settingsTitle,
          style: GoogleFonts.getFont(
            'Geist',
            color: context.gridColors.text,
            fontSize: 18,
            fontWeight: FontWeight.w600,
            letterSpacing: -0.015,
          ),
        ),
        centerTitle: true,
      ),
      body: SafeArea(
        top: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(18, 8, 18, 32),
          children: [
            // Profile header card
            _buildProfileSection(theme, colorScheme),

            // ── Appearance ──────────────────────────────────
            GridSectionHeader(text: context.l10n.settingsAppearance),
            _buildSectionCard(
              theme: theme,
              colorScheme: colorScheme,
              children: [
                AnimatedBuilder(
                  animation: ThemeController.instance,
                  builder: (context, _) => _buildInfoRow(
                    icon: Icons.brightness_6_outlined,
                    title: context.l10n.settingsAppearance,
                    value: _themeModeLabel(ThemeController.instance.mode),
                    onTap: _openAppearance,
                    colorScheme: colorScheme,
                  ),
                ),
                _buildSettingsDivider(),
                AnimatedBuilder(
                  animation: UnitsController.instance,
                  builder: (context, _) => _buildInfoRow(
                    icon: Icons.speed_rounded,
                    title: context.l10n.settingsSpeedUnits,
                    value: UnitsController.instance.speedUnit.label,
                    onTap: _openSpeedUnits,
                    colorScheme: colorScheme,
                  ),
                ),
                _buildSettingsDivider(),
                AnimatedBuilder(
                  animation: LocaleController.instance,
                  builder: (context, _) => _buildInfoRow(
                    icon: Icons.language_rounded,
                    title: context.l10n.settingsLanguage,
                    value: _languageLabel(LocaleController.instance.selected),
                    onTap: _openLanguage,
                    colorScheme: colorScheme,
                  ),
                ),
              ],
            ),

            // ── Sharing ─────────────────────────────────────
            GridSectionHeader(text: context.l10n.settingsSectionSharing),
            _buildSectionCard(
              theme: theme,
              colorScheme: colorScheme,
              children: [
                _buildToggleOption(
                  icon: Icons.location_on_outlined,
                  title: context.l10n.settingsSharingLocation,
                  // The screen historically called this "Incognito Mode"; the
                  // redesign inverts the framing so a green toggle == sharing.
                  value: !_incognitoMode,
                  onChanged: (v) => _toggleIncognitoMode(!v),
                  colorScheme: colorScheme,
                ),
                _buildSettingsDivider(),
                _buildInfoRow(
                  icon: Icons.tune_outlined,
                  title: context.l10n.settingsSharingMode,
                  value: _sharingModeLabel(_sharingMode),
                  onTap: _openSharingMode,
                  colorScheme: colorScheme,
                ),
                _buildSettingsDivider(),
                _buildToggleOption(
                  icon: Icons.home_outlined,
                  title: context.l10n.settingsPauseAtHome,
                  subtitle: context.l10n.settingsPauseAtHomeSubtitle,
                  value: _autoPauseAtHome,
                  onChanged: _onAutoPauseAtHomeToggled,
                  colorScheme: colorScheme,
                ),
                if (_autoPauseAtHome && _homeLocationSet) ...[
                  _buildSettingsDivider(),
                  _buildMenuOption(
                    icon: Icons.edit_location_alt_outlined,
                    title: context.l10n.settingsHomeLocation,
                    trailing: context.l10n.settingsChange,
                    onTap: _changeHomeLocation,
                    colorScheme: colorScheme,
                  ),
                  _buildSettingsDivider(),
                  _buildMenuOption(
                    icon: Icons.location_off_outlined,
                    title: context.l10n.settingsClearHomeLocation,
                    onTap: _clearHomeLocation,
                    colorScheme: colorScheme,
                    isDestructive: true,
                  ),
                ],
              ],
            ),

            // ── Privacy & security ──────────────────────────
            GridSectionHeader(text: context.l10n.settingsSectionPrivacy),
            _buildSectionCard(
              theme: theme,
              colorScheme: colorScheme,
              children: [
                _buildMenuOption(
                  icon: Icons.smart_toy_outlined,
                  title: context.l10n.settingsLinkedAgents,
                  onTap: () => Navigator.push(context, MaterialPageRoute(
                    builder: (_) => const LinkedAgentsScreen(),
                  )),
                  colorScheme: colorScheme,
                ),
                _buildSettingsDivider(),
                if (!isCustom) ...[
                  _buildMenuOption(
                    icon: Icons.key_outlined,
                    title: context.l10n.settingsPasskeys,
                    onTap: () {
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (context) => const PasskeyManagementScreen(),
                        ),
                      );
                    },
                    colorScheme: colorScheme,
                  ),
                  _buildSettingsDivider(),
                  _buildMenuOption(
                    icon: Icons.password_outlined,
                    title: _hasPassword ? context.l10n.settingsChangePassword : context.l10n.settingsSetPassword,
                    onTap: () async {
                      await Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (context) => const PasswordSetupScreen(),
                        ),
                      );
                      // The screen may have just created the first password.
                      await _loadPasswordStatus();
                    },
                    colorScheme: colorScheme,
                  ),
                  _buildSettingsDivider(),
                ],
                _buildInfoRow(
                  icon: Icons.fingerprint_rounded,
                  title: context.l10n.settingsDeviceId,
                  value: deviceID ?? context.l10n.commonLoading,
                  onTap: _openEncryptionKeys,
                  colorScheme: colorScheme,
                  mono: true,
                ),
              ],
            ),

            // Subscriptions (still hidden — kept as a flag for parity).
            // Hidden while sat-map provider is offline; re-enable by removing
            // the `false &&` once subscriptions can deliver value again.
            if (false && !isCustom) ...[
              GridSectionHeader(text: context.l10n.settingsSectionSubscription),
              _buildSectionCard(
                theme: theme,
                colorScheme: colorScheme,
                children: [
                  _buildMenuOption(
                    icon: Icons.credit_card,
                    title: context.l10n.settingsManageSubscription,
                    onTap: () {
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (context) => SubscriptionScreen(),
                        ),
                      );
                    },
                    colorScheme: colorScheme,
                  ),
                ],
              ),
            ],

            // ── About ───────────────────────────────────────
            GridSectionHeader(text: context.l10n.settingsSectionAbout),
            _buildSectionCard(
              theme: theme,
              colorScheme: colorScheme,
              children: [
                _buildMenuOption(
                  icon: Icons.code_rounded,
                  title: context.l10n.settingsOpenSource,
                  trailing: 'github.com/Rezivure',
                  onTap: () => _launchURL('https://github.com/Rezivure'),
                  colorScheme: colorScheme,
                ),
                _buildSettingsDivider(),
                _buildMenuOption(
                  icon: Icons.privacy_tip_outlined,
                  title: context.l10n.settingsPrivacyPolicy,
                  onTap: () => _launchURL('https://mygrid.app/privacy'),
                  colorScheme: colorScheme,
                ),
                _buildSettingsDivider(),
                _buildMenuOption(
                  icon: FontAwesomeIcons.discord,
                  title: context.l10n.settingsJoinDiscord,
                  onTap: () => _launchURL('https://discord.gg/cJrQXMn6Hk'),
                  colorScheme: colorScheme,
                ),
                _buildSettingsDivider(),
                _buildMenuOption(
                  icon: Icons.logout_rounded,
                  title: context.l10n.settingsSignOut,
                  onTap: _logout,
                  colorScheme: colorScheme,
                  isDestructive: true,
                ),
                _buildSettingsDivider(),
                _buildMenuOption(
                  icon: Icons.delete_forever_outlined,
                  title: context.l10n.settingsDeleteAccount,
                  onTap: _deleteAccount,
                  colorScheme: colorScheme,
                  isDestructive: true,
                  isHighRisk: true,
                ),
              ],
            ),

            const SizedBox(height: 28),

            // Footer: mono "Grid vX.X · build XXX" with Grid mark.
            // Easter egg: 5 quick taps opens the hidden Developer Tools screen.
            Center(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _onFooterTapped,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: context.gridColors.mint.withOpacity(0.18),
                        border: Border.all(
                          color: context.gridColors.mint,
                          width: 1.4,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    GridMono(
                      _buildFooterText(),
                      color: context.gridColors.text3,
                      size: 11,
                      letterSpacing: 0.04,
                      uppercase: false,
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
          ],
        ),
      ),
    );
  }

  void _openEncryptionKeys() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => EncryptionKeysScreen(
          deviceId: deviceID,
          identityKey: identityKey,
        ),
      ),
    );
  }

  void _openAppearance() {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const AppearanceSettingsScreen()),
    );
  }

  void _openSpeedUnits() {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const SpeedUnitsScreen()),
    );
  }

  void _openLanguage() {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const LanguageSettingsScreen()),
    );
  }

  void _openSharingMode() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => SharingModeScreen(
          initial: _sharingMode,
          onChanged: _setSharingMode,
        ),
      ),
    );
  }

  String _themeModeLabel(ThemeMode m) => switch (m) {
        ThemeMode.system => context.l10n.settingsThemeSystem,
        ThemeMode.light => context.l10n.settingsThemeLight,
        ThemeMode.dark => context.l10n.settingsThemeDark,
      };

  String _sharingModeLabel(SharingMode m) => switch (m) {
        SharingMode.light => context.l10n.settingsSharingModeLight,
        SharingMode.balanced => context.l10n.settingsSharingModeBalanced,
        SharingMode.live => context.l10n.settingsSharingModeLive,
      };

  String _languageLabel(Locale? l) =>
      l == null ? context.l10n.settingsLanguageSystem : languageName(l);

  void _openProfilePhoto() {
    final client = Provider.of<Client>(context, listen: false);
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ProfilePhotoScreen(
          userId: client.userID ?? '',
          displayName: _displayName ?? _username ?? 'Grid',
          onTakePhoto: () => _pickAndUploadAvatar(presetSource: ImageSource.camera),
          onChooseFromGallery: () => _pickAndUploadAvatar(presetSource: ImageSource.gallery),
          onRemovePhoto: _removeAvatar,
        ),
      ),
    );
  }

  /// Footer line, e.g. "Grid v3.2 · build 612".
  String _buildFooterText() {
    final version = _appVersion.isEmpty ? '' : _appVersion;
    final build = _buildNumber;
    if (version.isEmpty && build.isEmpty) return 'Grid';
    if (version.isEmpty) return context.l10n.settingsFooterBuild(build);
    if (build.isEmpty) return 'Grid $version';
    return context.l10n.settingsFooterVersionBuild(version, build);
  }

  /// Hairline separator between rows inside a settings group.
  Widget _buildSettingsDivider() {
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 56),
      child: Divider(
        height: 1,
        thickness: 1,
        color: context.gridColors.hairline,
      ),
    );
  }

  // Helper Methods for New UI
  Widget _buildProfileSection(ThemeData theme, ColorScheme colorScheme) {
    final client = Provider.of<Client>(context, listen: false);
    final handle = _username ?? '';
    final handlePrefix = handle.startsWith('@') ? handle : '@$handle';
    final handleLine = handlePrefix;

    return Container(
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: context.gridColors.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: context.gridColors.hairline),
      ),
      child: Row(
        children: [
          // Avatar — 56pt with mint live ring, tap to expand, long-press / edit
          // pencil flow preserved by the camera button trailing.
          GestureDetector(
            onTap: () => _showExpandedAvatar(context),
            child: Hero(
              tag: 'settings_avatar_${client.userID}',
              child: SizedBox(
                width: 64,
                height: 64,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    // The redesigned GridAvatar renders the deterministic
                    // gradient + ring; UserAvatarBloc still wins when the
                    // user has uploaded a custom image, so we overlay it
                    // inside the ring container.
                    GridAvatar(
                      name: _displayName ?? _username ?? 'Grid',
                      size: 56,
                      ring: true,
                      selfStatus: _incognitoMode ? SelfSharingStatus.paused : SelfSharingStatus.sharing,
                    ),
                    // Live user-uploaded avatar, clipped into the inner disc.
                    Positioned.fill(
                      child: Padding(
                        padding: const EdgeInsets.all(5),
                        child: ClipOval(
                          child: UserAvatarBloc(
                            userId: client.userID ?? '',
                            size: 54,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        _displayName ?? context.l10n.settingsUnknownUser,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.getFont(
                          'Geist',
                          color: context.gridColors.text,
                          fontSize: 17,
                          fontWeight: FontWeight.w600,
                          letterSpacing: -0.015,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    if (_isEditingDisplayName)
                      SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                          strokeWidth: 1.5,
                          color: context.gridColors.mint,
                        ),
                      )
                    else
                      GestureDetector(
                        onTap: _editDisplayName,
                        child: Icon(
                          Icons.edit_outlined,
                          size: 14,
                          color: context.gridColors.text3,
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 4),
                GridMono(
                  handleLine,
                  color: context.gridColors.text2,
                  size: 12,
                  letterSpacing: 0.02,
                  uppercase: false,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          // Mint QR shortcut. Wired to the avatar picker so the existing
          // upload flow stays reachable (no QR sheet exists yet in this
          // build of the app).
          // TODO: wire to dedicated profile QR sheet when that lands.
          Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: _openProfilePhoto,
              borderRadius: BorderRadius.circular(12),
              child: Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: context.gridColors.mintFaint,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: context.gridColors.hairline),
                ),
                alignment: Alignment.center,
                child: Icon(
                  Icons.camera_alt_rounded,
                  size: 22,
                  color: context.gridColors.mint,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Grouped settings card — wraps a list of rows in the surface card style
  /// used across the redesign. Rows handle their own padding so this widget
  /// just clips and outlines them.
  Widget _buildSectionCard({
    required ThemeData theme,
    required ColorScheme colorScheme,
    required List<Widget> children,
  }) {
    return Container(
      decoration: BoxDecoration(
        color: context.gridColors.surface,
        borderRadius: BorderRadius.circular(GridTokens.rLg),
        border: Border.all(color: context.gridColors.hairline),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(children: children),
    );
  }

  Widget _buildToggleOption({
    required IconData icon,
    required String title,
    String? subtitle,
    required bool value,
    required Function(bool) onChanged,
    required ColorScheme colorScheme,
    bool enabled = true,
  }) {
    return Opacity(
      opacity: enabled ? 1.0 : 0.45,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          children: [
            Icon(
              icon,
              size: 20,
              color: value && enabled ? context.gridColors.mint : context.gridColors.text2,
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    title,
                    style: GoogleFonts.getFont(
                      'Geist',
                      color: context.gridColors.text,
                      fontSize: 15,
                      fontWeight: FontWeight.w500,
                      letterSpacing: -0.01,
                    ),
                  ),
                  if (subtitle != null) ...[
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: GoogleFonts.getFont(
                        'Geist',
                        color: context.gridColors.text3,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w400,
                        letterSpacing: -0.005,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 12),
            Switch(
              value: value,
              onChanged: enabled ? onChanged : null,
              thumbColor: WidgetStateProperty.all(Colors.white),
              trackColor: WidgetStateProperty.resolveWith(
                (states) =>
                    states.contains(WidgetState.selected) ? context.gridColors.mint : context.gridColors.surface3,
              ),
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              trackOutlineColor: WidgetStateProperty.all(Colors.transparent),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildInfoRow({
    required IconData icon,
    required String title,
    required String value,
    required VoidCallback onTap,
    required ColorScheme colorScheme,
    bool mono = false,
  }) {
    final displayValue = value.length > 36 ? '${value.substring(0, 36)}…' : value;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Row(
            children: [
              Container(
                width: 28,
                height: 28,
                decoration: BoxDecoration(
                  color: context.gridColors.mintFaint,
                  borderRadius: BorderRadius.circular(8),
                ),
                alignment: Alignment.center,
                child: Icon(icon, size: 16, color: context.gridColors.mint),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      style: GoogleFonts.getFont(
                        'Geist',
                        color: context.gridColors.text,
                        fontSize: 15,
                        fontWeight: FontWeight.w500,
                        letterSpacing: -0.01,
                      ),
                    ),
                    const SizedBox(height: 2),
                    mono
                        ? GridMono(
                            displayValue,
                            color: context.gridColors.text3,
                            size: 11,
                            letterSpacing: 0.04,
                            uppercase: false,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          )
                        : Text(
                            displayValue,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: GoogleFonts.getFont(
                              'Geist',
                              color: context.gridColors.text3,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w400,
                              letterSpacing: -0.005,
                            ),
                          ),
                  ],
                ),
              ),
              Icon(
                Icons.arrow_forward_ios_rounded,
                size: 14,
                color: context.gridColors.text3,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildMenuOption({
    required IconData icon,
    required String title,
    String? trailing,
    required VoidCallback onTap,
    required ColorScheme colorScheme,
    bool isDestructive = false,
    bool isHighRisk = false,
    bool enabled = true,
  }) {
    final Color titleColor = isDestructive ? context.gridColors.danger : context.gridColors.text;
    final Color iconColor = isDestructive ? context.gridColors.danger : context.gridColors.text2;

    return Opacity(
      opacity: enabled ? 1.0 : 0.55,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: enabled ? onTap : null,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            child: Row(
              children: [
                Icon(icon, size: 20, color: iconColor),
                const SizedBox(width: 16),
                Expanded(
                  child: Text(
                    title,
                    style: GoogleFonts.getFont(
                      'Geist',
                      color: titleColor,
                      fontSize: 15,
                      fontWeight: isHighRisk ? FontWeight.w600 : FontWeight.w500,
                      letterSpacing: -0.01,
                    ),
                  ),
                ),
                if (trailing != null) ...[
                  Text(
                    trailing,
                    style: GoogleFonts.getFont(
                      'Geist',
                      color: context.gridColors.text2,
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                      letterSpacing: -0.005,
                    ),
                  ),
                  const SizedBox(width: 8),
                ],
                Icon(
                  Icons.arrow_forward_ios_rounded,
                  size: 14,
                  color: isDestructive ? context.gridColors.danger.withOpacity(0.6) : context.gridColors.text3,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSettingsOption({
    required IconData icon,
    required String title,
    required Color color,
    required VoidCallback onTap,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.surface,
            borderRadius: BorderRadius.circular(15),
          ),
          child: Row(
            children: [
              Icon(icon, color: color, size: 24),
              SizedBox(width: 16),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(fontSize: 16, color: color),
                ),
              ),
              Icon(Icons.arrow_forward_ios, color: color, size: 16),
            ],
          ),
        ),
      ),
    );
  }

  // Modern Delete Account Dialog Methods
  Widget _buildDeleteConfirmationDialog({bool isCustomServer = false}) {
    final bullets = <_DangerBullet>[
      _DangerBullet(Icons.delete_forever, context.l10n.settingsDeleteBulletPermanent),
      _DangerBullet(Icons.group_remove, context.l10n.settingsDeleteBulletRemoved),
      if (isCustomServer) _DangerBullet(Icons.storage, context.l10n.settingsDeleteBulletMessagesRemain),
      _DangerBullet(Icons.receipt_long, context.l10n.settingsDeleteBulletSubscriptions),
    ];

    return Dialog(
      backgroundColor: Colors.transparent,
      child: Container(
        constraints: BoxConstraints(
          maxWidth: MediaQuery.of(context).size.width * 0.9,
          maxHeight: MediaQuery.of(context).size.height * 0.6,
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
                      borderRadius: BorderRadius.circular(GridTokens.rMd),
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
                          context.l10n.settingsDeleteAccount,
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
                          context.l10n.settingsDeleteCannotUndo,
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
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 18, 20, 0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      context.l10n.settingsDeleteAreYouSure,
                      style: GoogleFonts.getFont(
                        'Geist',
                        fontSize: 14,
                        fontWeight: FontWeight.w400,
                        color: context.gridColors.text2,
                        height: 1.45,
                      ),
                    ),
                    const SizedBox(height: 14),
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: context.gridColors.surface2,
                        borderRadius: BorderRadius.circular(GridTokens.rMd),
                        border: Border.all(color: context.gridColors.hairline),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          for (int i = 0; i < bullets.length; i++) ...[
                            if (i > 0) const SizedBox(height: 10),
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Icon(
                                  bullets[i].icon,
                                  color: context.gridColors.danger,
                                  size: 18,
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Text(
                                    bullets[i].text,
                                    style: GoogleFonts.getFont(
                                      'Geist',
                                      fontSize: 13,
                                      fontWeight: FontWeight.w400,
                                      color: context.gridColors.text2,
                                      height: 1.35,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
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
                      onPressed: () => Navigator.pop(context, false),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: GridButton(
                      label: context.l10n.commonDelete,
                      style: GridButtonStyle.danger,
                      onPressed: () => Navigator.pop(context, true),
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

  Widget _buildPasswordConfirmationDialog(TextEditingController passwordController) {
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
                      borderRadius: BorderRadius.circular(GridTokens.rMd),
                    ),
                    alignment: Alignment.center,
                    child: Icon(
                      Icons.lock_outline,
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
                          context.l10n.settingsConfirmDeletion,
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
                          context.l10n.settingsEnterPasswordToContinue,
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
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: context.gridColors.surface2,
                      borderRadius: BorderRadius.circular(GridTokens.rMd),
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
                            context.l10n.settingsDeleteCustomServerNote,
                            style: GoogleFonts.getFont(
                              'Geist',
                              fontSize: 13,
                              fontWeight: FontWeight.w400,
                              color: context.gridColors.text2,
                              height: 1.35,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: passwordController,
                    autofocus: true,
                    obscureText: true,
                    style: GoogleFonts.getFont(
                      'Geist',
                      fontSize: 15,
                      color: context.gridColors.text,
                    ),
                    cursorColor: context.gridColors.mint,
                    decoration: InputDecoration(
                      hintText: context.l10n.settingsEnterPassword,
                      hintStyle: GoogleFonts.getFont(
                        'Geist',
                        color: context.gridColors.text3,
                        fontSize: 15,
                      ),
                      filled: true,
                      fillColor: context.gridColors.surface2,
                      prefixIcon: Icon(
                        Icons.lock_outline,
                        color: context.gridColors.text3,
                        size: 20,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(GridTokens.rMd),
                        borderSide: BorderSide(color: context.gridColors.hairline),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(GridTokens.rMd),
                        borderSide: BorderSide(color: context.gridColors.hairline),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(GridTokens.rMd),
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
                  ),
                ],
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
                      onPressed: () => Navigator.pop(context, null),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: GridButton(
                      label: context.l10n.commonDelete,
                      style: GridButtonStyle.danger,
                      onPressed: () => Navigator.pop(context, passwordController.text),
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

  Widget _buildSignOutDialog() {
    final bullets = <_DangerBullet>[
      _DangerBullet(Icons.location_off, context.l10n.settingsSignOutBulletStopped),
      _DangerBullet(Icons.sync_disabled, context.l10n.settingsSignOutBulletSignIn),
    ];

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
                      Icons.logout,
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
                          context.l10n.settingsSignOut,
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
                          context.l10n.settingsSignOutSubtitle,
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
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    context.l10n.settingsSignOutAreYouSure,
                    style: GoogleFonts.getFont(
                      'Geist',
                      fontSize: 14,
                      fontWeight: FontWeight.w400,
                      color: context.gridColors.text2,
                      height: 1.45,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: context.gridColors.surface2,
                      borderRadius: BorderRadius.circular(GridTokens.rMd),
                      border: Border.all(color: context.gridColors.hairline),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (int i = 0; i < bullets.length; i++) ...[
                          if (i > 0) const SizedBox(height: 10),
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(
                                bullets[i].icon,
                                color: context.gridColors.text2,
                                size: 18,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  bullets[i].text,
                                  style: GoogleFonts.getFont(
                                    'Geist',
                                    fontSize: 13,
                                    fontWeight: FontWeight.w400,
                                    color: context.gridColors.text2,
                                    height: 1.35,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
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
                      onPressed: () => Navigator.pop(context, false),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: GridButton(
                      label: context.l10n.settingsSignOut,
                      icon: Icons.logout,
                      style: GridButtonStyle.danger,
                      onPressed: () => Navigator.pop(context, true),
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
}

class _DangerBullet {
  const _DangerBullet(this.icon, this.text);
  final IconData icon;
  final String text;
}
