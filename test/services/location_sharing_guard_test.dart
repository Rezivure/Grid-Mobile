import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:grid_frontend/services/location/location_sharing_guard.dart';
import 'package:grid_frontend/services/location/location_update.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DateTime now;
  late LocationSharingGuard guard;

  LocationUpdate fix(
          {double latitude = 0, double accuracy = 10, DateTime? timestamp}) =>
      LocationUpdate(
          latitude: latitude,
          longitude: 0,
          accuracy: accuracy,
          timestamp: timestamp ?? now,
          speed: 0,
          heading: 0,
          altitude: 0,
          isMoving: false);

  Future<void> confirmAway() async {
    expect(await guard.allows(fix(latitude: .01)), isFalse);
    now = now.add(const Duration(seconds: 30));
    expect(await guard.allows(fix(latitude: .01)), isTrue);
  }

  setUp(() {
    now = DateTime.utc(2026, 12, 9, 12);
    SharedPreferences.setMockInitialValues({
      'auto_pause_at_home_enabled': true,
      'home_location': '0,0',
      'home_radius': 150.0,
    });
    guard = LocationSharingGuard(now: () => now);
  });

  test('cold start at home blocks without a geofence event', () async {
    expect(await guard.allows(fix()), isFalse);
    expect(guard.pausedAtHome, isTrue);
  });

  test('one accurate outside outlier cannot resume sharing', () async {
    await guard.allows(fix());
    now = now.add(const Duration(minutes: 1));
    expect(await guard.allows(fix(latitude: .01)), isFalse);
    now = now.add(const Duration(seconds: 30));
    expect(await guard.allows(fix()), isFalse);
    now = now.add(const Duration(seconds: 30));
    expect(await guard.allows(fix(latitude: .01)), isFalse);
  });

  test('departure requires two distinct fixes at least 30 seconds apart',
      () async {
    final first = fix(latitude: .01);
    expect(await guard.allows(first), isFalse);
    now = now.add(const Duration(seconds: 30));
    expect(await guard.allows(first), isFalse); // Another room, same fix.
    expect(await guard.allows(fix(latitude: .01)), isTrue);
    now = now.add(const Duration(seconds: 1));
    expect(await guard.allows(fix()), isFalse); // Arrival pauses at once.
  });

  test('accuracy overlap and exit margin keep sharing paused', () async {
    expect(await guard.allows(fix(latitude: .002, accuracy: 90)), isFalse);
    now = now.add(const Duration(minutes: 1));
    expect(await guard.allows(fix(latitude: .002, accuracy: 90)), isFalse);
  });

  test('stale or future fixes cannot confirm departure', () async {
    final old = now.subtract(const Duration(minutes: 3));
    expect(await guard.allows(fix(latitude: .01, timestamp: old)), isFalse);
    expect(
        await guard.allows(fix(
            latitude: .01, timestamp: now.add(const Duration(seconds: 10)))),
        isFalse);
    expect(await guard.allows(fix(latitude: .01)), isFalse);
  });

  test('a queue retry cannot confirm departure', () async {
    await guard.allows(fix(latitude: .01));
    now = now.add(const Duration(minutes: 1));
    expect(await guard.allows(fix(latitude: .01), observe: false), isFalse);
    expect(guard.pausedAtHome, isTrue);
  });

  test('queued home locations stay blocked after departure', () async {
    final home = fix();
    final away = fix(latitude: .01);
    await confirmAway();
    expect(await guard.allows(home, observe: false), isFalse);
    expect(await guard.allows(away, observe: false), isTrue);
    expect(guard.pausedAtHome, isFalse);
  });

  test('enabling at home pauses immediately and disabling clears the UI',
      () async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('auto_pause_at_home_enabled', false);
    expect(await guard.allows(fix()), isTrue);
    final changes = <bool>[];
    guard.onHomePauseChanged = changes.add;
    await prefs.setBool('auto_pause_at_home_enabled', true);
    await guard.refresh();
    expect(guard.pausedAtHome, isTrue);
    expect(await guard.allows(fix()), isFalse);
    await prefs.setBool('auto_pause_at_home_enabled', false);
    await guard.refresh();
    expect(guard.pausedAtHome, isFalse);
    expect(changes, containsAllInOrder([true, false]));
  });

  test('independent headless guard reads changed settings', () async {
    final headless = LocationSharingGuard(now: () => now);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('auto_pause_at_home_enabled', false);
    expect(await headless.allows(fix()), isTrue);
    await prefs.setBool('auto_pause_at_home_enabled', true);
    expect(await headless.allows(fix()), isFalse);
    await prefs.setBool('auto_pause_at_home_enabled', false);
    await prefs.setBool('incognito_mode', true);
    expect(await headless.allows(fix(latitude: .01)), isFalse);
  });

  test('home ENTER pauses again after confirmed departure', () async {
    await confirmAway();
    guard.onHomeEntry();
    expect(guard.pausedAtHome, isTrue);
    now = now.add(const Duration(seconds: 30));
    expect(await guard.allows(fix(latitude: .01)), isFalse);
  });

  test('invalid home settings fail closed', () async {
    final prefs = await SharedPreferences.getInstance();
    for (final raw in ['invalid', 'NaN,0', '91,0']) {
      await prefs.setString('home_location', raw);
      expect(await guard.allows(fix(latitude: .01)), isFalse);
    }
  });

  test('disabled home pause allows coarse fixes unless incognito is on',
      () async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('auto_pause_at_home_enabled', false);
    expect(await guard.allows(fix(accuracy: 500)), isTrue);
    await prefs.setBool('incognito_mode', true);
    expect(await guard.allows(fix(accuracy: 500)), isFalse);
  });

  test('poor accuracy breaks departure confirmation', () async {
    expect(await guard.allows(fix(latitude: .01)), isFalse);
    now = now.add(const Duration(seconds: 30));
    expect(await guard.allows(fix(latitude: .01, accuracy: 150)), isFalse);
    now = now.add(const Duration(seconds: 30));
    expect(await guard.allows(fix(latitude: .01)), isFalse);
    now = now.add(const Duration(seconds: 30));
    expect(await guard.allows(fix(latitude: .01)), isTrue);
  });

  test('invalid saved radius fails closed', () async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble('home_radius', -1);
    expect(await guard.allows(fix(latitude: .01)), isFalse);
    now = now.add(const Duration(seconds: 30));
    expect(await guard.allows(fix(latitude: .01)), isFalse);
  });

  test('changing home clears old departure evidence', () async {
    await confirmAway();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('home_location', '.01,0');
    expect(await guard.allows(fix(latitude: .01)), isFalse);
  });
}
