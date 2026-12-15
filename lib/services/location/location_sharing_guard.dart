import 'dart:convert';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:matrix/matrix.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../utilities/lat_lng_validation.dart';
import '../linked_agent_service.dart';
import '../user_service.dart';
import 'agent_encryption.dart';
import 'location_update.dart';

/// Final privacy check used by every location sender, including headless work.
/// Departure evidence survives the native worker's 30-second idle shutdown.
class LocationSharingGuard {
  LocationSharingGuard({
    DateTime Function()? now,
    Future<SharedPreferences> Function()? preferences,
  })  : _now = now ?? DateTime.now,
        _preferences = preferences ?? SharedPreferences.getInstance;

  static final instance = LocationSharingGuard();
  static const _settingsKey = 'home_pause_settings_v1';
  static const _barrierKey = 'home_pause_barrier_v1';
  static const _evidenceKey = 'home_pause_departure_v1';
  // Native Balanced/Light updates can be 15/30 minutes apart. Each new fix
  // must still be <=2 minutes old; this limit only joins sparse observations.
  static const _evidenceLifetime = Duration(minutes: 45);

  final DateTime Function() _now;
  final Future<SharedPreferences> Function() _preferences;
  void Function(bool)? onHomePauseChanged;
  Future<void> _pending = Future.value();
  int _entryGeneration = 0;
  bool _revocationPending = false;

  bool _enabled = false;
  bool _paused = false;
  bool _incognito = false;
  String? _settings;
  double? _latitude;
  double? _longitude;
  double? _radius;

  bool get pausedAtHome => _enabled && _paused;

  Future<T> _serial<T>(Future<T> Function() action) {
    final next = _pending.then((_) => action());
    _pending = next.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return next;
  }

  Future<void> refresh() => _serial(() async {
        await _readSettings();
      });

  Future<SharedPreferences> _readSettings() async {
    final prefs = await _preferences();
    // Headless and UI isolates have separate SharedPreferences caches.
    await prefs.reload();
    _incognito = prefs.getBool('incognito_mode') ?? false;
    final enabled = prefs.getBool('auto_pause_at_home_enabled') ?? false;
    final raw = prefs.getString('home_location');
    final radius = prefs.getDouble('home_radius') ?? 25;
    final settings = _settingsFingerprint(prefs);
    if (_revocationPending) await _revoke(prefs);
    if (_settings != settings) {
      _settings = settings;
      _enabled = enabled;
      final parts = raw?.split(',');
      _latitude = parts?.length == 2 ? double.tryParse(parts![0]) : null;
      _longitude = parts?.length == 2 ? double.tryParse(parts![1]) : null;
      _radius = radius.isFinite && radius > 0 ? math.max(50, radius) : null;
      // No native ENTER is needed to pause after enabling or changing home.
      _setPaused(enabled);
    }
    if (prefs.getString(_settingsKey) != settings) {
      // A separate token prevents a late outside writer from restoring old
      // evidence after another isolate pauses or changes privacy settings.
      await _revoke(prefs);
      if (!await prefs.setString(_settingsKey, settings)) {
        throw StateError('Could not save home sharing settings');
      }
    }
    return prefs;
  }

  void _setPaused(bool value) {
    _paused = value;
    onHomePauseChanged?.call(pausedAtHome);
  }

  Future<void> _revoke(SharedPreferences prefs) async {
    _revocationPending = true;
    _setPaused(_enabled);
    final random = math.Random.secure();
    final token = List.generate(4, (_) => random.nextInt(1 << 32)).join('-');
    if (!await prefs.setString(_barrierKey, token)) {
      throw StateError('Could not save home pause');
    }
    _revocationPending = false;
  }

  /// ENTER pauses immediately and revokes persisted departure evidence.
  /// EXIT alone never resumes sharing: indoor errors can trigger a false exit.
  Future<void> onHomeEntry() {
    _entryGeneration++;
    _setPaused(true);
    return _serial(() async {
      final prefs = await _readSettings();
      if (_enabled) await _revoke(prefs);
    });
  }

  /// Queued payloads cannot create departure evidence or refresh its age.
  Future<bool> allows(LocationUpdate fix, {bool observe = true}) {
    final generation = _entryGeneration;
    return _serial(() async {
      try {
        if (generation != _entryGeneration) return false;
        return await _allows(fix, observe: observe, generation: generation);
      } catch (_) {
        // Storage errors must not turn a privacy setting into permission.
        _setPaused(_enabled);
        return false;
      }
    });
  }

  Future<bool> _allows(
    LocationUpdate fix, {
    required bool observe,
    required int generation,
  }) async {
    final prefs = await _readSettings();
    if (_incognito) return false;
    if (!_valid(fix)) {
      if (_enabled && observe) await _revoke(prefs);
      return false;
    }
    if (!_enabled) {
      return _settingsAreCurrent(prefs,
          settings: _settings,
          barrier: prefs.getString(_barrierKey),
          generation: generation);
    }
    if (fix.accuracy > 100) {
      if (observe) await _revoke(prefs);
      return false;
    }
    if (_latitude == null ||
        _longitude == null ||
        _radius == null ||
        !isFiniteLatLng(_latitude!, _longitude!)) {
      return false;
    }

    if (observe) {
      final age = _now().difference(fix.timestamp);
      if (age.isNegative || age > const Duration(minutes: 2)) return false;
    }
    final safelyOutside =
        _distance(fix.latitude, fix.longitude) - fix.accuracy > _radius! + 50;
    if (!safelyOutside) {
      if (observe) await _revoke(prefs);
      return false;
    }

    final barrier = prefs.getString(_barrierKey);
    final settings = _settings;
    final evidence = _readEvidence(prefs, barrier);
    var confirmed = evidence?.confirmed ?? false;
    if (observe && (evidence == null || fix.timestamp.isAfter(evidence.last))) {
      final first = evidence?.first ?? fix.timestamp;
      confirmed = confirmed ||
          fix.timestamp.difference(first) >= const Duration(seconds: 30);
      final saved = jsonEncode({
        'settings': settings,
        'barrier': barrier,
        'first': first.millisecondsSinceEpoch,
        'last': fix.timestamp.millisecondsSinceEpoch,
        'confirmed': confirmed,
      });
      if (!await prefs.setString(_evidenceKey, saved)) return false;
    }

    // An ENTER or settings change can arrive while the evidence write waits.
    // Recheck the independent token: a stale writer may replace evidence,
    // but can never replace the token that makes that evidence invalid.
    final unchanged = await _settingsAreCurrent(prefs,
        settings: settings, barrier: barrier, generation: generation);
    _setPaused(!confirmed || !unchanged);
    return confirmed && unchanged;
  }

  String _settingsFingerprint(SharedPreferences prefs) => sha256
      .convert(utf8.encode(
        '${prefs.getBool('auto_pause_at_home_enabled') ?? false}|'
        '${prefs.getString('home_location')}|'
        '${prefs.getDouble('home_radius') ?? 25}|'
        '${prefs.getBool('incognito_mode') ?? false}',
      ))
      .toString();

  Future<bool> _settingsAreCurrent(
    SharedPreferences prefs, {
    required String? settings,
    required String? barrier,
    required int generation,
  }) async {
    await prefs.reload();
    return prefs.getString(_barrierKey) == barrier &&
        prefs.getString(_settingsKey) == settings &&
        _settingsFingerprint(prefs) == settings &&
        generation == _entryGeneration &&
        !_revocationPending;
  }

  _DepartureEvidence? _readEvidence(SharedPreferences prefs, String? barrier) {
    try {
      final raw = prefs.getString(_evidenceKey);
      if (raw == null || barrier == null) return null;
      final data = jsonDecode(raw) as Map<String, dynamic>;
      if (data['settings'] != _settings || data['barrier'] != barrier) {
        return null;
      }
      final first = DateTime.fromMillisecondsSinceEpoch(data['first'] as int);
      final last = DateTime.fromMillisecondsSinceEpoch(data['last'] as int);
      final confirmed = data['confirmed'] as bool;
      final age = _now().difference(last);
      if (age.isNegative || age > _evidenceLifetime || first.isAfter(last)) {
        return null;
      }
      if (confirmed && last.difference(first) < const Duration(seconds: 30)) {
        return null;
      }
      if (!confirmed && _now().difference(first) > _evidenceLifetime) {
        return null;
      }
      return _DepartureEvidence(first, last, confirmed);
    } catch (_) {
      return null;
    }
  }

  bool _valid(LocationUpdate fix) =>
      isFiniteLatLng(fix.latitude, fix.longitude) &&
      fix.accuracy.isFinite &&
      fix.accuracy >= 0;

  double _distance(double latitude, double longitude) {
    const radians = math.pi / 180;
    final dLat = (latitude - _latitude!) * radians;
    final dLng = (longitude - _longitude!) * radians;
    final a = math.pow(math.sin(dLat / 2), 2) +
        math.cos(latitude * radians) *
            math.cos(_latitude! * radians) *
            math.pow(math.sin(dLng / 2), 2);
    return 6371000 * 2 * math.asin(math.sqrt(a.clamp(0, 1)));
  }
}

class _DepartureEvidence {
  const _DepartureEvidence(this.first, this.last, this.confirmed);
  final DateTime first;
  final DateTime last;
  final bool confirmed;
}

/// Final check shared by foreground, headless, requested and queued sends.
Future<bool> canSendLocationToRoom(
    Room room, UserService users, LinkedAgentService agents,
    {bool paused = false, Future<bool> Function()? canShareLocation}) async {
  // Matrix keeps custom state and lazy-loaded members in its database.
  await room.postLoad();
  final members = (await room.requestParticipants())
      .where((p) => p.membership == Membership.join)
      .toList();
  final prefs = await SharedPreferences.getInstance();
  await prefs.reload();
  if (paused ||
      prefs.getBool('incognito_mode') == true ||
      (canShareLocation == null && prefs.getBool('paused_at_home') == true) ||
      room.membership != Membership.join) {
    return false;
  }
  if (!members.any((p) => p.id == room.client.userID)) return false;
  bool allowed;
  if (isAgentRoom(room)) {
    allowed = await agents.canShare(room);
  } else if (room.name.startsWith('Grid:Direct:') && members.length == 2) {
    allowed = await users.isInSharingWindow(
        members.firstWhere((p) => p.id != room.client.userID).id);
  } else if (room.name.startsWith('Grid:Group:') && members.length >= 2) {
    final expiration =
        int.tryParse(room.name.split(':').elementAtOrNull(2) ?? '');
    if (expiration != null &&
        expiration != 0 &&
        expiration < DateTime.now().millisecondsSinceEpoch ~/ 1000) {
      return false;
    }
    allowed = await users.isGroupInSharingWindow(room.id);
  } else {
    return false;
  }
  // Re-evaluate the fix after network work. The persisted UI pause can be
  // stale in a headless worker; the guard checks current departure evidence.
  return allowed && (canShareLocation == null || await canShareLocation());
}

/// Room.sendEvent queues/retries internally. An agent location must instead
/// retry through our consent guard, including after potentially slow key setup.
Future<String?> sendLocationWithPolicy(Room room, UserService users,
    LinkedAgentService agents, Map<String, dynamic> content,
    {bool Function()? isPaused,
    Future<bool> Function()? canShareLocation}) async {
  if (!await canSendLocationToRoom(room, users, agents,
      paused: isPaused?.call() ?? false, canShareLocation: canShareLocation)) {
    return null;
  }
  if (!isAgentRoom(room)) return room.sendEvent(content);
  final encryption = room.client.encryption;
  if (!room.client.encryptionEnabled || encryption == null) return null;
  final agentUserId =
      room.getState(agentRoomEvent)!.content['agent_user_id'] as String;
  // A newly linked agent may not be in the SDK's cached device list yet.
  var devices = room.client.userDeviceKeys[agentUserId];
  if (devices == null || devices.outdated || devices.deviceKeys.isEmpty) {
    await room.client.updateUserDeviceKeys(additionalUsers: {agentUserId});
    devices = room.client.userDeviceKeys[agentUserId];
  }
  if (devices == null ||
      devices.outdated ||
      !devices.deviceKeys.values
          .any((key) => key.isValid && key.encryptToDevice)) {
    throw StateError(
        'Agent encryption keys are not ready. Keep its receiver running and try again.');
  }
  await repairAgentOlmSessions(encryption, room.id, devices.deviceKeys.values);
  if (!await canSendLocationToRoom(room, users, agents,
      paused: isPaused?.call() ?? false, canShareLocation: canShareLocation)) {
    return null;
  }
  final encrypted = await encryption.encryptGroupMessagePayload(
      room.id, agentLocationPayload(content),
      type: EventTypes.Message);
  if (!encrypted.containsKey('ciphertext')) {
    throw StateError('Agent location encryption is not ready.');
  }
  if (!await canSendLocationToRoom(room, users, agents,
      paused: isPaused?.call() ?? false, canShareLocation: canShareLocation)) {
    return null;
  }
  return room.client.sendMessage(room.id, EventTypes.Encrypted,
      room.client.generateUniqueTransactionId(), {
    ...encrypted,
    agentRoomEvent: room.getState(agentRoomEvent)!.content['id'],
  });
}
