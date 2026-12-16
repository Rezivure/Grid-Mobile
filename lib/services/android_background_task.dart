import 'dart:ui' show DartPluginRegistrant;
import 'location/location_update.dart';
import 'linked_agent_service.dart';
import 'matrix_http_client.dart';
import 'location/location_sender_owner.dart';
import 'location/location_sharing_guard.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/widgets.dart' show WidgetsFlutterBinding;
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_vodozemac/flutter_vodozemac.dart' as vod;
import 'package:matrix/matrix.dart';
import 'package:grid_frontend/services/debug_log_service.dart';
import 'package:grid_frontend/services/database_service.dart';
import 'package:grid_frontend/services/backwards_compatibility_service.dart';
import 'package:grid_frontend/repositories/location_repository.dart';
import 'package:grid_frontend/repositories/user_repository.dart';
import 'package:grid_frontend/repositories/room_repository.dart';
import 'package:grid_frontend/repositories/sharing_preferences_repository.dart';
import 'package:grid_frontend/repositories/user_keys_repository.dart';
import 'package:grid_frontend/services/user_service.dart';
import 'package:grid_frontend/services/vod_init_error.dart';

// Static cache to reuse Matrix client across headless task invocations
// This prevents expensive reinitialization on every location update
Client? _cachedClient;
DatabaseService? _cachedDatabaseService;
DatabaseApi? _cachedDatabase;
bool _vodInitialized = false;

// Single-flight chain so concurrent headless ticks share one init / send path.
Future<void> _processChain = Future.value();

// Channel the native HeadlessCallbackDispatcher (libre_location) uses to talk
// to this isolate. Name MUST match Kotlin's CHANNEL_NAME exactly.
const MethodChannel _headlessChannel = MethodChannel('libre_location/headless');

/// Headless isolate entry point. Invoked by libre_location's native
/// HeadlessCallbackDispatcher when the app process has been terminated
/// (swiped away / after reboot) but the foreground service keeps producing
/// location fixes.
///
/// The native side spins up a fresh FlutterEngine, runs this callback, then
/// WAITS for us to invoke `initialized` on [_headlessChannel] before it will
/// dispatch any `onLocationUpdate` / `onHeartbeat` calls. If we never complete
/// that handshake, native times out after 5s and drops every fix — which is
/// exactly why Android background sharing silently died. This wires the channel
/// and completes the handshake so fixes flow into the E2EE Matrix send path.
@pragma('vm:entry-point')
void headlessDispatcher() {
  // A headless engine has no widgets tree, but binding + plugin registration
  // are required so platform channels and plugins work in this isolate.
  WidgetsFlutterBinding.ensureInitialized();
  DartPluginRegistrant.ensureInitialized();

  print('[LibreLocation HeadlessDispatcher]: isolate started, wiring channel');

  // Route native callbacks BEFORE signalling ready, so a fix that arrives the
  // instant native sees `initialized` has a handler waiting.
  _headlessChannel.setMethodCallHandler((call) async {
    try {
      switch (call.method) {
        case 'onLocationUpdate':
          // Flat position map — matches onHeadlessLocation's expected shape.
          final data = Map<String, dynamic>.from(call.arguments as Map);
          await onHeadlessLocation(data);
          break;
        case 'onHeartbeat':
          // Heartbeat nests the fix under 'position' and omits isMoving.
          final raw = Map<String, dynamic>.from(call.arguments as Map);
          final pos = raw['position'];
          if (pos is Map) {
            await onHeadlessLocation(Map<String, dynamic>.from(pos));
          }
          break;
        default:
          break;
      }
    } catch (e) {
      print('[LibreLocation HeadlessDispatcher] handler error: $e');
    }
    return null;
  });

  // Complete the handshake — native holds all dispatches until this fires.
  _headlessChannel.invokeMethod('initialized');
}

@pragma('vm:entry-point')
Future<void> onHeadlessLocation(Map<String, dynamic> data) async {
  print('[LibreLocation HeadlessTask]: $data');
  
  // Parse the location data from libre_location
  final double? latitude = data['latitude']?.toDouble();
  final double? longitude = data['longitude']?.toDouble();
  final double? accuracy = data['accuracy']?.toDouble();
  final double? speed = data['speed']?.toDouble();
  final double? heading = data['heading']?.toDouble();
  final int? timestamp = data['timestamp']?.toInt();
  final bool? isMoving = data['isMoving'] as bool?;

  // Battery arrives either nested ('battery': {level 0-1, charging}) or as
  // top-level native keys ('batteryLevel' 0-100 int, 'isCharging').
  double? batteryLevel;
  bool? isCharging;
  final battery = data['battery'];
  if (battery is Map) {
    batteryLevel = (battery['level'] as num?)?.toDouble();
    isCharging = battery['charging'] as bool?;
  } else if (data['batteryLevel'] != null) {
    batteryLevel = (data['batteryLevel'] as num).toDouble() / 100.0;
    isCharging = data['isCharging'] as bool?;
  }

  if (latitude != null && longitude != null) {
    DebugLogService.instance.log('bg_headless_fire', {
      'lat': latitude,
      'lng': longitude,
      'accuracy': accuracy,
      'isMoving': isMoving,
      'source': 'headless_isolate',
    });
    await processBackgroundLocation(
      latitude,
      longitude,
      accuracy ?? 0.0,
      DateTime.fromMillisecondsSinceEpoch(timestamp ?? DateTime.now().millisecondsSinceEpoch),
      isMoving ?? false,
      speed: speed,
      heading: heading,
      batteryLevel: batteryLevel,
      isCharging: isCharging,
    );
  } else {
    print('[HeadlessTask] ⚠️  Invalid location data received');
  }
}

Future<void> processBackgroundLocation(
  double latitude,
  double longitude,
  double accuracy,
  DateTime timestamp,
  bool isMoving, {
  double? speed,
  double? heading,
  double? batteryLevel,
  bool? isCharging,
}) {
  // Serialize concurrent ticks so they share one init and cannot double vod.init().
  final run = _processChain.then(
    (_) => _processBackgroundLocationBody(
      latitude,
      longitude,
      accuracy,
      timestamp,
      isMoving,
      speed: speed,
      heading: heading,
      batteryLevel: batteryLevel,
      isCharging: isCharging,
    ),
  );
  _processChain = run.catchError((_) {});
  return run;
}

Future<void> _ensureVodInitialized() async {
  if (_vodInitialized) return;
  try {
    await vod.init();
    _vodInitialized = true;
  } catch (e) {
    // Only the bridge's duplicate-init error means a previous init succeeded.
    // Version mismatches mention flutter_rust_bridge in a docs URL and must
    // propagate so later ticks retry instead of skipping a failed init.
    if (isDuplicateVodInitError(e)) {
      print('[HeadlessTask] vod.init already done: $e');
      _vodInitialized = true;
      return;
    }
    rethrow;
  }
}

Future<void> _processBackgroundLocationBody(
  double latitude,
  double longitude,
  double accuracy,
  DateTime timestamp,
  bool isMoving, {
  double? speed,
  double? heading,
  double? batteryLevel,
  bool? isCharging,
}) async {
  final location = LocationUpdate(
    latitude: latitude,
    longitude: longitude,
    accuracy: accuracy,
    timestamp: timestamp,
    isMoving: isMoving,
    speed: speed ?? 0,
    heading: heading ?? 0,
    altitude: 0,
    batteryLevel: batteryLevel,
    isCharging: isCharging,
  );
  final turn = await WorkerLocationTurn.begin(location);
  try {
    if (turn.clientIsStale) await _closeClient();
    if (!turn.shouldSend) {
      print('[HeadlessTask] App is running; it will send this fix');
      return;
    }
    await _sendLocation(location, turn);
    // The app may have started meanwhile. Finish with the client before it
    // opens its own.
    if (turn.clientIsStale) await _closeClient();
  } finally {
    turn.end();
  }
}

Future<void> _closeClient() async {
  final client = _cachedClient;
  _cachedClient = null;
  _cachedDatabase = null;
  _cachedDatabaseService = null;
  try {
    // sqflite shares one connection per file across the whole process, so
    // closing the database here would close it for the app too.
    await client?.dispose(closeDatabase: false);
  } catch (e) {
    print('[HeadlessTask] Could not close Matrix client: $e');
  }
}

Future<void> _sendLocation(LocationUpdate location, WorkerLocationTurn turn) async {
  var initFailed = false;
  try {
    // Check before opening Matrix or its database. This also protects a
    // headless cold start at home when no platform geofence event fires.
    if (!await LocationSharingGuard.instance.allows(location)) return;
    // Reuse cached instances if available
    if (_cachedClient == null) {
      print('[HeadlessTask] 🔄 Initializing Matrix client (first run)');
      initFailed = true;

      await _ensureVodInitialized();

      _cachedDatabaseService = DatabaseService();
      await _cachedDatabaseService!.initDatabase();

      _cachedDatabase = await BackwardsCompatibilityService.createMatrixDatabase();
      _cachedClient = Client(
        'Grid App',
        database: _cachedDatabase!,
        httpClient: MatrixHttpClient(),
        importantStateEvents: {agentRoomEvent},
        nativeImplementations: NativeImplementationsIsolate(
          compute,
          vodozemacInit: () => _ensureVodInitialized(),
        ),
        shareKeysWith: ShareKeysWith.all,
      );
      await _cachedClient!.init();
      _cachedClient!.backgroundSync = false;

      if (!_cachedClient!.encryptionEnabled) {
        DebugLogService.instance.log('error', {
          'message': 'Headless client init failed',
        });
        _cachedClient = null;
        _cachedDatabase = null;
        _cachedDatabaseService = null;
        return;
      }

      initFailed = false;
      print('[HeadlessTask] ✓ Matrix client initialized and cached (encryption on)');
    } else {
      print('[HeadlessTask] ⚡ Reusing cached Matrix client (fast path)');
    }

    // Initialize repositories (these are lightweight, not cached)
    final locationRepository = LocationRepository(_cachedDatabaseService!);
    final sharingPreferencesRepository = SharingPreferencesRepository(_cachedDatabaseService!);

    // Initialize services
    final userService = UserService(
      _cachedClient!,
      locationRepository,
      sharingPreferencesRepository,
    );

    final agents = LinkedAgentService(_cachedClient!);
    // Process rooms and send updates
    List<Room> rooms = _cachedClient!.rooms;
    print("Grid: Found ${rooms.length} total rooms to process");

    final currentTimestamp = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    for (Room room in rooms) {
      if (!turn.shouldSend) break;
      try {
        print("Grid: Processing room ${room.name} (${room.id})");

        if (!_shouldProcessRoom(room, currentTimestamp)) continue;

        var joinedMembers = (await room.requestParticipants())
            .where((member) => member.membership == Membership.join)
            .toList();

        print("Grid: Room has ${joinedMembers.length} joined members");

        if (!joinedMembers.any((member) => member.id == _cachedClient?.userID)) {
          print("Grid: Skipping room ${room.id} - I am not a joined member");
          continue;
        }

        if (joinedMembers.length > 1) {
          if (!isAgentRoom(room) && !await _checkSharingWindow(room, joinedMembers, _cachedClient!, userService)) continue;

          if (!turn.shouldSend) break;
          await _sendLocationUpdate(
            room,
            location.latitude,
            location.longitude,
            location.accuracy,
            location: location,
            agents: agents,
            users: userService,
            capturedAt: location.timestamp,
            speed: location.speed,
            heading: location.heading,
            batteryLevel: location.batteryLevel,
            isCharging: location.isCharging,
          );
        } else {
          print("Grid: Skipping room ${room.id} - insufficient members");
        }
      } catch (e) {
        print('Error processing room ${room.name}: $e');
        continue;
      }
    }

    agents.dispose();
    // Note: We DON'T dispose the client here since we're caching it for reuse!
    // Headless stays send-only. client.sync() without `since` is a full
    // initial sync that does not advance client state, and peers already
    // receive the room key as to-device messages during sendEvent.
    print('[HeadlessTask] ✓ Location processing complete');
  } catch (e) {
    print('[Background Task Error]: $e');

    // Only clear cache on init/corruption failures. Send/sync errors must leave
    // a usable client in place for the next tick.
    if (initFailed || _cachedClient == null || !_cachedClient!.encryptionEnabled) {
      print('[HeadlessTask] ⚠️  Init/corruption error, clearing cache for next run');
      _cachedClient = null;
      _cachedDatabase = null;
      _cachedDatabaseService = null;
    } else {
      print('[HeadlessTask] ⚠️  Send/sync error; keeping cached client');
    }
  }
}

bool _shouldProcessRoom(Room room, int currentTimestamp) {
  if (!room.name.startsWith('Grid:')) {
    print("Grid: Skipping non-Grid room: ${room.name}");
    return false;
  }

  if (room.name.startsWith('Grid:Group:')) {
    final parts = room.name.split(':');
    if (parts.length < 3) return false;

    final expirationStr = parts[2];
    final expirationTimestamp = int.tryParse(expirationStr);

    print("Grid: Group room expiration: $expirationTimestamp, current: $currentTimestamp");

    if (expirationTimestamp != null &&
        expirationTimestamp != 0 &&
        expirationTimestamp < currentTimestamp) {
      print("Grid: Skipping expired group room");
      return false;
    }
  } else if (!room.name.startsWith('Grid:Direct:')) {
    print("Grid: Skipping unknown Grid room type: ${room.name}");
    return false;
  }

  return true;
}

Future<bool> _checkSharingWindow(Room room, List<User> joinedMembers, Client client, UserService userService) async {
  if (joinedMembers.length == 2 && room.name.startsWith('Grid:Direct:')) {
    var otherUsers = joinedMembers.where((member) => member.id != client.userID);
    var otherUser = otherUsers.first.id;

    final isSharing = await userService.isInSharingWindow(otherUser);
    if (!isSharing) {
      print("Grid: Skipping direct room ${room.id} - not in sharing window with $otherUser");
      return false;
    }
    print("In sharing window");
  }

  if (joinedMembers.length >= 2 && room.name.startsWith('Grid:Group:')) {
    final isSharing = await userService.isGroupInSharingWindow(room.id);
    if (!isSharing) {
      print("Grid: Skipping group room ${room.id} - not in sharing window");
      return false;
    }
    print("In sharing window");
  }

  return true;
}

Future<bool> _sendLocationUpdate(
  Room room,
  double latitude,
  double longitude,
  double accuracy, {
  required LocationUpdate location,
  required LinkedAgentService agents,
  required UserService users,
  required DateTime capturedAt,
  double? speed,
  double? heading,
  double? batteryLevel,
  bool? isCharging,
}) async {
  // Filter out low-accuracy locations to save battery and improve quality
  if (accuracy > 100) {
    print("Grid: ⚠️  Skipping low-accuracy location for ${room.name}: ${accuracy.toStringAsFixed(1)}m error");
    return false;
  }

  // gridv 2 payload so background updates carry battery/speed too.
  final eventContent = <String, dynamic>{
    'msgtype': 'm.location',
    'body': 'Current location',
    'geo_uri': 'geo:$latitude,$longitude',
    'description': 'Current location',
    'timestamp': DateTime.now().toUtc().toIso8601String(),
    'captured_at': capturedAt.toUtc().toIso8601String(),
    'gridv': 2,
    'accuracy': accuracy,
    if (speed != null) 'speed': speed,
    if (heading != null) 'heading': heading,
  };
  if (batteryLevel != null) {
    eventContent['battery'] = <String, dynamic>{
      'level': batteryLevel,
      if (isCharging != null) 'charging': isCharging,
    };
  }

  if (room.encrypted && room.client.encryptionEnabled != true) {
    DebugLogService.instance.log('error', {
      'message': 'Skipped send to ${room.id}',
    });
    return false;
  }

  if (!await LocationSharingGuard.instance.allows(location)) return false;
  final content = isAgentRoom(room) ? agentLocationPayload(eventContent) : eventContent;
  final eventId = await sendLocationWithPolicy(room, users, agents, content,
      canShareLocation: () => LocationSharingGuard.instance.allows(location));
  if (eventId == null) return false;
  final agentId = room.getState(agentRoomEvent)?.content['id'];
  if (agentId is String) {
    try {
      await agents.recordSent(agentId, content, eventId);
    } catch (_) {
      Logs().w('Could not save the last background agent update.');
    }
  }
  DebugLogService.instance.log('bg_location_sent', {
    'roomId': room.id,
    'encrypted': room.encrypted,
    'accuracy': accuracy,
    'battery': batteryLevel,
    'source': 'headless_isolate',
  });
  print("Grid: Location event sent to room ${room.id} / ${room.name} (accuracy: ${accuracy.toStringAsFixed(1)}m)");
  return true;
}
