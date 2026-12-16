import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:matrix/matrix.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:grid_frontend/services/room_service.dart';
import 'package:grid_frontend/services/user_service.dart';
import 'package:grid_frontend/services/location_manager.dart';
import 'package:grid_frontend/services/location/location_dispatch.dart';
import 'package:grid_frontend/services/location/location_update.dart';
import 'package:grid_frontend/services/sharing_state_notifier.dart';
import 'package:grid_frontend/services/location/location_sharing_guard.dart';
import 'package:grid_frontend/repositories/user_repository.dart';
import 'package:grid_frontend/repositories/user_keys_repository.dart';
import 'package:grid_frontend/repositories/room_repository.dart';
import 'package:grid_frontend/repositories/location_repository.dart';
import 'package:grid_frontend/repositories/location_history_repository.dart';
import 'package:grid_frontend/repositories/sharing_preferences_repository.dart';

class MockClient extends Mock implements Client {}

class MockRoom extends Mock implements Room {}

class MockUser extends Mock implements User {}

class MockUserService extends Mock implements UserService {}

class MockUserRepository extends Mock implements UserRepository {}

class MockUserKeysRepository extends Mock implements UserKeysRepository {}

class MockRoomRepository extends Mock implements RoomRepository {}

class MockLocationRepository extends Mock implements LocationRepository {}

class MockLocationHistoryRepository extends Mock
    implements LocationHistoryRepository {}

class MockSharingPreferencesRepository extends Mock
    implements SharingPreferencesRepository {}

class MockLocationManager extends Mock implements LocationManager {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late RoomService service;
  late MockRoom room;
  late LocationSharingGuard guard;
  late DateTime now;

  LocationUpdate fix(double lat) => LocationUpdate(
      latitude: lat,
      longitude: 0,
      accuracy: 10,
      timestamp: now,
      speed: 0,
      heading: 0,
      altitude: 0,
      isMoving: false);

  setUp(() {
    now = DateTime.now();
    SharedPreferences.setMockInitialValues({
      'home_location': '0,0',
      'home_radius': 150.0,
      'auto_pause_at_home_enabled': true,
    });
    guard = LocationSharingGuard(now: () => now);
    final client = MockClient();
    room = MockRoom();
    when(() => client.getRoomById('!room:test')).thenReturn(room);
    when(() => client.userID).thenReturn('@owner:test');
    when(() => room.client).thenReturn(client);
    when(() => room.id).thenReturn('!room:test');
    when(() => room.postLoad()).thenAnswer((_) async {});
    final members = ['@owner:test', '@friend:test'].map((id) {
      final user = MockUser();
      when(() => user.id).thenReturn(id);
      when(() => user.membership).thenReturn(Membership.join);
      return user;
    }).toList();
    when(() => room.getParticipants()).thenReturn(members);
    when(() => room.requestParticipants()).thenAnswer((_) async => members);
    when(() => room.membership).thenReturn(Membership.join);
    when(() => room.name).thenReturn('Grid:Direct:test');
    final manager = MockLocationManager();
    final users = MockUserService();
    when(() => users.isInSharingWindow('@friend:test'))
        .thenAnswer((_) async => true);
    final history = MockLocationHistoryRepository();
    when(() => history.addLocationPoint(any(), any(), any()))
        .thenAnswer((_) async {});
    when(() => manager.locationStream).thenAnswer((_) => const Stream.empty());
    service = RoomService(
        client,
        users,
        MockUserRepository(),
        MockUserKeysRepository(),
        MockRoomRepository(),
        MockLocationRepository(),
        history,
        MockSharingPreferencesRepository(),
        manager,
        sharingGuard: guard);
  });

  tearDown(() => service.dispose());

  test('first-room send cannot disclose a home location', () async {
    expect(await service.sendLocationEvent('!room:test', fix(0)), isFalse);
    verifyNever(() => room.sendEvent(any()));
  });

  test('manual send respects incognito even with home pause disabled',
      () async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('auto_pause_at_home_enabled', false);
    await prefs.setBool('incognito_mode', true);
    expect(await service.sendLocationEvent('!room:test', fix(.01)), isFalse);
    verifyNever(() => room.sendEvent(any()));
  });

  test('failed home payload is not replayed after enabling pause and leaving',
      () async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('auto_pause_at_home_enabled', false);
    when(() => room.sendEvent(any())).thenThrow(Exception('offline'));
    expect(await service.sendLocationEvent('!room:test', fix(0)), isFalse);
    clearInteractions(room);
    await prefs.setBool('auto_pause_at_home_enabled', true);
    await guard.allows(fix(.01));
    now = now.add(const Duration(seconds: 30));
    final sent = <Map<String, dynamic>>[];
    when(() => room.sendEvent(any())).thenAnswer((call) async {
      sent.add(
          Map<String, dynamic>.from(call.positionalArguments.first as Map));
      return r'$event';
    });
    expect(await service.sendLocationEvent('!room:test', fix(.01)), isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(sent.map((e) => e['geo_uri']), ['geo:0.01,0.0']);
  });

  group('fixes handed over by the background worker', () {
    late SharedPreferences prefs;

    setUp(() async {
      prefs = await SharedPreferences.getInstance();
      await prefs.setBool('auto_pause_at_home_enabled', false);
      when(() => room.encrypted).thenReturn(true);
      when(() => room.sendEvent(any())).thenAnswer((_) async => r'$event');
      when(() => service.client.rooms).thenReturn([room]);
      service.locationDispatch = LocationDispatch(SharingStateNotifier());
    });

    test('are sent even when the position is unchanged', () async {
      expect(await service.sendLocationEvent('!room:test', fix(1)), isTrue);
      // The app's own repeat fixes are still skipped.
      expect(await service.sendLocationEvent('!room:test', fix(1)), isFalse);
      await service.sendBackgroundFix(fix(1));
      verify(() => room.sendEvent(any())).called(2);
    });

    test('are skipped right after another send', () async {
      await service.sendBackgroundFix(fix(1));
      await service.sendBackgroundFix(fix(1));
      verify(() => room.sendEvent(any())).called(1);
    });

    test('are not sent while incognito', () async {
      await prefs.setBool('incognito_mode', true);
      await service.sendBackgroundFix(fix(1));
      verifyNever(() => room.sendEvent(any()));
    });

    test('are not sent from home while paused there', () async {
      await prefs.setBool('auto_pause_at_home_enabled', true);
      await service.sendBackgroundFix(fix(0));
      verifyNever(() => room.sendEvent(any()));
    });
  });
}
