import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:libre_location/libre_location.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:grid_frontend/services/location/home_geofence_service.dart';
import 'package:grid_frontend/services/location/location_sharing_guard.dart';
import 'package:grid_frontend/services/location/location_update.dart';
import 'package:grid_frontend/services/sharing_state_notifier.dart';

class FakeGeofencePlatform extends LibreLocationPlatform {
  final events = StreamController<GeofenceEvent>.broadcast(sync: true);
  @override
  Stream<GeofenceEvent> get geofenceStream => events.stream;
  @override
  Future<void> addGeofence(Geofence geofence) async {}
  @override
  Future<void> removeGeofence(String id) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('startup pauses before ENTER and native EXIT does not resume', () async {
    SharedPreferences.setMockInitialValues({
      'auto_pause_at_home_enabled': true,
      'home_location': '0,0',
      'home_radius': 150.0,
    });
    final previousPlatform = LibreLocationPlatform.instance;
    final platform = FakeGeofencePlatform();
    LibreLocationPlatform.instance = platform;
    final state = SharingStateNotifier();
    var now = DateTime.utc(2026, 12, 9, 12);
    final guard = LocationSharingGuard(now: () => now);
    final service = HomeGeofenceService(state, sharingGuard: guard);
    addTearDown(() async {
      await service.stop();
      await platform.events.close();
      LibreLocationPlatform.instance = previousPlatform;
      state.dispose();
    });
    await service.start();
    expect(state.pausedAtHome, isTrue);
    platform.events.add(GeofenceEvent(
      geofence: const Geofence(
          id: 'grid_home', latitude: 0, longitude: 0, radiusMeters: 150),
      transition: GeofenceTransition.exit,
      timestamp: now,
    ));
    expect(state.pausedAtHome, isTrue);

    LocationUpdate outside() => LocationUpdate(
        latitude: .01,
        longitude: 0,
        accuracy: 10,
        timestamp: now,
        altitude: 0,
        speed: 0,
        heading: 0,
        isMoving: true);
    expect(await guard.allows(outside()), isFalse);
    now = now.add(const Duration(seconds: 30));
    expect(await guard.allows(outside()), isTrue);
    expect(state.pausedAtHome, isFalse);

    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('auto_pause_at_home_enabled', false);
    await service.syncFromPrefs();
    // A late ENTER from a removed geofence must not restore the pause.
    platform.events.add(GeofenceEvent(
      geofence: const Geofence(
          id: 'grid_home', latitude: 0, longitude: 0, radiusMeters: 150),
      transition: GeofenceTransition.enter,
      timestamp: now,
    ));
    expect(state.pausedAtHome, isFalse);
  });
}
