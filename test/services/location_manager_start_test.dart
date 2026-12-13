import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grid_frontend/services/location_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('libre_location');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  late LocationManager manager;
  var permission = 3; // libre_location LocationPermission.always

  setUp(() async {
    calls.clear();
    permission = 3;
    SharedPreferences.setMockInitialValues({'sharing_mode': 'light'});
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'requestPermission':
          return permission;
        case 'isTracking':
          return false;
        default:
          return null;
      }
    });
    for (final event in [
      'position',
      'motionChange',
      'activityChange',
      'providerChange',
      'powerSaveChange',
    ]) {
      messenger.setMockMethodCallHandler(
        MethodChannel('libre_location/$event'),
        (_) async => null,
      );
    }
    manager = LocationManager();
    await manager.initialize();
  });

  tearDown(() async {
    await manager.stopTracking();
    manager.dispose();
    messenger.setMockMethodCallHandler(channel, null);
    for (final event in [
      'position',
      'motionChange',
      'activityChange',
      'providerChange',
      'powerSaveChange',
    ]) {
      messenger.setMockMethodCallHandler(
        MethodChannel('libre_location/$event'),
        null,
      );
    }
  });

  test('first native start includes boot recovery and the saved sharing mode',
      () async {
    await manager.startTracking();

    final start = calls.singleWhere((call) => call.method == 'startTracking');
    final config = Map<String, dynamic>.from(start.arguments as Map);
    expect(config['startOnBoot'], isTrue);
    expect(config['enableHeadless'], isTrue);
    expect(config['stopOnTerminate'], isFalse);
    expect(config['heartbeatInterval'], 1800);
    expect(manager.isTracking, isTrue);

    await manager.startTracking();
    expect(calls.where((call) => call.method == 'startTracking'), hasLength(1));
  });

  test('denied permission does not start native tracking', () async {
    permission = 0;

    await manager.startTracking();

    expect(calls.where((call) => call.method == 'startTracking'), isEmpty);
    expect(manager.isTracking, isFalse);
  });

  testWidgets('a stalled manual GPS request times out and ignores its late fix',
      (tester) async {
    final nativeFix = Completer<Map<String, dynamic>>();
    Map? options;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method != 'getCurrentPosition') return null;
      options = call.arguments as Map;
      return nativeFix.future;
    });
    var updates = 0;
    final subscription = manager.locationStream.listen((_) => updates++);
    var finished = false;
    final request = manager.grabLocationAndPing().then((fix) {
      finished = true;
      return fix;
    });
    await tester.pump();
    expect(finished, isFalse);
    expect(options?['samples'], 1);
    expect(options?['maximumAge'], 0);
    await tester.pump(const Duration(seconds: 35));
    expect(await request, isNull);
    expect(finished, isTrue);
    nativeFix.complete({
      'latitude': 40.0,
      'longitude': -73.0,
      'accuracy': 5.0,
      'timestamp': DateTime.now().millisecondsSinceEpoch,
    });
    await tester.pump();
    expect(updates, 0);
    await tester.runAsync(subscription.cancel);
  });
}
