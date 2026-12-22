import 'dart:async';
import 'dart:io' show Platform;
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:libre_location/libre_location.dart' as libre;
import 'package:shared_preferences/shared_preferences.dart';
import 'location_service.dart';
import 'location_update.dart';
import 'location_service_config.dart';
import 'package:grid_frontend/services/debug_log_service.dart';
import 'package:grid_frontend/l10n/l10n.dart';

/// Implementation of LocationService using the libre_location plugin.
///
/// Uses the preset-based API (`LibreLocation.start(preset:, config:)`) so the
/// plugin's AutoAdapter handles iOS foreground/background lifecycle transitions
/// and activity-based adaptation automatically.
class LibreLocationService implements LocationService {
  final StreamController<LocationUpdate> _locationStreamController = StreamController.broadcast();
  final StreamController<bool> _motionChangeStreamController = StreamController.broadcast();

  StreamSubscription<libre.Position>? _positionSubscription;
  StreamSubscription<libre.Position>? _motionSubscription;
  StreamSubscription<libre.ActivityEvent>? _activitySubscription;
  StreamSubscription<libre.ProviderEvent>? _providerSubscription;
  StreamSubscription<bool>? _powerSaveSubscription;
  
  bool _isTracking = false;
  LocationServiceConfig _config = const LocationServiceConfig();

  @override
  Stream<LocationUpdate> get locationStream => _locationStreamController.stream;

  @override
  Stream<bool> get motionChangeStream => _motionChangeStreamController.stream;

  @override
  bool get isTracking => _isTracking;

  @override
  Future<void> start() async {
    if (_isTracking) return;

    print("====== STARTING LIBRE LOCATION TRACKING ======");

    try {
      final preset = _presetForMode(_config.mode);
      final locationConfig = _buildStartConfig(_config);

      // Use preset API so AutoAdapter manages iOS background survival
      await libre.LibreLocation.start(preset: preset, config: locationConfig);
      
      DebugLogService.instance.log('lifecycle_start', {
        'preset': preset.toString(),
        'config': {
          'stopOnTerminate': false,
          'startOnBoot': _config.startOnBoot,
          'enableHeadless': _config.enableHeadless,
          'mode': _config.mode.toString(),
        },
      });

      // Listen for location updates
      _positionSubscription = libre.LibreLocation.positionStream.listen((position) {
        final locationUpdate = _mapPositionToLocationUpdate(position);
        _locationStreamController.add(locationUpdate);
        DebugLogService.instance.log('location', {
          'latitude': position.latitude,
          'longitude': position.longitude,
          'accuracy': position.accuracy,
          'speed': position.speed,
          'heading': position.heading,
          'altitude': position.altitude,
          'isMoving': position.isMoving,
          'batteryLevel': position.battery != null ? (position.battery!.level * 100).round() : null,
          'isCharging': position.battery?.isCharging,
          'source': 'stream',
        });
      });

      // Listen for motion changes
      _motionSubscription = libre.LibreLocation.motionChangeStream.listen((position) {
        print(">>> Motion change: isMoving = ${position.isMoving}");
        _motionChangeStreamController.add(position.isMoving);
        
        // Also emit location update on motion change
        final locationUpdate = _mapPositionToLocationUpdate(position);
        _locationStreamController.add(locationUpdate);
        DebugLogService.instance.log('motion_change', {
          'isMoving': position.isMoving,
          'lat': position.latitude,
          'lng': position.longitude,
        });
      });

      // Listen for activity changes (still/walking/driving/cycling)
      _activitySubscription = libre.LibreLocation.onActivityChange.listen((event) {
        DebugLogService.instance.log('activity_change', {
          'activity': event.activity,
          'confidence': event.confidence,
        });
      });

      // Listen for provider changes (GPS on/off, permissions)
      _providerSubscription = libre.LibreLocation.onProviderChange.listen((event) {
        DebugLogService.instance.log('provider_change', {
          'enabled': event.enabled,
          'status': event.status,
          'gps': event.gps,
          'network': event.network,
        });
      });

      // Listen for power save mode changes
      _powerSaveSubscription = libre.LibreLocation.onPowerSaveChange.listen((isPowerSave) {
        DebugLogService.instance.log('power_save_change', {
          'isPowerSaveMode': isPowerSave,
          'message': isPowerSave ? 'LOW POWER MODE ENABLED — may affect tracking' : 'Low power mode disabled',
        });
      });

      // Log battery optimization status on Android (Doze mode kills background tracking)
      if (Platform.isAndroid) {
        try {
          final isOptimized = await libre.LibreLocation.checkBatteryOptimization();
          DebugLogService.instance.log('battery_optimization', {
            'isOptimized': isOptimized,
            'message': isOptimized
                ? 'WARNING: Battery optimization ON — background tracking will be unreliable'
                : 'Battery optimization disabled — background tracking should work',
          });
        } catch (e) {
          // Ignore — not critical
        }
      }

      _isTracking = true;
      print("✓ Location tracking started successfully (preset: $preset)");
    } catch (e) {
      print("✗ Error starting location tracking: $e");
      DebugLogService.instance.log('error', {'message': 'Error starting location: $e'});
      throw e;
    }
  }

  @override
  Future<void> stop() async {
    // Native tracking can outlive this Dart instance. The native stop call is
    // idempotent and must run even before this instance has called start().
    print("====== STOPPING LIBRE LOCATION TRACKING ======");

    try {
      await libre.LibreLocation.stop();
      
      await _positionSubscription?.cancel();
      await _motionSubscription?.cancel();
      await _activitySubscription?.cancel();
      await _providerSubscription?.cancel();
      await _powerSaveSubscription?.cancel();
      _positionSubscription = null;
      _motionSubscription = null;
      _activitySubscription = null;
      _providerSubscription = null;
      _powerSaveSubscription = null;
      
      _isTracking = false;
      DebugLogService.instance.log('lifecycle_stop', {});
      print("✓ Location tracking stopped successfully");
    } catch (e) {
      print("✗ Error stopping location tracking: $e");
      DebugLogService.instance.log('error', {'message': 'Error stopping location: $e'});
      throw e;
    }
  }

  @override
  Future<LocationUpdate> getCurrentPosition() async {
    try {
      print("Manually requesting current position...");
      final position = await libre.LibreLocation.getCurrentPosition(
        accuracy: libre.Accuracy.high,
        // iOS requestLocation can return just one fix while stationary.
        samples: 1,
        timeout: 30,
        maximumAge: 0,
        persist: false,
      ).timeout(const Duration(seconds: 35));
      
      final locationUpdate = _mapPositionToLocationUpdate(position);
      print("Manual location ping completed: ${locationUpdate.latitude}, ${locationUpdate.longitude}");
      DebugLogService.instance.log('location', {
        'latitude': position.latitude,
        'longitude': position.longitude,
        'accuracy': position.accuracy,
        'speed': position.speed,
        'heading': position.heading,
        'altitude': position.altitude,
        'isMoving': position.isMoving,
        'batteryLevel': position.battery != null ? (position.battery!.level * 100).round() : null,
        'isCharging': position.battery?.isCharging,
        'source': 'manual',
      });
      return locationUpdate;
    } catch (e) {
      print("Error getting current position: $e");
      DebugLogService.instance.log('error', {'message': 'Error getting current position: $e'});
      throw e;
    }
  }

  static const String _notificationAskedKey = 'notification_permission_asked';

  /// Android 13+ hides the foreground service notification until the app
  /// holds POST_NOTIFICATIONS, so nothing shows that location sharing is on.
  /// Asked right after location access was granted, until one request has
  /// gone through. A denial counts (Android decides whether to ask again);
  /// a request that failed, for example with NO_ACTIVITY, is retried on the
  /// next start. [isAndroid] and [request] exist for tests.
  @visibleForTesting
  static Future<void> requestNotificationPermissionOnce({
    bool? isAndroid,
    Future<bool> Function()? request,
  }) async {
    if (!(isAndroid ?? Platform.isAndroid)) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool(_notificationAskedKey) ?? false) return;
      await (request ?? libre.LibreLocation.requestNotificationPermission)();
      await prefs.setBool(_notificationAskedKey, true);
    } catch (e) {
      print("Error requesting notification permission: $e");
    }
  }

  /// How long to wait for iOS to answer a While Using to Always upgrade.
  static const Duration permissionUpgradeTimeout = Duration(seconds: 10);

  /// Decides the location permission to track with.
  ///
  /// Always needs no request. On iOS, a request to upgrade While Using to
  /// Always may never be answered: iOS shows that prompt at most once and
  /// reports nothing when it skips it. Tracking must still start, so after
  /// [upgradeTimeout] the current While Using permission is used.
  /// [check], [request] and [isIOS] exist for tests.
  @visibleForTesting
  static Future<libre.LocationPermission> resolvePermission({
    Future<libre.LocationPermission> Function()? check,
    Future<libre.LocationPermission> Function()? request,
    bool? isIOS,
    Duration upgradeTimeout = permissionUpgradeTimeout,
  }) async {
    final checkPermission = check ?? libre.LibreLocation.checkPermission;
    final requestPermission = request ?? libre.LibreLocation.requestPermission;

    final current = await checkPermission();
    if (current == libre.LocationPermission.always) return current;

    if (current == libre.LocationPermission.whileInUse &&
        (isIOS ?? Platform.isIOS)) {
      return requestPermission().timeout(upgradeTimeout, onTimeout: () {
        print("Always permission request was not answered; "
            "continuing with While Using");
        DebugLogService.instance.log('permission_upgrade_timeout', {});
        return current;
      });
    }
    return requestPermission();
  }

  @override
  Future<bool> requestPermission() async {
    try {
      print("Requesting location permissions...");
      final permission = await resolvePermission();
      print("Permission status: $permission");
      
      DebugLogService.instance.log('permission', {'status': permission.toString()});
      switch (permission) {
        case libre.LocationPermission.always:
        case libre.LocationPermission.whileInUse:
          await requestNotificationPermissionOnce();
          return true;
        case libre.LocationPermission.denied:
        case libre.LocationPermission.deniedForever:
          print("✗ ERROR: Location permission denied!");
          return false;
      }
    } catch (e) {
      print("Error requesting permissions: $e");
      DebugLogService.instance.log('error', {'message': 'Error requesting permissions: $e'});
      return false;
    }
  }

  @override
  Future<void> setConfig(LocationServiceConfig config) async {
    _config = config;
    
    if (_isTracking) {
      try {
        final preset = _presetForMode(config.mode);
        await libre.LibreLocation.setPreset(preset);
        DebugLogService.instance.log('config_change', {'preset': preset.toString(), 'mode': config.mode.toString()});
        print("✓ Location preset updated to $preset");
      } catch (e) {
        print("✗ Error updating location preset: $e");
        DebugLogService.instance.log('error', {'message': 'Error updating preset: $e'});
        throw e;
      }
    }
  }

  /// Maps a TrackingMode to the corresponding libre_location preset.
  libre.TrackingPreset _presetForMode(TrackingMode mode) {
    switch (mode) {
      case TrackingMode.batterySaver:
        return libre.TrackingPreset.low;
      case TrackingMode.live:
        return libre.TrackingPreset.high;
      default:
        return libre.TrackingPreset.balanced;
    }
  }

  /// Builds the LocationConfig for `LibreLocation.start()`.
  ///
  /// Only sets platform/notification options — the preset controls all
  /// accuracy, interval, and motion-detection parameters via AutoAdapter.
  libre.LocationConfig _buildStartConfig(LocationServiceConfig config) {
    final l10n = L10n.current;
    return libre.LocationConfig(
      stopOnTerminate: false,
      startOnBoot: config.startOnBoot,
      enableHeadless: config.enableHeadless,
      notification: libre.NotificationConfig(
        title: l10n.mapLocationNotificationTitle,
        text: l10n.mapLocationNotificationText,
        sticky: true,
        priority: libre.NotificationPriority.low,
      ),
      backgroundPermissionRationale: libre.PermissionRationale(
        title: l10n.mapBackgroundRationaleTitle,
        message: l10n.mapBackgroundRationaleMessage,
        positiveAction: l10n.mapBackgroundRationaleAllow,
        negativeAction: l10n.commonCancel,
      ),
      debug: false,
    );
  }

  /// Maps libre_location Position to our platform-agnostic LocationUpdate.
  /// Surfaces battery + charging from `position.battery` so the location
  /// post path can include them in the `m.location` payload.
  LocationUpdate _mapPositionToLocationUpdate(libre.Position position) {
    final battery = position.battery;
    return LocationUpdate(
      latitude: position.latitude,
      longitude: position.longitude,
      accuracy: position.accuracy,
      speed: position.speed,
      heading: position.heading,
      altitude: position.altitude,
      timestamp: position.timestamp,
      isMoving: position.isMoving,
      batteryLevel: battery?.level,
      isCharging: battery?.isCharging,
    );
  }

  void dispose() {
    if (_isTracking) {
      stop();
    }
    _locationStreamController.close();
    _motionChangeStreamController.close();
  }
}
