import 'dart:async';
import 'dart:isolate';
import 'dart:ui' show IsolateNameServer;

import 'package:flutter_test/flutter_test.dart';
import 'package:grid_frontend/services/location/location_sender_owner.dart';
import 'package:grid_frontend/services/location/location_update.dart';

LocationUpdate _fix([double lat = 40]) => LocationUpdate(
      latitude: lat,
      longitude: -74,
      accuracy: 10,
      speed: 0,
      heading: 0,
      altitude: 0,
      timestamp: DateTime.fromMillisecondsSinceEpoch(1000),
      isMoving: false,
      batteryLevel: .5,
    );

const _short = Duration(milliseconds: 300);

/// The app in its own isolate, as in production.
Future<void> _appIsolate(SendPort out) async {
  final inbox = ReceivePort();
  AppLocationSender.instance.onFix((fix) async => out.send(fix.latitude));
  await AppLocationSender.instance.claim();
  out.send(inbox.sendPort);
  await for (final command in inbox) {
    if (command == 'block') {
      // Dart work, such as a long catch-up, not a native sleep.
      final busy = Stopwatch()..start();
      while (busy.elapsedMilliseconds < 2000) {}
    } else if (command == 'release') {
      AppLocationSender.instance.release();
      out.send('released');
    }
  }
}

class _App {
  _App(this.isolate, this.commands, this.events);
  final Isolate isolate;
  final SendPort commands;
  final StreamIterator<dynamic> events;

  static Future<_App> start() async {
    final out = ReceivePort();
    final events = StreamIterator<dynamic>(out);
    final isolate = await Isolate.spawn(_appIsolate, out.sendPort);
    await events.moveNext();
    addTearDown(() {
      isolate.kill(priority: Isolate.immediate);
      out.close();
    });
    return _App(isolate, events.current as SendPort, events);
  }

  Future<dynamic> next() async {
    await events.moveNext();
    return events.current;
  }

  Future<void> kill() async {
    final exit = ReceivePort();
    isolate.addOnExitListener(exit.sendPort);
    isolate.kill(priority: Isolate.immediate);
    await exit.first;
  }
}

void main() {
  tearDown(() {
    for (final name in ['app', 'app_control', 'worker']) {
      IsolateNameServer.removePortNameMapping('grid.location_sender.$name');
    }
  });

  test('worker sends when the app has not run', () async {
    final turn = await WorkerLocationTurn.begin(_fix());
    expect(turn.shouldSend, isTrue);
    expect(turn.clientIsStale, isFalse);
    turn.end();
  });

  test('a running app receives the fix and the worker does not send', () async {
    final app = await _App.start();
    final turn = await WorkerLocationTurn.begin(_fix(41));
    expect(turn.shouldSend, isFalse);
    expect(turn.clientIsStale, isTrue);
    turn.end();
    expect(await app.next(), 41);
  });

  test('worker takes over after the app closes, with a fresh client', () async {
    final app = await _App.start();
    await app.kill();
    final first = await WorkerLocationTurn.begin(_fix(), timeout: _short);
    expect(first.shouldSend, isTrue);
    expect(first.clientIsStale, isTrue);
    first.end();

    // The client opened for that fix stays valid for the next one.
    final second = await WorkerLocationTurn.begin(_fix(), timeout: _short);
    expect(second.shouldSend, isTrue);
    expect(second.clientIsStale, isFalse);
    second.end();
  });

  test('a busy app still owns sending', () async {
    final app = await _App.start();
    app.commands.send('block');
    await Future<void>.delayed(const Duration(milliseconds: 100));
    final turn = await WorkerLocationTurn.begin(_fix(42), timeout: _short);
    expect(turn.shouldSend, isFalse);
    turn.end();
    expect(await app.next(), 42);
  });

  test('worker sends if the app failed to start', () async {
    final app = await _App.start();
    app.commands.send('release');
    expect(await app.next(), 'released');
    final turn = await WorkerLocationTurn.begin(_fix());
    expect(turn.shouldSend, isTrue);
    expect(turn.clientIsStale, isTrue);
    turn.end();
  });

  test('app start waits for the worker, which stops early', () async {
    final turn = await WorkerLocationTurn.begin(_fix());
    expect(turn.shouldSend, isTrue);

    var started = false;
    final app = _App.start().then((app) {
      started = true;
      return app;
    });
    while (turn.shouldSend) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(turn.clientIsStale, isTrue);
    expect(started, isFalse);
    turn.end();
    await app;
    expect(started, isTrue);
  });

  test('fix handed over during app start is sent once ready', () async {
    final sender = AppLocationSender.instance;
    addTearDown(sender.release);
    await sender.claim();
    final turn = await WorkerLocationTurn.begin(_fix(43));
    expect(turn.shouldSend, isFalse);
    turn.end();

    final received = Completer<LocationUpdate>();
    sender.onFix((fix) async => received.complete(fix));
    final fix = await received.future;
    expect(fix.latitude, 43);
    expect(fix.timestamp, _fix().timestamp);
    expect(fix.batteryLevel, .5);
  });
}
