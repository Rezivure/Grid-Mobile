import 'dart:math' as math;

import 'package:shared_preferences/shared_preferences.dart';

import '../../utilities/lat_lng_validation.dart';
import 'location_update.dart';

/// Final privacy check used by every location sender, including headless work.
/// Each isolate starts paused until it can confirm that the device is away.
class LocationSharingGuard {
  LocationSharingGuard({DateTime Function()? now}) : _now = now ?? DateTime.now;

  static final instance = LocationSharingGuard();
  final DateTime Function() _now;
  void Function(bool)? onHomePauseChanged;

  bool _enabled = false;
  bool _paused = false;
  bool _incognito = false;
  String? _settings;
  double? _latitude;
  double? _longitude;
  double? _radius;
  DateTime? _lastObservation;
  DateTime? _outsideSince;

  bool get pausedAtHome => _enabled && _paused;

  Future<void> refresh() async {
    final prefs = await SharedPreferences.getInstance();
    // Headless and UI isolates have separate SharedPreferences caches.
    await prefs.reload();
    _incognito = prefs.getBool('incognito_mode') ?? false;
    final enabled = prefs.getBool('auto_pause_at_home_enabled') ?? false;
    final raw = prefs.getString('home_location');
    final radius = prefs.getDouble('home_radius') ?? 25;
    final settings = '$enabled|$raw|$radius';
    if (_settings == settings) return;
    _settings = settings;
    _enabled = enabled;
    final parts = raw?.split(',');
    _latitude = parts?.length == 2 ? double.tryParse(parts![0]) : null;
    _longitude = parts?.length == 2 ? double.tryParse(parts![1]) : null;
    _radius = radius.isFinite && radius > 0 ? math.max(50, radius) : null;
    _lastObservation = null;
    _outsideSince = null;
    // Enabling at home must not wait for a native ENTER event. Missing or
    // invalid saved coordinates also fail closed until settings are repaired.
    _setPaused(enabled);
  }

  void _setPaused(bool value) {
    _paused = value;
    onHomePauseChanged?.call(pausedAtHome);
  }

  /// ENTER is useful evidence to pause. EXIT alone never resumes sharing:
  /// indoor GPS errors can emit an exit while the device remains at home.
  void onHomeEntry() {
    if (!_enabled) return;
    _outsideSince = null;
    _setPaused(true);
  }

  /// [observe] is false for queued payloads: old locations must not decide
  /// whether the device is currently at home or count as an exit confirmation.
  Future<bool> allows(LocationUpdate fix, {bool observe = true}) async {
    try {
      await refresh();
    } catch (_) {
      // A storage error must not turn a privacy setting into permission.
      return false;
    }
    if (_incognito) return false;
    if (!_valid(fix)) {
      if (_enabled && observe) {
        _outsideSince = null;
        _setPaused(true);
      }
      return false;
    }
    if (!_enabled) return true;
    if (fix.accuracy > 100) {
      if (observe) {
        _outsideSince = null;
        _setPaused(true);
      }
      return false;
    }
    if (_latitude == null ||
        _longitude == null ||
        _radius == null ||
        !isFiniteLatLng(_latitude!, _longitude!)) {
      return false;
    }

    final distance = _distance(fix.latitude, fix.longitude);
    final safelyOutside = distance - fix.accuracy > _radius! + 50;
    if (observe) {
      final age = _now().difference(fix.timestamp);
      if (age.isNegative || age > const Duration(minutes: 2)) return false;
      if (_lastObservation == null ||
          fix.timestamp.isAfter(_lastObservation!)) {
        _lastObservation = fix.timestamp;
        if (!safelyOutside) {
          _outsideSince = null;
          _setPaused(true);
        } else if (_paused) {
          final first = _outsideSince;
          if (first == null ||
              fix.timestamp.difference(first) > const Duration(minutes: 10)) {
            _outsideSince = fix.timestamp;
          } else if (fix.timestamp.difference(first) >=
              const Duration(seconds: 30)) {
            _setPaused(false);
          }
        }
      }
    }
    // Also inspect the payload itself: a location queued at home must never
    // be replayed after the user leaves, even when the current state is away.
    return !_paused && safelyOutside;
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
