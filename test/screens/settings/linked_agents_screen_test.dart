import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grid_frontend/l10n/l10n.dart';
import 'package:mocktail/mocktail.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:grid_frontend/screens/settings/linked_agents_screen.dart';
import 'package:grid_frontend/services/linked_agent_service.dart';
import 'package:grid_frontend/services/room_service.dart';
import 'package:grid_frontend/services/location_manager.dart';
import 'package:grid_frontend/services/location/location_update.dart';
import 'package:grid_frontend/widgets/grid/grid_button.dart';
import 'package:grid_frontend/services/sharing_state_notifier.dart';
import 'package:grid_frontend/styles/grid_colors.dart';

class MockRooms extends Mock implements RoomService {}

class MockLocations extends Mock implements LocationManager {}

class MockAgents extends Mock implements LinkedAgentService {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const id = '0123456789abcdef0123456789abcdef';
  late MockRooms rooms;
  late MockAgents agents;
  late MockLocations locations;
  const roomId = '!private:example.test';
  final fix = LocationUpdate(
      latitude: 40,
      longitude: -73,
      accuracy: 5,
      speed: 0,
      heading: 0,
      altitude: 0,
      timestamp: DateTime.now(),
      isMoving: false);
  setUpAll(() => registerFallbackValue(fix));
  late SharingStateNotifier sharing;
  final agent = LinkedAgent.fromJson({
    'id': id,
    'name': 'My assistant',
    'agent_user_id': '@grid_agent_$id:example.test',
    'room_id': null,
    'state': 'pending',
    'sharing_enabled': false,
    'confirmation_code': '123456',
    'created_at': '2026-12-10T12:00:00Z'
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    sharing = SharingStateNotifier();
    rooms = MockRooms();
    agents = MockAgents();
    locations = MockLocations();
    when(() => locations.grabLocationAndPing()).thenAnswer((_) async => fix);
    when(() => rooms.sendLocationEvent(roomId, any()))
        .thenAnswer((_) async => false);
    when(() => agents.lastSent(id)).thenAnswer((_) async => null);
    when(() => agents.sentHistory(id)).thenAnswer((_) async => []);
    when(() => rooms.linkedAgents).thenReturn(agents);
    when(() => agents.refresh()).thenAnswer((_) async => []);
    when(() => agents.locallyBlocked()).thenAnswer((_) async => {});
    when(() => agents.pendingRemovals()).thenAnswer((_) async => {});
    when(() => agents.preview(id)).thenAnswer((_) async => agent);
  });
  tearDown(() => sharing.dispose());

  Future<void> show(WidgetTester tester,
      {bool pairing = true, bool dark = false}) async {
    await tester.pumpWidget(MultiProvider(
        providers: [
          Provider<RoomService>.value(value: rooms),
          ChangeNotifierProvider<LocationManager>.value(value: locations),
          ChangeNotifierProvider<SharingStateNotifier>.value(value: sharing),
        ],
        child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: ThemeData(
                brightness: dark ? Brightness.dark : Brightness.light,
                extensions: [dark ? GridColors.dark() : GridColors.light()]),
            home: LinkedAgentsScreen(pairingId: pairing ? id : null))));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  testWidgets(
      'scanning requires explicit permission and matching code; cancelling creates no account',
      (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await show(tester);
    expect(find.text('Connect My assistant?'), findsOneWidget);
    expect(find.text('123456'), findsOneWidget);
    expect(
        find.textContaining('Allow this agent to read your precise location'),
        findsOneWidget);
    verifyNever(() => agents.approve(id));
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    verifyNever(() => agents.approve(id));
    expect(
        find.text(
            'No linked agents yet. Set up the Grid MCP connector or OpenClaw plugin, then scan its pairing code.'),
        findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'approval errors leave a retryable screen and never create a room',
      (tester) async {
    when(() => agents.approve(id))
        .thenThrow(StateError('Pairing expired. Scan a new code.'));
    await show(tester);
    await tester.tap(find.text('Allow location access'));
    await tester.pumpAndSettle();
    expect(find.text('Pairing expired. Scan a new code.'), findsOneWidget);
    verify(() => agents.approve(id)).called(1);
    verifyNever(() => rooms.createAgentRoom(agent));
    await tester.pumpWidget(const SizedBox());
  });
  LinkedAgent active({bool enabled = true}) => LinkedAgent.fromJson({
        'id': id,
        'name': 'My assistant',
        'agent_user_id': '@grid_agent_$id:example.test',
        'room_id': roomId,
        'state': 'active',
        'sharing_enabled': enabled,
        'confirmation_code': '123456',
        'created_at': '2026-12-10T12:00:00Z',
      });

  testWidgets(
      'already active pairing sends a fresh stationary fix and retries until confirmed',
      (tester) async {
    when(() => agents.refresh()).thenAnswer((_) async => [active()]);
    await show(tester, pairing: false);
    verify(() => locations.grabLocationAndPing()).called(1);
    verify(() => rooms.sendLocationEvent(roomId, fix)).called(1);
    expect(find.text('WAITING FOR LOCATION'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    verifyNever(() => locations.grabLocationAndPing());
    var sent = false;
    when(() => rooms.sendLocationEvent(roomId, fix)).thenAnswer((_) async {
      sent = true;
      return true;
    });
    when(() => agents.lastSent(id)).thenAnswer((_) async =>
        sent ? {'sent_at': DateTime.now().toIso8601String()} : null);
    await tester.pump(const Duration(seconds: 30));
    await tester.pump();
    verify(() => rooms.sendLocationEvent(roomId, fix)).called(1);
    verify(() => locations.grabLocationAndPing()).called(1);
    expect(find.text('SHARING'), findsOneWidget);
    await tester.pump(const Duration(seconds: 35));
    verifyNever(() => locations.grabLocationAndPing());
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('shows GPS acquisition separately from the encrypted send',
      (tester) async {
    final gps = Completer<LocationUpdate?>();
    final delivery = Completer<bool>();
    when(() => agents.refresh()).thenAnswer((_) async => [active()]);
    when(() => locations.grabLocationAndPing()).thenAnswer((_) => gps.future);
    when(() => rooms.sendLocationEvent(roomId, fix))
        .thenAnswer((_) => delivery.future);
    await show(tester, pairing: false);
    expect(find.text('Getting location…'), findsOneWidget);
    expect(find.text('GPS may take up to 30 seconds.'), findsOneWidget);
    verifyNever(() => rooms.sendLocationEvent(any(), any()));
    gps.complete(fix);
    await tester.pump();
    expect(find.text('Sending location…'), findsOneWidget);
    expect(find.text('Getting location…'), findsNothing);
    delivery.complete(false);
    await tester.pump();
    expect(find.text('Send location now'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'first-fix retries are bounded and manual retry works in dark theme',
      (tester) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    when(() => agents.refresh()).thenAnswer((_) async => [active()]);
    await show(tester, pairing: false, dark: true);
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(seconds: 35));
      await tester.pump();
    }
    verify(() => locations.grabLocationAndPing()).called(3);
    await tester.ensureVisible(find.text('Send location now'));
    await tester.tap(find.text('Send location now'));
    await tester.pumpAndSettle();
    verify(() => locations.grabLocationAndPing()).called(1);
    expect(find.textContaining('No update sent yet.'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'global pause and per-agent pause suppress first fixes and manual sends',
      (tester) async {
    when(() => agents.refresh()).thenAnswer((_) async => [active()]);
    await sharing.setUserIncognito(true);
    await show(tester, pairing: false);
    expect(find.text('GRID SHARING PAUSED'), findsOneWidget);
    expect(
        tester
            .widget<GridButton>(
                find.widgetWithText(GridButton, 'Send location now'))
            .onPressed,
        isNull);
    verifyNever(() => locations.grabLocationAndPing());
    await tester.pumpWidget(const SizedBox());
    await sharing.setUserIncognito(false);
    when(() => agents.refresh())
        .thenAnswer((_) async => [active(enabled: false)]);
    await show(tester, pairing: false);
    expect(find.text('PAUSED'), findsOneWidget);
    verifyNever(() => locations.grabLocationAndPing());
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a failed fresh fix never falls back to an old cached location',
      (tester) async {
    when(() => agents.refresh()).thenAnswer((_) async => [active()]);
    when(() => locations.grabLocationAndPing()).thenAnswer((_) async => null);
    await show(tester, pairing: false);
    verifyNever(() => rooms.sendLocationEvent(any(), any()));
    verifyNever(() => rooms.updateSingleRoom(any()));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('recent locations expand inline and scroll in the new theme',
      (tester) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final history = List.generate(
        12,
        (index) => <String, dynamic>{
              'event_id': 'event-$index',
              'msgtype': 'm.location',
              'geo_uri': 'geo:${40 + index},-73',
              'accuracy': 5,
              'sent_at': DateTime.now()
                  .subtract(Duration(minutes: index))
                  .toIso8601String(),
            });
    when(() => agents.refresh()).thenAnswer((_) async => [active()]);
    when(() => agents.lastSent(id)).thenAnswer((_) async => history.first);
    when(() => agents.sentHistory(id)).thenAnswer((_) async => history);
    await show(tester, pairing: false, dark: true);
    expect(find.byTooltip('Refresh agents'), findsOneWidget);
    expect(find.text('40.00000, -73.00000'), findsNothing);
    await tester.tap(find.text('Recent locations'));
    await tester.pumpAndSettle();
    expect(find.text('LAST 24 HOURS · UP TO 100 UPDATES'), findsOneWidget);
    expect(find.text('40.00000, -73.00000'), findsOneWidget);
    final list = find.byKey(const ValueKey('agent-history-$id'));
    await tester.drag(list, const Offset(0, -800));
    await tester.pumpAndSettle();
    expect(find.text('51.00000, -73.00000'), findsOneWidget);
    expect(find.text('Linked agents'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Recent locations'));
    await tester.pumpAndSettle();
    expect(list, findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
