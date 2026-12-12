import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:grid_frontend/screens/settings/linked_agents_screen.dart';
import 'package:grid_frontend/services/linked_agent_service.dart';
import 'package:grid_frontend/services/room_service.dart';
import 'package:grid_frontend/services/sharing_state_notifier.dart';
import 'package:grid_frontend/styles/grid_colors.dart';

class MockRooms extends Mock implements RoomService {}

class MockAgents extends Mock implements LinkedAgentService {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const id = '0123456789abcdef0123456789abcdef';
  late MockRooms rooms;
  late MockAgents agents;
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
    when(() => rooms.linkedAgents).thenReturn(agents);
    when(() => agents.refresh()).thenAnswer((_) async => []);
    when(() => agents.locallyBlocked()).thenAnswer((_) async => {});
    when(() => agents.pendingRemovals()).thenAnswer((_) async => {});
    when(() => agents.preview(id)).thenAnswer((_) async => agent);
  });
  tearDown(() => sharing.dispose());

  Future<void> show(WidgetTester tester) async {
    await tester.pumpWidget(MultiProvider(
        providers: [
          Provider<RoomService>.value(value: rooms),
          ChangeNotifierProvider<SharingStateNotifier>.value(value: sharing),
        ],
        child: MaterialApp(
            theme: ThemeData(extensions: [GridColors.light()]),
            home: const LinkedAgentsScreen(pairingId: id))));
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
    expect(find.textContaining('Allow this agent to read your precise location'),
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
}
