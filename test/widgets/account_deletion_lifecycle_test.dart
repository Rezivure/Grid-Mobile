import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grid_frontend/l10n/l10n.dart';
import 'package:matrix/matrix.dart';
import 'package:mocktail/mocktail.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:grid_frontend/blocs/avatar/avatar_bloc.dart';
import 'package:grid_frontend/blocs/contacts/contacts_bloc.dart';
import 'package:grid_frontend/blocs/groups/groups_bloc.dart';
import 'package:grid_frontend/blocs/invitations/invitations_bloc.dart';
import 'package:grid_frontend/blocs/map/map_bloc.dart';
import 'package:grid_frontend/providers/auth_provider.dart';
import 'package:grid_frontend/providers/user_location_provider.dart';
import 'package:grid_frontend/repositories/location_repository.dart';
import 'package:grid_frontend/repositories/room_repository.dart';
import 'package:grid_frontend/repositories/user_repository.dart';
import 'package:grid_frontend/repositories/sharing_preferences_repository.dart';
import 'package:grid_frontend/services/database_service.dart';
import 'package:grid_frontend/services/location_manager.dart';
import 'package:grid_frontend/services/location/libre_location_service.dart';
import 'package:grid_frontend/services/message_processor.dart';
import 'package:grid_frontend/services/room_service.dart';
import 'package:grid_frontend/services/sync_manager.dart';
import 'package:grid_frontend/services/account_deletion_service.dart';
import 'package:grid_frontend/screens/settings/account_deletion_screen.dart';
import 'package:grid_frontend/styles/grid_colors.dart';
import 'package:grid_frontend/widgets/app_initializer.dart';

import '../screens/settings/account_deletion_screen_test.dart' as deletion;

class MockClient extends Mock implements Client {}

class MockMessageProcessor extends Mock implements MessageProcessor {}

class MockRoomRepository extends Mock implements RoomRepository {}

class MockUserRepository extends Mock implements UserRepository {}

class MockRoomService extends Mock implements RoomService {}

class MockMapBloc extends Mock implements MapBloc {}

class MockContactsBloc extends Mock implements ContactsBloc {}

class MockLocationRepository extends Mock implements LocationRepository {}

class MockGroupsBloc extends Mock implements GroupsBloc {}

class MockLocations extends Mock implements UserLocationProvider {}

class MockSharingRepository extends Mock
    implements SharingPreferencesRepository {}

class MockInvitationsBloc extends Mock implements InvitationsBloc {}

class MockLocationManager extends Mock implements LocationManager {}

class MockDatabase extends Mock implements DatabaseService {}

class MockAuth extends Mock implements AuthProvider {}

class MockAvatars extends Mock implements AvatarBloc {}

class TestSyncManager extends SyncManager {
  TestSyncManager(Client client)
      : super(
            client,
            MockMessageProcessor(),
            MockRoomRepository(),
            MockUserRepository(),
            MockRoomService(),
            MockMapBloc(),
            MockContactsBloc(),
            MockLocationRepository(),
            MockGroupsBloc(),
            MockLocations(),
            MockSharingRepository(),
            MockInvitationsBloc());
  bool failed = false;
  @override
  bool get authenticationFailed => failed;
  void revokeSession() {
    failed = true;
    notifyListeners();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late MockClient client;
  late TestSyncManager sync;
  setUp(() {
    SharedPreferences.setMockInitialValues({'serverType': 'default'});
    dotenv.testLoad(
        fileInput:
            'GAUTH_URL=https://auth.example\nMATRIX_SERVER_URL=https://matrix.example');
    client = MockClient();
    when(() => client.syncPending).thenReturn(false);
    when(() => client.isLogged()).thenReturn(false);
    sync = TestSyncManager(client);
  });
  tearDown(() => sync.dispose());

  testWidgets('stale default preference cannot route a custom bearer to Grid',
      (tester) async {
    when(() => client.userID).thenReturn('@alice:custom.example');
    when(() => client.homeserver)
        .thenReturn(Uri.parse('https://custom.example'));
    when(() => client.accessToken).thenReturn('custom-server-token');
    Object? error;
    await tester.pumpWidget(Provider<Client>.value(
      value: client,
      child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Builder(builder: (context) {
            try {
              buildAccountDeletionScreen(context);
            } catch (caught) {
              error = caught;
            }
            return const SizedBox();
          })),
    ));
    expect((await SharedPreferences.getInstance()).getString('serverType'),
        'default');
    expect(error, isA<AccountDeletionException>());
    verifyNever(() => client.accessToken);
  });

  testWidgets('startup restores a saved deletion after Matrix has signed out',
      (tester) async {
    const storage =
        MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(storage,
        (call) async {
      if (call.method == 'read' &&
          call.arguments['key'] == AccountDeletionStore.key) {
        return jsonEncode(deletion.pending.toJson());
      }
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(storage, null));
    await tester.pumpWidget(MultiProvider(
      providers: [
        Provider<Client>.value(value: client),
        ListenableProvider<LocationManager>.value(value: MockLocationManager()),
        ListenableProvider<SyncManager>.value(value: sync),
        Provider<DatabaseService>.value(value: MockDatabase()),
        ListenableProvider<AuthProvider>.value(value: MockAuth()),
        ListenableProvider<UserLocationProvider>.value(value: MockLocations()),
        Provider<AvatarBloc>.value(value: MockAvatars()),
        Provider<ContactsBloc>.value(value: MockContactsBloc()),
        Provider<GroupsBloc>.value(value: MockGroupsBloc()),
        Provider<MapBloc>.value(value: MockMapBloc()),
      ],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: ThemeData.light().copyWith(extensions: [GridColors.light()]),
        home: AppInitializer(client: client),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pumpAndSettle();
    expect(find.byType(AccountDeletionScreen), findsOneWidget);
    expect(find.text('Finish deletion'), findsOneWidget);
    expect(find.text(deletion.user), findsOneWidget);
    verifyNever(() => client.isLogged());
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'revocation during completion keeps deletion mounted until receipt and cleanup',
      (tester) async {
    final store = deletion.MemoryStore()..pending = deletion.pending;
    final service = deletion.FakeService(store)
      ..completion = Completer<PendingAccountDeletion>();
    var redirects = 0;
    var cleanups = 0;
    void authListener() =>
        sync.navigateAfterAuthenticationFailure(() => redirects++);
    sync.addListener(authListener);
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: ThemeData.light().copyWith(extensions: [GridColors.light()]),
      home: AccountDeletionScreen(
          service: service,
          syncManager: sync,
          clearLocalData: () async {
            cleanups++;
          },
          onFinished: () {}),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Finish deletion'));
    await tester.pump();
    sync.revokeSession();
    await tester.pump();
    expect(redirects, 0);
    expect(cleanups, 0);
    expect(find.byType(AccountDeletionScreen), findsOneWidget);
    expect(store.pending?.deleted, false);
    service.completion!.complete(deletion.pending.confirmed());
    await tester.pumpAndSettle();
    expect(cleanups, 1);
    expect(store.pending, isNull);
    sync.removeListener(authListener);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('navigation queued before deletion opens rechecks its scope',
      (tester) async {
    await tester.pumpWidget(const SizedBox());
    var redirects = 0;
    sync.revokeSession();
    sync.navigateAfterAuthenticationFailure(() => redirects++);
    final release = sync.deferAuthenticationNavigation();
    await tester.pump();
    expect(redirects, 0);
    release();
    sync.navigateAfterAuthenticationFailure(() => redirects++);
    tester.binding.scheduleFrame();
    await tester.pump();
    expect(redirects, 1);
  });

  testWidgets(
      'deletion drains late auth cleanup before a new session can start',
      (tester) async {
    final real = SyncManager(
        client,
        MockMessageProcessor(),
        MockRoomRepository(),
        MockUserRepository(),
        MockRoomService(),
        MockMapBloc(),
        MockContactsBloc(),
        MockLocationRepository(),
        MockGroupsBloc(),
        MockLocations(),
        MockSharingRepository(),
        MockInvitationsBloc());
    addTearDown(real.dispose);
    final clearStarted = Completer<void>();
    final finishClear = Completer<void>();
    when(() => client.isLogged()).thenReturn(true);
    when(() => client.getTokenOwner())
        .thenThrow(MatrixException.fromJson({'errcode': 'M_UNKNOWN_TOKEN'}));
    when(() => client.clear()).thenAnswer((_) {
      clearStarted.complete();
      return finishClear.future;
    });
    final initialization = real.initialize();
    await tester.pump();
    expect(clearStarted.isCompleted, isTrue);
    var cleanupFinished = false;
    final deletionCleanup = real.clearSessionForDeletion().then((_) {
      cleanupFinished = true;
    });
    await tester.pump();
    expect(cleanupFinished, isFalse);
    finishClear.complete();
    await tester.pump();
    await initialization;
    await deletionCleanup;
    expect(real.authenticationFailed, isFalse);
    // A new account on this provider must not inherit a previous auth failure.
    when(() => client.accessToken).thenReturn('new-account-token');
    var redirects = 0;
    real.navigateAfterAuthenticationFailure(() => redirects++);
    tester.binding.scheduleFrame();
    await tester.pump();
    expect(redirects, 0);
    verifyNever(() => client.logout());
  });

  test(
      'cold manager and service both stop native tracking without a Dart start',
      () async {
    const native = MethodChannel('libre_location');
    var stops = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(native, (call) async {
      if (call.method == 'stopTracking') stops++;
      return null;
    });
    addTearDown(() => TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger
        .setMockMethodCallHandler(native, null));
    final manager = LocationManager();
    await manager.initialize();
    await manager.stopTracking();
    expect(stops, 1);
    await manager.stopTracking();
    expect(stops, 2);
    manager.dispose();
    final service = LibreLocationService();
    await service.stop();
    expect(stops, 3);
    service.dispose();
  });
}
