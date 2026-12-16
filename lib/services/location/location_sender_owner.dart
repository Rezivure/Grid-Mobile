import 'dart:async';
import 'dart:isolate';
import 'dart:ui' show IsolateNameServer;

import 'location_update.dart';

// Flutter engines in one process share this name registry, so the app and the
// Android background worker can find each other. Android drops it with the
// process, which also ends both isolates.
const _appPortName = 'grid.location_sender.app';
const _appControlPortName = 'grid.location_sender.app_control';
const _workerPortName = 'grid.location_sender.worker';

void _register(SendPort port, String name) {
  IsolateNameServer.removePortNameMapping(name);
  IsolateNameServer.registerPortWithName(port, name);
}

/// App side of the rule that one Matrix client sends for this device at a time.
///
/// Each client keeps its place in a room's message sequence in memory, so two
/// clients taking turns get out of step and contacts miss updates. While the
/// app is running it does all the sending, and the background worker hands its
/// fixes over. The worker sends only when there is no app to do it.
class AppLocationSender {
  AppLocationSender._();
  static final instance = AppLocationSender._();

  ReceivePort? _port;
  bool _active = false;
  Future<void> Function(LocationUpdate)? _onFix;
  LocationUpdate? _waiting;

  /// Takes over sending. Call before the app opens its Matrix client.
  ///
  /// Waits for a worker that is mid-send, so the app reads the state the
  /// worker saved. The wait is bounded because it holds up app start.
  Future<void> claim({Duration timeout = const Duration(seconds: 10)}) async {
    if (_port == null) {
      final port = ReceivePort();
      _port = port;
      port.listen(_onMessage);
      final control = Isolate.current.controlPort;
      if (control != null) _register(control, _appControlPortName);
      _register(port.sendPort, _appPortName);
    }
    _active = true;

    // Registered first, then looked: a worker does the same in reverse order,
    // so at least one side always sees the other.
    final worker = IsolateNameServer.lookupPortByName(_workerPortName);
    if (worker == null) return;
    final done = ReceivePort();
    try {
      worker.send(done.sendPort);
      await done.first.timeout(timeout);
    } on TimeoutException {
      print('[LocationSender] Background worker did not finish in time');
    } finally {
      done.close();
    }
  }

  /// Sets where handed-over fixes go. One that arrived during app start is
  /// delivered now.
  void onFix(Future<void> Function(LocationUpdate) handler) {
    _onFix = handler;
    final waiting = _waiting;
    _waiting = null;
    if (waiting != null) _deliver(waiting);
  }

  /// Gives sending back to the worker, for when the app fails to start.
  void release() {
    _active = false;
    _waiting = null;
  }

  void _onMessage(dynamic message) {
    final request = message as Map;
    (request['reply'] as SendPort).send(_active);
    if (!_active) return;
    _deliver(LocationUpdate.fromMap(
        Map<String, dynamic>.from(request['fix'] as Map)));
  }

  void _deliver(LocationUpdate fix) {
    final handler = _onFix;
    if (handler == null) {
      _waiting = fix;
      return;
    }
    unawaited(handler(fix).catchError((Object e) {
      print('[LocationSender] Could not send background fix: $e');
    }));
  }
}

enum _AppState { never, running, gone }

/// One background fix, from the worker's side. See [AppLocationSender].
class WorkerLocationTurn {
  WorkerLocationTurn._(this._port);

  final ReceivePort _port;
  final List<SendPort> _waitingApps = [];

  /// True if the worker should send this fix itself.
  bool get shouldSend => _shouldSend && _waitingApps.isEmpty;
  bool _shouldSend = false;

  /// True if an app has run since the worker's client was opened, or is
  /// waiting to start. The worker's client is then out of date.
  bool get clientIsStale => _clientIsStale || _waitingApps.isNotEmpty;
  bool _clientIsStale = false;

  /// Offers [fix] to the app. Always call [end] afterwards.
  static Future<WorkerLocationTurn> begin(
    LocationUpdate fix, {
    Duration timeout = const Duration(seconds: 2),
  }) async {
    final port = ReceivePort();
    final turn = WorkerLocationTurn._(port);
    port.listen((app) => turn._waitingApps.add(app as SendPort));
    _register(port.sendPort, _workerPortName);

    final state = await _offerToApp(fix, timeout);
    turn._shouldSend = state != _AppState.running;
    turn._clientIsStale = state != _AppState.never;
    return turn;
  }

  /// Lets a waiting app start. Drop a stale client before calling this.
  void end() {
    if (IsolateNameServer.lookupPortByName(_workerPortName) == _port.sendPort) {
      IsolateNameServer.removePortNameMapping(_workerPortName);
    }
    for (final app in _waitingApps) {
      app.send(null);
    }
    _port.close();
  }

  static Future<_AppState> _offerToApp(
      LocationUpdate fix, Duration timeout) async {
    final app = IsolateNameServer.lookupPortByName(_appPortName);
    if (app == null) return _AppState.never;

    final reply = ReceivePort();
    try {
      app.send({'fix': fix.toMap(), 'reply': reply.sendPort});
      final owned = await reply.first.timeout(timeout) as bool;
      return owned ? _AppState.running : _AppState.gone;
    } on TimeoutException {
      // A port outlives its isolate, so silence means closed or just busy.
      if (await _appIsAlive(timeout)) return _AppState.running;
      if (IsolateNameServer.lookupPortByName(_appPortName) == app) {
        IsolateNameServer.removePortNameMapping(_appPortName);
        IsolateNameServer.removePortNameMapping(_appControlPortName);
      }
      return _AppState.gone;
    } finally {
      reply.close();
    }
  }

  /// The VM answers this ping itself, even while the isolate is busy.
  static Future<bool> _appIsAlive(Duration timeout) async {
    final control = IsolateNameServer.lookupPortByName(_appControlPortName);
    if (control == null) return false;
    final pong = ReceivePort();
    try {
      Isolate(control).ping(pong.sendPort,
          response: true, priority: Isolate.immediate);
      await pong.first.timeout(timeout);
      return true;
    } on TimeoutException {
      return false;
    } finally {
      pong.close();
    }
  }
}
