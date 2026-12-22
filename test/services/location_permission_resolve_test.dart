import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:grid_frontend/services/location/libre_location_service.dart';
import 'package:libre_location/libre_location.dart' as libre;

void main() {
  const always = libre.LocationPermission.always;
  const whileInUse = libre.LocationPermission.whileInUse;
  const denied = libre.LocationPermission.denied;

  test('Always is used without asking again', () async {
    var requests = 0;
    final result = await LibreLocationService.resolvePermission(
      check: () async => always,
      request: () async {
        requests++;
        return always;
      },
      isIOS: true,
    );
    expect(result, always);
    expect(requests, 0);
  });

  test('an unanswered iOS upgrade continues with While Using', () async {
    final never = Completer<libre.LocationPermission>();
    final result = await LibreLocationService.resolvePermission(
      check: () async => whileInUse,
      request: () => never.future,
      isIOS: true,
      upgradeTimeout: const Duration(milliseconds: 20),
    );
    expect(result, whileInUse);
  });

  test('an answered iOS upgrade returns the new permission', () async {
    final result = await LibreLocationService.resolvePermission(
      check: () async => whileInUse,
      request: () async => always,
      isIOS: true,
      upgradeTimeout: const Duration(seconds: 5),
    );
    expect(result, always);
  });

  test('Android waits for the request answer', () async {
    final answer = Completer<libre.LocationPermission>();
    final result = LibreLocationService.resolvePermission(
      check: () async => whileInUse,
      request: () => answer.future,
      isIOS: false,
      upgradeTimeout: const Duration(milliseconds: 20),
    );
    await Future<void>.delayed(const Duration(milliseconds: 60));
    answer.complete(always);
    expect(await result, always);
  });

  test('a first request waits for the user, also on iOS', () async {
    final answer = Completer<libre.LocationPermission>();
    final result = LibreLocationService.resolvePermission(
      check: () async => denied,
      request: () => answer.future,
      isIOS: true,
      upgradeTimeout: const Duration(milliseconds: 20),
    );
    await Future<void>.delayed(const Duration(milliseconds: 60));
    answer.complete(whileInUse);
    expect(await result, whileInUse);
  });
}
