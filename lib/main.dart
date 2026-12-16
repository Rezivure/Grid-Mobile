import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:google_fonts/google_fonts.dart';

import 'styles/tokens.dart';
import 'styles/grid_colors.dart';
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:matrix/matrix.dart';
import 'package:flutter_vodozemac/flutter_vodozemac.dart' as vod;

import 'package:grid_frontend/services/database_service.dart';
import 'package:grid_frontend/services/backwards_compatibility_service.dart';
import 'package:grid_frontend/services/android_background_task.dart';
import 'package:grid_frontend/repositories/location_repository.dart';
import 'package:grid_frontend/repositories/location_history_repository.dart';
import 'package:grid_frontend/repositories/room_location_history_repository.dart';
import 'package:grid_frontend/repositories/user_keys_repository.dart';
import 'package:grid_frontend/repositories/user_repository.dart';
import 'package:grid_frontend/repositories/room_repository.dart';
import 'package:grid_frontend/repositories/sharing_preferences_repository.dart';
import 'package:grid_frontend/repositories/map_icon_repository.dart';
import 'package:grid_frontend/services/map_icon_sync_service.dart';

import 'package:grid_frontend/utilities/message_parser.dart';
import 'package:grid_frontend/services/message_processor.dart';
import 'package:grid_frontend/services/sync_manager.dart';
import 'package:grid_frontend/providers/auth_provider.dart';
import 'package:grid_frontend/services/location_manager.dart';
import 'package:grid_frontend/services/linked_agent_service.dart';
import 'package:grid_frontend/services/matrix_http_client.dart';
import 'package:grid_frontend/providers/user_location_provider.dart';
import 'package:grid_frontend/providers/selected_user_provider.dart';
import 'package:grid_frontend/providers/selected_subscreen_provider.dart';
import 'package:grid_frontend/services/user_service.dart';
import 'package:grid_frontend/services/room_service.dart';
import 'package:grid_frontend/services/sharing_state_notifier.dart';
import 'package:grid_frontend/services/location/location_dispatch.dart';
import 'package:grid_frontend/services/location/location_sender_owner.dart';
import 'package:grid_frontend/services/location/home_geofence_service.dart';
import 'package:grid_frontend/services/user_device_status_cache.dart';
import 'package:grid_frontend/services/log_stream_service.dart';
import 'package:grid_frontend/services/theme_controller.dart';
import 'package:grid_frontend/services/units_controller.dart';
import 'package:grid_frontend/services/locale_controller.dart';
import 'package:grid_frontend/l10n/l10n.dart';

import 'screens/onboarding/splash_screen.dart';
import 'screens/onboarding/welcome_screen.dart';
import 'screens/onboarding/server_select_screen.dart';
import 'widgets/app_initializer.dart';
import 'screens/onboarding/login_screen.dart';
import 'screens/onboarding/signup_screen.dart';
import 'screens/map/grid_map_style.dart';
import 'screens/map/map_tab.dart';

import 'package:grid_frontend/blocs/map/map_bloc.dart';
import 'package:grid_frontend/blocs/contacts/contacts_bloc.dart';
import 'package:grid_frontend/blocs/groups/groups_bloc.dart';
import 'package:grid_frontend/blocs/avatar/avatar_bloc.dart';
import 'package:grid_frontend/blocs/map_icons/map_icons_bloc.dart';
import 'package:grid_frontend/blocs/invitations/invitations_bloc.dart';
import 'package:grid_frontend/blocs/invitations/invitations_event.dart';
import 'package:grid_frontend/repositories/invitations_repository.dart';

import 'package:grid_frontend/widgets/version_wrapper.dart';
import 'package:grid_frontend/widgets/migration_modal.dart';
import 'package:grid_frontend/widgets/in_app_notification_overlay.dart';
import 'package:grid_frontend/widgets/key_recovery_screen.dart';
import 'package:grid_frontend/widgets/boot_error_screen.dart';
import 'package:libre_location/libre_location.dart';
import 'package:grid_frontend/services/debug_log_service.dart';
import 'package:grid_frontend/services/push_notification_service.dart';
import 'package:grid_frontend/services/push/notification_channels.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';




void main() async {
  // Start the in-app log stream so Developer Tools → Synapse Logs can
  // tail matrix-sdk events. Matrix logs are pulled via a ticker; raw
  // `print()` calls land in here via the Zone hook below.
  LogStreamService.instance.start();

  return runZonedGuarded(
        () async {
      WidgetsFlutterBinding.ensureInitialized();

      // Every boot await is bounded: a wedged call must surface as a retryable
      // error screen, never an eternal native splash (bg-resume hang).
      while (true) {
        try {
          await _boot();
          return;
        } catch (e, s) {
          debugPrint('[Boot] FATAL: $e\n$s');
          AppLocationSender.instance.release();
          await _runBootErrorFlow(e);
        }
      }
    },
        (error, stack) {
      LogStreamService.instance.capturePrint('UNCAUGHT: $error\n$stack');
    },
    zoneSpecification: ZoneSpecification(
      print: (self, parent, zone, line) {
        LogStreamService.instance.capturePrint(line);
        parent.print(zone, line);
      },
    ),
  );
}

/// Non-fatal boot step: log + continue on error/timeout.
Future<T?> _tryBootStep<T>(String step, Future<T> future, Duration limit) async {
  try {
    return await future.timeout(limit);
  } catch (e) {
    debugPrint('[Boot] $step failed (continuing): $e');
    return null;
  }
}

Future<void> _boot() async {
  await _tryBootStep('theme', ThemeController.instance.load(), const Duration(seconds: 5));
  await _tryBootStep('units', UnitsController.instance.load(), const Duration(seconds: 5));
  await _tryBootStep('locale', LocaleController.instance.load(), const Duration(seconds: 5));

  LibreLocation.registerHeadlessDispatcher(headlessDispatcher, onHeadlessLocation);

  // Initialize Firebase (for push notifications)
  try {
    await Firebase.initializeApp().timeout(const Duration(seconds: 10));
    debugPrint('[Push] Firebase initialized');
  } catch (e) {
    debugPrint('[Push] Firebase init failed (ok if no config): $e');
  }

  // Load .env file
  await _tryBootStep('dotenv', dotenv.load(fileName: ".env"), const Duration(seconds: 5));

  // Initialize DatabaseService
  final databaseService = DatabaseService();
  await databaseService.initDatabase().timeout(const Duration(seconds: 15));

  // Self-heal the post-Fix-A keychain accessibility regression: hasEncryptionKey
  // returns true if either the new or legacy accessibility has the key and
  // migrates legacy → new on hit. If both are empty (genuine loss), block
  // boot on the recovery screen so the user can wipe + restart in-place.
  bool encryptionKeyMissing = false;
  try {
    encryptionKeyMissing =
    !await databaseService.hasEncryptionKey().timeout(const Duration(seconds: 5));
  } catch (e) {
    // Keychain unreachable (locked device, transient error) — the key is not
    // proven missing, so boot on instead of offering destructive recovery.
    debugPrint('[Boot] Keychain unavailable, skipping recovery check: $e');
  }
  if (encryptionKeyMissing) {
    await _runKeyRecoveryFlow(databaseService);
  }

  await vod.init().timeout(const Duration(seconds: 15));

  // From here on the app sends locations, not the background worker.
  await AppLocationSender.instance.claim();

  // Initialize Matrix Client with backwards compatible database
  final database = await BackwardsCompatibilityService.createMatrixDatabase()
      .timeout(const Duration(seconds: 15));
  final client = Client(
    'Grid App',
    database: database,
    httpClient: MatrixHttpClient(),
    importantStateEvents: {agentRoomEvent},
    nativeImplementations: NativeImplementationsIsolate(
      compute,
      vodozemacInit: () => vod.init(),
    ),
    // Share encryption keys with all devices, not just cross-verified ones
    // This ensures location sharing works without requiring device verification
    shareKeysWith: ShareKeysWith.all,
  );
  await client.init().timeout(const Duration(seconds: 30));

  // Forward room keys unless the requester has positively left / been banned.
  // Fail-open: Grid rooms only carry current location (no history worth
  // protecting), while a refused forward strands a joined peer undecryptable.
  client.onRoomKeyRequest.stream.listen((request) async {
    final room = request.room;
    final requestingUserId = request.requestingDevice.userId;
    try {
      Membership? membership = room
          .getState(EventTypes.RoomMember, requestingUserId)
          ?.asUser(room)
          .membership;
      if (membership == null) {
        final participants = await room.requestParticipants([
          Membership.join,
          Membership.invite,
          Membership.knock,
          Membership.leave,
          Membership.ban,
        ]).timeout(const Duration(seconds: 5));
        for (final p in participants) {
          if (p.id == requestingUserId) {
            membership = p.membership;
            break;
          }
        }
      }
      if (membership == Membership.leave || membership == Membership.ban) {
        Logs().w(
            '[KeyForward] Refusing forward to ${membership!.name} member $requestingUserId in ${room.id}');
        return;
      }
      Logs().i(
          '[KeyForward] Forwarding key to $requestingUserId in ${room.id} (membership: ${membership?.name ?? 'unknown'})');
      await request.forwardKey();
    } catch (e) {
      // Stale local state or a flaky membership query must not strand a peer.
      Logs().w('[KeyForward] Membership check failed ($e), forwarding anyway');
      try {
        await request.forwardKey();
      } catch (e2) {
        Logs().w('[KeyForward] Failed to forward room key: $e2');
      }
    }
  });

  // Initialize debug logging service
  await _tryBootStep('debugLog', DebugLogService.instance.init(), const Duration(seconds: 5));

  // On warm start, re-register push notifications for the restored session.
  // (client.init() restored creds from the Matrix DB; we just need pushers refreshed.)
  final prefs = await _tryBootStep(
      'prefs', SharedPreferences.getInstance(), const Duration(seconds: 5));
  if (prefs != null) applySavedMapsUrl(prefs);
  String? token = prefs?.getString('token');

  if (token != null && token.isNotEmpty) {
    try {
      client.accessToken = token;

      if (client.isLogged()) {
        final pushService = PushNotificationService(client: client);
        // Network call — never allowed to block first frame.
        unawaited(pushService
            .register()
            .timeout(const Duration(seconds: 15))
            .catchError((e) => debugPrint('[Push] register failed: $e')));
      }
    } catch (e) {
      print('Error restoring session with token: $e');
    }
  }

  // Initialize notification channels (Android)
  await _tryBootStep(
      'notifChannels', NotificationChannels.createAll(), const Duration(seconds: 5));


  // Initialize repositories
  final userRepository = UserRepository(databaseService);
  final roomRepository = RoomRepository(databaseService);
  final sharingPreferencesRepository = SharingPreferencesRepository(databaseService);
  final locationRepository = LocationRepository(databaseService);
  final locationHistoryRepository = LocationHistoryRepository(databaseService);
  final roomLocationHistoryRepository = RoomLocationHistoryRepository(databaseService);
  final userKeysRepository = UserKeysRepository(databaseService);
  final locationManager = LocationManager();
  await locationManager.initialize();

  // Shared SharingStateNotifier instance — the same notifier is provided
  // to the widget tree (so settings can flip it) and given to
  // LocationDispatch (so the post-throttle respects it). Closes the
  // long-standing bug where flipping incognito mid-session didn't
  // actually stop location posts.
  final sharingStateNotifier = SharingStateNotifier();
  final locationDispatch = LocationDispatch(sharingStateNotifier);
  await _tryBootStep(
      'locationDispatch', locationDispatch.start(), const Duration(seconds: 5));

  // Watches the user's saved home geofence and flips `sharingStateNotifier`
  // on enter/exit. Reads `home_location` + `home_radius` +
  // `auto_pause_at_home_enabled` prefs (owned by SettingsPage).
  final homeGeofenceService = HomeGeofenceService(sharingStateNotifier);
  await _tryBootStep(
      'homeGeofence', homeGeofenceService.start(), const Duration(seconds: 5));

  // Initialize services
  final userService = UserService(client, locationRepository, sharingPreferencesRepository);
  final roomService = RoomService(
    client,
    userService,
    userRepository,
    userKeysRepository,
    roomRepository,
    locationRepository,
    locationHistoryRepository,
    sharingPreferencesRepository,
    locationManager,
    roomLocationHistoryRepository: roomLocationHistoryRepository,
  )..locationDispatch = locationDispatch;
  AppLocationSender.instance.onFix(roomService.sendBackgroundFix);

  final messageParser = MessageParser();

  runApp(
    MultiProvider(
      providers: [
        Provider<Client>.value(value: client),
        Provider<DatabaseService>.value(value: databaseService),
        Provider<LocationRepository>.value(value: locationRepository),
        Provider<LocationHistoryRepository>.value(value: locationHistoryRepository),
        Provider<UserKeysRepository>.value(value: userKeysRepository),
        Provider<UserService>.value(value: userService),
        Provider<UserRepository>.value(value: userRepository),
        Provider<RoomRepository>.value(value: roomRepository),
        ListenableProvider<SharingPreferencesRepository>.value(value: sharingPreferencesRepository),

        ChangeNotifierProvider(create: (_) => SelectedUserProvider()),
        ChangeNotifierProvider(create: (_) => SelectedSubscreenProvider()),
        ChangeNotifierProvider(
          create: (context) => UserLocationProvider(context.read<LocationRepository>(), context.read<UserRepository>()),
        ),
        ChangeNotifierProvider(create: (context) => AuthProvider(client, databaseService)),

        // Same LocationManager instance as RoomService + LocationDispatch use,
        // so the widget tree and services share one source of truth.
        ChangeNotifierProvider<LocationManager>.value(value: locationManager),

        // Tracks the user's "sharing paused" state (incognito toggle).
        // Settings writes it; the map's SHARING pill watches it; and
        // LocationDispatch reads it on every fix.
        ChangeNotifierProvider<SharingStateNotifier>.value(
          value: sharingStateNotifier,
        ),

        // Activity-aware throttle that decides which raw GPS fixes
        // become Matrix posts. Surfaced via Provider so the slider in
        // settings can call setMode().
        Provider<LocationDispatch>.value(value: locationDispatch),

        // Home geofence wiring. Settings calls
        // `context.read<HomeGeofenceService>().syncFromPrefs()` after
        // the user changes home / radius / the master toggle so the
        // monitored region tracks the prefs without a restart.
        Provider<HomeGeofenceService>.value(value: homeGeofenceService),

        // In-memory speed / battery / accuracy snapshot per contact,
        // populated by MessageProcessor on every inbound m.location.
        // Watched by user_info_bubble + contact_profile_modal so the
        // UI reflects the latest gridv 2 payload.
        ChangeNotifierProvider<UserDeviceStatusCache>.value(
          value: UserDeviceStatusCache.instance,
        ),

        // Provide the RoomService
        ProxyProvider<LocationManager, RoomService>(
          update: (context, locationManager, previousRoomService) {
            final rs = previousRoomService ?? RoomService(
              client,
              context.read<UserService>(),
              userRepository,
              userKeysRepository,
              roomRepository,
              locationRepository,
              locationHistoryRepository,
              sharingPreferencesRepository,
              locationManager,
              roomLocationHistoryRepository: roomLocationHistoryRepository,
            );
            rs.locationDispatch = locationDispatch;
            return rs;
          },
          dispose: (_, rs) => rs.dispose(),
        ),
      ],
      child: MultiBlocProvider(
        providers: [
          BlocProvider<AvatarBloc>(
            create: (context) => AvatarBloc(client: client),
          ),
          BlocProvider<MapBloc>(
            create: (context) => MapBloc(
              locationManager: context.read<LocationManager>(),
              locationRepository: context.read<LocationRepository>(),
              databaseService: context.read<DatabaseService>(),
            ),
          ),
          BlocProvider<ContactsBloc>(
            create: (context) => ContactsBloc(
              roomService: context.read<RoomService>(),
              userRepository: context.read<UserRepository>(),
              mapBloc: context.read<MapBloc>(),
              locationRepository: context.read<LocationRepository>(),
              userLocationProvider: context.read<UserLocationProvider>(),
              sharingPreferencesRepository: context.read<SharingPreferencesRepository>(),
            ),
          ),
          BlocProvider<GroupsBloc>(
            create: (context) => GroupsBloc(
              roomService: context.read<RoomService>(),
              roomRepository: context.read<RoomRepository>(),
              userRepository: context.read<UserRepository>(),
              mapBloc: context.read<MapBloc>(),
              locationRepository: context.read<LocationRepository>(),
              userLocationProvider: context.read<UserLocationProvider>(),
            ),
          ),
          BlocProvider<MapIconsBloc>(
            create: (context) => MapIconsBloc(
              mapIconRepository: MapIconRepository(databaseService),
            ),
          ),
          BlocProvider<InvitationsBloc>(
            create: (context) => InvitationsBloc(
              repository: InvitationsRepository(),
            )..add(LoadInvitations()),
          ),
          ChangeNotifierProxyProvider5<AvatarBloc, MapBloc, ContactsBloc, GroupsBloc, InvitationsBloc, SyncManager>(
            create: (context) {
              // Create MapIconSyncService
              final mapIconRepository = MapIconRepository(databaseService);
              final mapIconSyncService = MapIconSyncService(
                client: client,
                mapIconRepository: mapIconRepository,
                mapIconsBloc: context.read<MapIconsBloc>(),
              );

              final messageProcessor = MessageProcessor(
                locationRepository,
                locationHistoryRepository,
                messageParser,
                client,
                avatarBloc: context.read<AvatarBloc>(),
                mapIconSyncService: mapIconSyncService,
                roomLocationHistoryRepository: roomLocationHistoryRepository,
                userRepository: userRepository,
                sharingPreferencesRepository: sharingPreferencesRepository,
                userService: userService,
                locationManager: context.read<LocationManager>(),
                roomService: roomService,
              );
              return SyncManager(
                client,
                messageProcessor,
                roomRepository,
                userRepository,
                roomService,
                context.read<MapBloc>(),
                context.read<ContactsBloc>(),
                locationRepository,
                context.read<GroupsBloc>(),
                context.read<UserLocationProvider>(),
                context.read<SharingPreferencesRepository>(),
                context.read<InvitationsBloc>(),
                mapIconSyncService: mapIconSyncService,
                locationManager: context.read<LocationManager>(),
              )..startSync();
            },
            update: (context, avatarBloc, mapBloc, contactsBloc, groupsBloc, invitationsBloc, previous) {
              if (previous != null) return previous;

              // Create MapIconSyncService
              final mapIconRepository = MapIconRepository(databaseService);
              final mapIconSyncService = MapIconSyncService(
                client: client,
                mapIconRepository: mapIconRepository,
                mapIconsBloc: context.read<MapIconsBloc>(),
              );

              final messageProcessor = MessageProcessor(
                locationRepository,
                locationHistoryRepository,
                messageParser,
                client,
                avatarBloc: avatarBloc,
                mapIconSyncService: mapIconSyncService,
                roomLocationHistoryRepository: roomLocationHistoryRepository,
                userRepository: userRepository,
                sharingPreferencesRepository: sharingPreferencesRepository,
                userService: userService,
                locationManager: context.read<LocationManager>(),
                roomService: roomService,
              );
              return SyncManager(
                client,
                messageProcessor,
                roomRepository,
                userRepository,
                roomService,
                mapBloc,
                contactsBloc,
                locationRepository,
                groupsBloc,
                context.read<UserLocationProvider>(),
                sharingPreferencesRepository,
                invitationsBloc,
                mapIconSyncService: mapIconSyncService,
                locationManager: context.read<LocationManager>(),
              )..startSync();
            },
          ),
        ],
        child: AnimatedBuilder(
          animation: Listenable.merge([ThemeController.instance, LocaleController.instance]),
          builder: (context, _) => MaterialApp(
            title: 'Grid',
            locale: LocaleController.instance.selected,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            localeListResolutionCallback: LocaleController.resolve,
            theme: _buildTheme(GridTokens.lightScheme()),
            darkTheme: _buildTheme(GridTokens.darkScheme()),
            themeMode: ThemeController.instance.mode,
            builder: (context, child) => Stack(
              children: [
                if (child != null) child,
                const InAppNotificationOverlay(),
              ],
            ),
            home: VersionWrapper(
              client: client,
              child: AppInitializer(client: client),
            ),
            routes: {
              '/welcome': (context) => WelcomeScreen(),
              '/server_select': (context) => ServerSelectScreen(),
              '/login': (context) => LoginScreen(),
              '/signup': (context) => SignUpScreen(),
              '/main': (context) => const MapTab(),
              '/migration': (context) => Scaffold(
                body: Center(
                  child: MigrationModal(),
                ),
              ),
            },
          ),
        ),
      ),
    ),
  );
}

/// Blocks on a retryable error UI when a fatal boot step failed or timed out.
/// Returning hands control back to the boot retry loop in main().
Future<void> _runBootErrorFlow(Object error) async {
  final completer = Completer<void>();
  runApp(
    AnimatedBuilder(
      animation: Listenable.merge([ThemeController.instance, LocaleController.instance]),
      builder: (context, _) => MaterialApp(
        title: 'Grid',
            locale: LocaleController.instance.selected,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            localeListResolutionCallback: LocaleController.resolve,
        debugShowCheckedModeBanner: false,
        theme: _buildTheme(GridTokens.lightScheme()),
        darkTheme: _buildTheme(GridTokens.darkScheme()),
        themeMode: ThemeController.instance.mode,
        home: BootErrorScreen(
          error: error,
          onRetry: () {
            if (!completer.isCompleted) completer.complete();
          },
        ),
      ),
    ),
  );
  await completer.future;
}

/// Blocks boot with a recovery UI when the encryption key is genuinely gone.
/// `runApp` here replaces any prior tree; the completer holds main() until
/// the user resets, after which the normal boot path proceeds and another
/// `runApp` overwrites this one.
Future<void> _runKeyRecoveryFlow(DatabaseService databaseService) async {
  final completer = Completer<void>();
  runApp(
    AnimatedBuilder(
      animation: Listenable.merge([ThemeController.instance, LocaleController.instance]),
      builder: (context, _) => MaterialApp(
        title: 'Grid',
            locale: LocaleController.instance.selected,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            localeListResolutionCallback: LocaleController.resolve,
        debugShowCheckedModeBanner: false,
        theme: _buildTheme(GridTokens.lightScheme()),
        darkTheme: _buildTheme(GridTokens.darkScheme()),
        themeMode: ThemeController.instance.mode,
        home: KeyRecoveryScreen(
          databaseService: databaseService,
          onResetComplete: () {
            if (!completer.isCompleted) completer.complete();
          },
        ),
      ),
    ),
  );
  await completer.future;
}

/// Build the app theme from a Grid-tokenized ColorScheme.
///
/// - Geist for UI body text, Geist Mono for status/coords/timestamps
///   (apply mono ad-hoc per widget via `GoogleFonts.geistMono`).
/// - Surfaces, shadows and rounded radii match the design tokens.
ThemeData _buildTheme(ColorScheme scheme) {
  final base = scheme.brightness == Brightness.dark
      ? ThemeData.dark(useMaterial3: true)
      : ThemeData.light(useMaterial3: true);

  final gridColors = scheme.brightness == Brightness.dark
      ? GridColors.dark()
      : GridColors.light();

  final textTheme = GoogleFonts.getTextTheme('Geist', base.textTheme).apply(
    bodyColor: scheme.onSurface,
    displayColor: scheme.onSurface,
  );

  return base.copyWith(
    extensions: <ThemeExtension<dynamic>>[gridColors],
    colorScheme: scheme,
    scaffoldBackgroundColor: scheme.surface,
    canvasColor: scheme.surface,
    textTheme: textTheme,
    primaryTextTheme: textTheme,
    appBarTheme: AppBarTheme(
      backgroundColor: scheme.surface,
      foregroundColor: scheme.onSurface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      centerTitle: false,
      titleTextStyle: GoogleFonts.getFont('Geist',
        color: scheme.onSurface,
        fontSize: 17,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.015,
      ),
    ),
    cardTheme: CardThemeData(
      color: scheme.surfaceVariant,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(GridTokens.rLg),
        side: BorderSide(color: scheme.outlineVariant, width: 1),
      ),
    ),
    dividerColor: scheme.outlineVariant,
    iconTheme: IconThemeData(color: scheme.onSurface),
    primaryIconTheme: IconThemeData(color: scheme.onPrimary),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        backgroundColor: scheme.primary,
        foregroundColor: scheme.onPrimary,
        elevation: 0,
        minimumSize: const Size.fromHeight(52),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
        ),
        textStyle: GoogleFonts.getFont('Geist',
          fontSize: 16,
          fontWeight: FontWeight.w600,
        ),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: scheme.onSurface,
        minimumSize: const Size.fromHeight(52),
        side: BorderSide(color: scheme.outline, width: 1),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
        ),
        textStyle: GoogleFonts.getFont('Geist',
          fontSize: 16,
          fontWeight: FontWeight.w600,
        ),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: scheme.primary,
        textStyle: GoogleFonts.getFont('Geist',
          fontSize: 15,
          fontWeight: FontWeight.w500,
        ),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: scheme.surfaceVariant,
      hintStyle: GoogleFonts.getFont('Geist',color: gridColors.text3, fontSize: 15),
      labelStyle: GoogleFonts.getFont('Geist',color: gridColors.text2, fontSize: 13),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(GridTokens.rMd),
        borderSide: BorderSide(color: scheme.outlineVariant),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(GridTokens.rMd),
        borderSide: BorderSide(color: scheme.outlineVariant),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(GridTokens.rMd),
        borderSide: BorderSide(color: scheme.primary, width: 1.5),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: scheme.inverseSurface,
      contentTextStyle: GoogleFonts.getFont('Geist',color: scheme.onInverseSurface),
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(GridTokens.rMd),
      ),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: scheme.surface,
      surfaceTintColor: Colors.transparent,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(GridTokens.r2Xl),
        ),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: scheme.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(GridTokens.rXl),
      ),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.selected)
            ? Colors.white
            : scheme.onSurface.withOpacity(0.5),
      ),
      trackColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.selected)
            ? scheme.primary
            : scheme.surfaceContainerHighest,
      ),
    ),
  );
}
