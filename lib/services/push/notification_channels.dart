import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:grid_frontend/l10n/l10n.dart';

/// Android notification channel definitions for Grid.
class NotificationChannels {
  static const String invitesId = 'invites';
  static const String membersId = 'members';
  static const String alertsId = 'alerts';
  static const String generalId = 'general';

  static final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();

  static FlutterLocalNotificationsPlugin get plugin => _plugin;

  /// User-visible channel name (shown in Android notification settings), in
  /// the current app language.
  static String nameFor(String channelId) {
    final l10n = L10n.current;
    switch (channelId) {
      case invitesId:
        return l10n.notificationsChannelInvites;
      case membersId:
        return l10n.notificationsChannelMembers;
      case alertsId:
        return l10n.notificationsChannelAlerts;
      case generalId:
        return l10n.notificationsChannelGeneral;
      default:
        return channelId;
    }
  }

  static String _descriptionFor(String channelId) {
    final l10n = L10n.current;
    switch (channelId) {
      case invitesId:
        return l10n.notificationsChannelInvitesDescription;
      case membersId:
        return l10n.notificationsChannelMembersDescription;
      case alertsId:
        return l10n.notificationsChannelAlertsDescription;
      default:
        return l10n.notificationsChannelGeneralDescription;
    }
  }

  /// Create all notification channels. Call once at app startup.
  static Future<void> createAll() async {
    const initAndroid = AndroidInitializationSettings('@mipmap/ic_launcher');
    const initIOS = DarwinInitializationSettings(
      requestAlertPermission: false,
      requestBadgePermission: false,
      requestSoundPermission: false,
    );
    const initSettings = InitializationSettings(android: initAndroid, iOS: initIOS);

    await _plugin.initialize(
      initSettings,
      onDidReceiveNotificationResponse: _onNotificationTap,
    );

    final androidPlugin =
        _plugin.resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>();
    if (androidPlugin == null) return;

    await androidPlugin.createNotificationChannel(
      AndroidNotificationChannel(
        invitesId,
        nameFor(invitesId),
        description: _descriptionFor(invitesId),
        importance: Importance.high,
      ),
    );

    await androidPlugin.createNotificationChannel(
      AndroidNotificationChannel(
        membersId,
        nameFor(membersId),
        description: _descriptionFor(membersId),
        importance: Importance.defaultImportance,
      ),
    );

    await androidPlugin.createNotificationChannel(
      AndroidNotificationChannel(
        alertsId,
        nameFor(alertsId),
        description: _descriptionFor(alertsId),
        importance: Importance.max,
      ),
    );

    await androidPlugin.createNotificationChannel(
      AndroidNotificationChannel(
        generalId,
        nameFor(generalId),
        description: _descriptionFor(generalId),
        importance: Importance.defaultImportance,
      ),
    );
  }

  static void _onNotificationTap(NotificationResponse response) {
    // TODO: Navigate to the relevant room/screen based on response.payload
    // Payload contains JSON with room_id, event_type, etc.
  }
}
