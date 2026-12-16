import 'dart:async';
import 'dart:math';

import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:matrix/matrix.dart';
import 'package:grid_frontend/utilities/utils.dart' as utils;
import 'package:grid_frontend/services/user_service.dart';
import 'package:matrix/matrix_api_lite/generated/model.dart' as matrix_model;
import 'package:grid_frontend/repositories/user_repository.dart';
import 'package:grid_frontend/repositories/user_keys_repository.dart';
import 'package:grid_frontend/repositories/room_repository.dart';
import 'package:grid_frontend/repositories/location_repository.dart';
import 'package:grid_frontend/repositories/location_history_repository.dart';
import 'package:grid_frontend/repositories/room_location_history_repository.dart';
import 'package:grid_frontend/repositories/sharing_preferences_repository.dart';
import 'package:grid_frontend/repositories/map_icon_repository.dart';
import 'package:grid_frontend/services/database_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'location_manager.dart';
import 'location/location_dispatch.dart';
import 'location/location_update.dart';
import 'linked_agent_service.dart';
import 'location/location_sharing_guard.dart';
import 'package:grid_frontend/models/room.dart' as GridRoom;

class RoomService {
  final LocationSharingGuard sharingGuard;
  late final LinkedAgentService linkedAgents = LinkedAgentService(client);
  final UserService userService;
  final Client client;
  final UserRepository userRepository;
  final UserKeysRepository userKeysRepository;
  final RoomRepository roomRepository;
  final LocationRepository locationRepository;
  final LocationHistoryRepository locationHistoryRepository;
  final RoomLocationHistoryRepository? roomLocationHistoryRepository;
  final SharingPreferencesRepository sharingPreferencesRepository;

  // Tracks recent messages/location updates sent to prevent redundant messages
  final Map<String, Set<String>> _recentlySentMessages = {};
  final int _maxMessageHistory = 50;

  // Distance-based duplicate prevention
  final Map<String, LocationUpdate> _lastSentLocationByRoom = {};

  // Offline queue for failed location sends
  final List<Map<String, dynamic>> _offlineQueue = [];
  static const int _maxOfflineQueueSize = 50;
  // Drop queued locations older than this — stale GPS is misinformation, not delay.
  static const Duration _maxQueueAge = Duration(minutes: 5);

  LocationUpdate? _currentLocation;
  DateTime? _lastUpdateTime;

  LocationUpdate? get currentLocation => _currentLocation;

  /// Activity-aware throttle that decides which raw fixes become Matrix
  /// posts. Settable so existing wiring in `main.dart` (which constructs
  /// `RoomService` before `LocationDispatch`) doesn't need a giant
  /// constructor refactor — bootstrap sets this once at app boot.
  LocationDispatch? locationDispatch;

  StreamSubscription<LocationUpdate>? _locationStreamSub;
  Timer? _agentRetryTimer;
  bool _disposed = false;
  bool get isDisposed => _disposed;

  RoomService(
      this.client,
      this.userService,
      this.userRepository,
      this.userKeysRepository,
      this.roomRepository,
      this.locationRepository,
      this.locationHistoryRepository,
      this.sharingPreferencesRepository,
      LocationManager locationManager, // Inject LocationManager
      {this.roomLocationHistoryRepository, LocationSharingGuard? sharingGuard}
      ) : sharingGuard = sharingGuard ?? LocationSharingGuard.instance {
    unawaited(linkedAgents.retryPendingChanges());
    _agentRetryTimer = Timer.periodic(const Duration(seconds: 60), (_) {
      unawaited(linkedAgents.retryPendingChanges());
    });
    // Subscribe to location updates
    _locationStreamSub = locationManager.locationStream.listen((location) async {
      if (_disposed) return;
      // Always keep `_currentLocation` warm — it's read by callers like
      // `pingNow()` regardless of whether we choose to post this fix.
      _currentLocation = location;
      // Observe fixes even while paused so departure can be confirmed.
      if (!await this.sharingGuard.allows(location) || _disposed) return;
      // Defer to the dispatcher's activity-aware throttle. When unset
      // (very brief window during boot before `main.dart` wires it),
      // fall through to the old "post every fix" behavior so we don't
      // black-hole updates.
      if (locationDispatch == null || locationDispatch!.shouldPost(location)) {
        _handleLocationUpdate(location);
      }
    });
  }

  /// Sends a fix handed over by the Android background worker. These are the
  /// only regular updates while the phone stays in one place, so unlike the
  /// tracker's own fixes they are sent even when the position is unchanged.
  Future<void> sendBackgroundFix(LocationUpdate location) async {
    if (_disposed) return;
    // Every fix goes through the home check first, even an inaccurate one.
    if (!await sharingGuard.allows(location) || _disposed) return;
    if (location.accuracy > 100) return;
    _currentLocation = location;
    if (locationDispatch?.shouldPostBackgroundFix(location) == false) return;
    await updateRooms(location, allowUnchanged: true);
  }

  void dispose() {
    _disposed = true;
    _agentRetryTimer?.cancel();
    _locationStreamSub?.cancel();
    _locationStreamSub = null;
    _locationUpdateTimer?.cancel();
    _locationUpdateTimer = null;
    _pendingLocation = null;
    _recentlySentMessages.clear();
    _lastSentLocationByRoom.clear();
    _offlineQueue.clear();
    linkedAgents.dispose();
  }
  
  void _handleLocationUpdate(LocationUpdate location) {
    // Queue location updates intelligently
    // They will be processed when appropriate
    _queueLocationUpdate(location);
  }
  
  Timer? _locationUpdateTimer;
  LocationUpdate? _pendingLocation;
  
  void _queueLocationUpdate(LocationUpdate location) {
    _pendingLocation = location;

    // Cancel any existing timer
    _locationUpdateTimer?.cancel();

    // Minimal debounce (100ms) to batch rapid GPS updates while staying responsive
    _locationUpdateTimer = Timer(const Duration(milliseconds: 100), () {
      if (_disposed) return;
      if (_pendingLocation != null) {
        updateRooms(_pendingLocation!);
        _pendingLocation = null;
      }
    });
  }


  String getMyHomeserver() {
    return client.homeserver.toString();
  }

  /// One-time pass: rooms created before relaxed rotation landed still run
  /// the megolm defaults (100 msgs / 1 week), so busy location rooms mint a
  /// fresh session every ~100 posts and every member must receive it again —
  /// a recurring source of "unable to decrypt". Align them with new rooms.
  /// Only rooms where we hold the power level (creator) can be updated; the
  /// other side migrates theirs when they run this build.
  Future<void> relaxLegacyRoomRotation() async {
    final prefs = await SharedPreferences.getInstance();
    const flag = 'megolm_rotation_relaxed_v1';
    if (prefs.getBool(flag) == true) return;
    for (final room in client.rooms) {
      if (room.membership != Membership.join) continue;
      if (!(room.name).startsWith('Grid:')) continue;
      try {
        final enc = room.getState(EventTypes.Encryption)?.content;
        if (enc == null) continue;
        final msgs = enc['rotation_period_msgs'];
        if (msgs is int && msgs >= 1000000000) continue;
        // Without loaded power_levels the canChange guard defaults to 0 and
        // passes, then the server returns M_FORBIDDEN. Skip until it's known.
        if (room.getState(EventTypes.RoomPowerLevels) == null) continue;
        if (!room.canChangeStateEvent(EventTypes.Encryption)) continue;
        await client.setRoomStateWithKey(room.id, EventTypes.Encryption, '', {
          'algorithm': enc['algorithm'] ?? 'm.megolm.v1.aes-sha2',
          'rotation_period_ms': 31536000000,
          'rotation_period_msgs': 1000000000,
        });
        print('[RoomService] Relaxed megolm rotation for ${room.id}');
      } on MatrixException catch (e) {
        if (e.errcode == 'M_FORBIDDEN') {
          Logs().w('[RoomService] Rotation relax skipped (forbidden) for ${room.id}');
        } else {
          print('[RoomService] Rotation relax failed for ${room.id}: $e');
        }
      } catch (e) {
        print('[RoomService] Rotation relax failed for ${room.id}: $e');
      }
    }
    await prefs.setBool(flag, true);
  }

  // Throttle re-share per (room|user) so a burst of device-list changes
  // doesn't spam to-device sends.
  final Map<String, DateTime> _resharedAt = {};
  static const Duration _reshareCooldown = Duration(seconds: 30);

  /// Proactively (re)share each Grid room's current outbound megolm session to
  /// [userId]'s current devices, without sending a user-visible event. Needed
  /// because the SDK only reconciles room devices when it SENDS an event, so a
  /// peer's new device (reinstall) otherwise never receives the live session.
  Future<void> reshareSessionsForUser(String userId) async {
    final keyManager = client.encryption?.keyManager;
    if (keyManager == null) return;
    if (userId == client.userID) return;

    // Pull the peer's fresh device list into the cache first; getUserDeviceKeys
    // (used by the reconciliation below) only reads the in-memory cache.
    try {
      await client.updateUserDeviceKeys(additionalUsers: {userId});
    } catch (e) {
      Logs().w('[KeyShare] device key refresh failed for $userId: $e');
    }

    for (final room in client.rooms) {
      if (room.membership != Membership.join) continue;
      if (!room.name.startsWith('Grid:')) continue;
      // Agent keys are prepared by the consent-checked location send path.
      if (isAgentRoom(room)) continue;
      final isMember = room
          .getParticipants()
          .any((m) => m.id == userId && m.membership == Membership.join);
      if (!isMember) continue;

      final ident = '${room.id}|$userId';
      final last = _resharedAt[ident];
      if (last != null && DateTime.now().difference(last) < _reshareCooldown) {
        continue;
      }
      _resharedAt[ident] = DateTime.now();

      try {
        // Wipe + recreate: prepareOutboundGroupSession alone uses
        // clearOrUseOutboundGroupSession(use:false), which returns before the
        // new-device send block, so it never re-shares to an added device.
        // Wiping forces createOutboundGroupSession, which sends the fresh
        // session to ALL current devices (incl. the new one). Grid tolerates
        // rotation — no history to protect.
        final km = client.encryption!.keyManager;
        await km.clearOrUseOutboundGroupSession(room.id, wipe: true);
        await km.prepareOutboundGroupSession(room.id);
        print('[KeyShare] Reshared session for ${room.id} to devices of $userId');
      } catch (e) {
        Logs().w('[KeyShare] reshare failed for ${room.id} -> $userId: $e');
      }
    }
  }

 /// create direct grid room (contact)
  /// Caller is responsible for verifying the user exists before invoking.
  Future<String> createAgentRoom(LinkedAgent agent) async {
    if (agent.roomId != null) return agent.roomId!;
    for (final room in client.rooms) {
      if (room.getState(agentRoomEvent)?.content['id'] == agent.id &&
          room.membership == Membership.join) return room.id;
    }
    final owner = client.userID!;
    return client.createRoom(
      roomVersion: '11', // Explicit owner power levels use the v11 authorization rules.
      name: 'Grid:Direct:$owner:${agent.userId}',
      creationContent: {'m.federate': false},
      isDirect: true,
      preset: CreateRoomPreset.privateChat,
      invite: [agent.userId],
      powerLevelContentOverride: {
        'users': {owner: 100, agent.userId: 0},
        'users_default': 0, 'events_default': 100, 'state_default': 100,
        'invite': 100, 'kick': 100, 'ban': 100, 'redact': 100,
      },
      initialState: [
        StateEvent(type: 'm.room.encryption', content: {'algorithm': 'm.megolm.v1.aes-sha2'}),
        StateEvent(type: 'm.room.history_visibility', content: {'history_visibility': 'joined'}),
        StateEvent(type: agentRoomEvent, content: {
          'id': agent.id, 'owner': owner, 'agent_user_id': agent.userId,
        }),
      ],
    );
  }

  Future<bool> createRoomAndInviteContact(String matrixUserId) async {
    if (agentIdForUser(matrixUserId) != null) {
      throw StateError('Use Linked agents in Settings to connect an agent.');
    }
    // Check if direct grid contact already exists
    final myUserId = client.userID ?? 'error';

    // Use full Matrix IDs for relationship check to match getRelationshipStatus
    RelationshipStatus status = await userService.getRelationshipStatus(myUserId, matrixUserId);

    if (status == RelationshipStatus.canInvite) {
      final roomName = "Grid:Direct:$myUserId:$matrixUserId";
      final roomId = await client.createRoom(
        name: roomName,
        isDirect: true,
        preset: CreateRoomPreset.privateChat,
        invite: [matrixUserId],
        initialState: [
          StateEvent(
            type: 'm.room.encryption',
            content: {
              'algorithm': 'm.megolm.v1.aes-sha2',
              // ~1 year / ~1B msgs: effectively never rotate
              'rotation_period_ms': 31536000000,
              'rotation_period_msgs': 1000000000,
            },
          ),
        ],
      );

      // Pre-warm Megolm session off the send critical path; first event creates it anyway.
      final prewarm = client.encryption?.keyManager.prepareOutboundGroupSession(roomId);
      if (prewarm != null) {
        unawaited(prewarm.catchError((e) => Logs().w('[MegolmPrewarm] Failed for $roomId: $e')));
      }

      return true; // success
    }
    return false; // failed
  }
  Future<bool> isUserInRoom(String roomId, String userId) async {
    Room? room = client.getRoomById(roomId);
    if (room != null) {
      var participants = room.getParticipants();
      return participants.any((user) => user.id == userId);
    }
    return false;
  }


  // In RoomService
  Future<String?> getUserRoomMembership(String roomId, String userId) async {
    Room? room = client.getRoomById(roomId);
    if (userId == client.userID) {
      if (room != null) return room.membership.name;
      // A departed room is absent from sync, but its saved contact may remain.
      // Only an explicit server membership can distinguish this from slow sync.
      try {
        final state = await client
            .getRoomStateWithKey(roomId, EventTypes.RoomMember, userId)
            .timeout(const Duration(seconds: 8));
        return client.getRoomById(roomId)?.membership.name ??
            state['membership'] as String?;
      } catch (_) {
        return null;
      }
    }
    if (room != null) {
      // Check all members, not just joined participants
      try {
        // First try to get from the room state directly
        final memberEvent = room.getState('m.room.member', userId);
        if (memberEvent != null) {
          final membership = memberEvent.content['membership'] as String?;
          print("RoomService: User $userId membership from state in room $roomId: $membership");
          return membership;
        }
      } catch (e) {
        print("RoomService: Failed to get membership from state: $e");
      }
      
      // Fallback to participants list
      var participants = room.getParticipants();
      try {
        final participant = participants.firstWhere(
              (user) => user.id == userId,
        );
        final membershipName = participant.membership.name;
        print("RoomService: User $userId membership from participants in room $roomId: $membershipName");
        return membershipName;
      } catch (e) {
        print("RoomService: User $userId not found in participants, checking if room was just created");
        
        // Missing lazy-loaded state is unknown, not proof of an invitation.
        return null;
      }
    }
    return null;
  }

  /// Leaves a room
  Future<bool> leaveRoom(String roomId) async {
    try {
      final userId = await getMyUserId();
      if (userId == null) {
        throw Exception('User ID not found');
      }

      final room = client.getRoomById(roomId);
      if (room != null) {
        try {
          await room.leave();
          await client.forgetRoom(roomId); // Add this line
        } catch (e) {
          print('Error leaving Matrix room (continuing with local cleanup): $e');
        }
      }

      // Delete all map icons associated with this room
      try {
        final databaseService = DatabaseService();
        final mapIconRepository = MapIconRepository(databaseService);
        await mapIconRepository.deleteIconsForRoom(roomId);
        print('Deleted map icons for room: $roomId');
      } catch (e) {
        print('Error deleting map icons for room $roomId: $e');
      }

      await roomRepository.leaveRoom(roomId, userId);
      return true;
    } catch (e) {
      print('Error in leaveRoom: $e');
      return false;
    }
  }

  int getUserPowerLevel(String roomId, String userId) {
    final room = client.getRoomById(roomId);
    if (room != null) {
      final powerLevel = room.getPowerLevelByUserId(userId);
      return powerLevel;
    }
    return 0;
  }


  List<User> getFilteredParticipants(Room room, String searchText) {
    final lowerSearchText = searchText.toLowerCase();
    return room
        .getParticipants()
        .where((user) =>
    user.id != client.userID &&
        (user.displayName ?? user.id).toLowerCase().contains(lowerSearchText))
        .toList();
  }

  /// Fetches the list of participants in a room
  Future<List<User>> getRoomParticipants(String roomId) async {
    try {
      final room = client.getRoomById(roomId);
      if (room == null) {
        throw Exception('Room not found');
      }
      return await room.getParticipants();
    } catch (e) {
      print('Error fetching room participants: $e');
      rethrow;
    }
  }

  int getPowerLevelByUserId(Room room, String userId) {
    return room.getPowerLevelByUserId(userId);
  }

  Future<List<Map<String, dynamic>>> getGroupRooms() async {
    try {
      List<Map<String, dynamic>> groupRooms = [];

      for (var room in client.rooms) {
        final participants = await room.getParticipants();
        if (room.name.contains("Grid:Group") &&
            room.membership == Membership.join) {
          groupRooms.add({
            'room': room,
            'participants': participants,
          });
        }
      }

      return groupRooms;
    } catch (e) {
      print("Error getting group rooms: $e");
      return [];
    }
  }

  Future<int> getNumInvites() async {
    try {
      List<Room> invitedRooms = client.rooms.where((room) =>
      room.membership == Membership.invite).toList();
      return invitedRooms.length;
    } catch (e) {
      print("Error fetching invites: $e");
      return 0;
    }
  }

  Future<bool> acceptInvitation(String roomId) async {
    try {
      print("Attempting to join room: $roomId");

      // Attempt to join the room
      await client.joinRoom(roomId);
      print("Successfully joined room: $roomId");

      // The server accepted the join. A slow sync or a lazy-loaded member
      // list must not turn that success into a failure or leave the room.
      return true; // Successfully joined
    } catch (e) {
      print("Error during acceptInvitation: $e");
      // Don't auto-leave on error - could be network issue
      // Let the cleanup process handle it later if needed
      return false; // Failed to join but don't leave
    }
  }

  Future<void> declineInvitation(String roomId) async {
    try {
      await client.leaveRoom(roomId);
    } catch (e) {
      print("Error declining invitation: $e");
    }
  }

  Future<bool> checkIfInRoom(String roomId) async {
    try {
      final roomExists = client.rooms.any((room) => room.id == roomId);
      if (roomExists) {
        return true;
      } else {
        return false;
      }
    } catch (e) {
      print("Failed to check if room exists");
      return false;
    }
  }

  Future<void> cleanRooms() async {
    try {
      // SAFETY: skip until first sync has persisted a prevBatch token —
      // running against an incomplete sync silently deletes contacts.
      if (!client.isLogged() || client.prevBatch == null) {
        Logs().w('[cleanRooms] Skipping — first sync incomplete (prevBatch null)');
        return;
      }
      
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final myUserId = client.userID;
      print("Checking for rooms to clean at timestamp: $now");

      // Create a copy of the rooms list to avoid concurrent modification
      final roomsList = List.from(client.rooms);
      
      for (var room in roomsList) {
        // Skip rooms we're not actually joined to
        if (room.membership != Membership.join) {
          continue;
        }
        
        // A lazy-loaded list can omit the peer. Never leave a room on that
        // evidence; fetch the full list before making a destructive decision.
        List<User> participants;
        try {
          participants = await room.requestParticipants();
        } catch (e) {
          Logs().w('[cleanRooms] Could not load members for ${room.id}: $e');
          continue;
        }
        bool shouldLeave = false;
        String leaveReason = '';

        // Check if it's a Grid room (direct or group)
        if (room.name.startsWith("Grid:")) {
          print("Checking Grid room: ${room.name}");

          if (room.name.contains("Grid:Group:")) {
            final roomNameParts = room.name.split(":");
            if (roomNameParts.length >= 4) {
              final expirationTimestamp = int.tryParse(roomNameParts[2]) ?? 0;
              print("Group room ${room.id} expiration: $expirationTimestamp");

              if (expirationTimestamp > 0 && expirationTimestamp < now) {
                shouldLeave = true;
                leaveReason = 'expired group';
              }
            }
          } else if (room.name.contains("Grid:Direct:")) {
            print("Checking direct room: ${room.id} with ${participants.length} participants");
            
            // Get joined members only
            final joinedMembers = participants.where((p) => p.membership == Membership.join).toList();
            // Pending peer (outgoing/incoming request not yet accepted) — must not be reaped.
            final hasPendingPeer = participants.any(
                (p) => p.id != myUserId && p.membership == Membership.invite);

            // For direct rooms, if you're alone, leave — but keep rooms with a pending invite.
            if (joinedMembers.length == 1 && joinedMembers.first.id == myUserId) {
              if (!hasPendingPeer) {
                shouldLeave = true;
                leaveReason = 'alone in direct room - other user left';
              }
            } else if (joinedMembers.isEmpty && !hasPendingPeer) {
              // No one has join status
              shouldLeave = true;
              leaveReason = 'no active participants in direct room';
            }
          }
        } else {
          print("Found non-Grid room: ${room.name}");
          shouldLeave = true;
          leaveReason = 'non-Grid room';
        }

        // No extra checks needed - the logic above handles all cases

        if (shouldLeave) {
          try {
            print("Leaving room ${room.id} (${room.name}) - Reason: $leaveReason");

            // Leave and forget the room on the server first
            await room.leave();
            await client.forgetRoom(room.id);
            print('Attempted to leave room: ${room.id}, verifying...');

            // Confirm the room is left by re-fetching the joined rooms
            final joinedRooms = await client.getJoinedRooms();
            if (!joinedRooms.contains(room.id)) {
              print('Confirmed room ${room.id} left successfully.');

              // Only clean up locally if the leave was successful
              final removedUserIds = await _cleanupLocalData(room.id, participants);
              
              // Note: Map cleanup needs to be handled by SyncManager or other components
              // that have access to MapBloc. They can listen for room leave events
              // or user deletion events to update the map accordingly.
              print('Successfully cleaned up local data for room: ${room.id}, removed users: $removedUserIds');
            } else {
              print('Room ${room.id} still appears in joined rooms after leave attempt.');
            }
          } catch (e) {
            print('Error leaving room ${room.id}: $e');
          }
        } else {
          print("Keeping room ${room.id} (${room.name})");
        }
      }
      print("Room cleanup completed");
    } catch (e) {
      print("Error during room cleanup: $e");
    }
  }


  /// Handles cleanup of local data when leaving a room
  /// Returns list of user IDs that were removed from the system
  Future<List<String>> _cleanupLocalData(String roomId, List<User> matrixUsers) async {
    final removedUserIds = <String>[];
    try {
      print("Starting local cleanup for room: $roomId");

      // Delete all map icons associated with this room
      try {
        final databaseService = DatabaseService();
        final mapIconRepository = MapIconRepository(databaseService);
        await mapIconRepository.deleteIconsForRoom(roomId);
        print('Deleted map icons for room: $roomId');
      } catch (e) {
        print('Error deleting map icons for room $roomId: $e');
      }

      // Get all user IDs in the room before deletion
      final userIds = matrixUsers.map((p) => p.id).toList();

      // Get list of direct contacts (these are already GridUsers)
      final directContacts = await userRepository.getDirectContacts();
      final directContactIds = directContacts.map((contact) => contact.userId).toSet();

      // Start with removing room participants
      await roomRepository.removeAllParticipants(roomId);

      // For each user in the room
      for (final userId in userIds) {
        // Skip ourselves
        if (userId == client.userID) {
          continue;
        }
        
        // Remove the relationship for this room
        await userRepository.removeUserRelationship(userId, roomId);
        
        // Check if user has any other rooms
        final otherRooms = await userRepository.getUserRooms(userId);
        otherRooms.remove(roomId); // Remove current room from list

        if (otherRooms.isEmpty) {
          print("User $userId has no other rooms, cleaning up user data and location");
          // Remove user's location data
          await locationRepository.deleteUserLocations(userId);
          
          // Track that we removed this user
          removedUserIds.add(userId);
          
          // Remove user and their relationships (this handles both GridUser and relationships)
          await userRepository.deleteUser(userId);
          
          // Note: The map will be updated by SyncManager's _cleanupOrphanedUsers
          // which is called after room cleanup during reconciliation
        } else {
          print("User $userId exists in other rooms (${otherRooms.length}), keeping user data");
        }
      }

      // Finally delete the room itself
      await roomRepository.deleteRoom(roomId);

      print("Completed local cleanup for room: $roomId, removed ${removedUserIds.length} users");
      return removedUserIds;
    } catch (e) {
      print("Error during local cleanup for room $roomId: $e");
      // Re-throw the error to be handled by the calling function
      rethrow;
    }
  }

  Future<String> createGroup(String groupName, List<String> userIds, int durationInHours) async {
    if (userIds.any((id) => agentIdForUser(normalizeToMatrixId(id)) != null)) {
      throw StateError('Linked agents use their own private connection, not group rooms.');
    }
    final effectiveUserId = client.userID ?? client.userID?.localpart;
    if (effectiveUserId == null) {
      throw Exception('Unable to determine current user ID');
    }

    final int expirationTimestamp = durationInHours == 0
        ? 0
        : DateTime.now().add(Duration(hours: durationInHours)).millisecondsSinceEpoch ~/ 1000;

    final roomName = 'Grid:Group:$expirationTimestamp:$groupName:$effectiveUserId';

    // power-levels config: only admins (creator) can invite/kick/etc.
    final powerLevelsContent = {
      'ban': 50,
      'events': {
        'm.room.name': 50,
        'm.room.power_levels': 100,
        'm.room.history_visibility': 100,
        'm.room.canonical_alias': 50,
        'm.room.avatar': 50,
        'm.room.tombstone': 100,
        'm.room.server_acl': 100,
        'm.room.encryption': 100,
      },
      'events_default': 0,
      'invite': 100,
      'kick': 100,
      'notifications': {'room': 50},
      'redact': 50,
      'state_default': 50,
      'users': {effectiveUserId: 100},
      'users_default': 0,
    };

    String roomId;
    try {
      roomId = await client.createRoom(
        name: roomName,
        isDirect: false,
        visibility: matrix_model.Visibility.private,
        initialState: [
          StateEvent(
            type: EventTypes.Encryption,
            content: {
              'algorithm': 'm.megolm.v1.aes-sha2',
              // ~1 year / ~1B msgs: effectively never rotate
              'rotation_period_ms': 31536000000,
              'rotation_period_msgs': 1000000000,
            },
          ),
          StateEvent(
            type: EventTypes.RoomPowerLevels,
            content: powerLevelsContent,
          ),
        ],
      );

      for (final user in userIds) {
        var fullMatrixId = user;
        final isCustomServ = isCustomHomeserver();
        if (isCustomServ) {
          fullMatrixId = '@$fullMatrixId';
        } else {
          final homeserver = getMyHomeserver().replaceFirst('https://', '');
          fullMatrixId = '@$user:$homeserver';
        }
        await client.inviteUser(roomId, fullMatrixId);
      }

      final room = client.getRoomById(roomId);
      if (room != null) {
        await room.addTag('Grid Group');
      }

      final prewarm = client.encryption?.keyManager.prepareOutboundGroupSession(roomId);
      if (prewarm != null) {
        unawaited(prewarm.catchError((e) => Logs().w('[MegolmPrewarm] Failed for $roomId: $e')));
      }
    } catch (e) {
      throw Exception('Failed to create group: $e');
    }

    return roomId;
  }


  bool isCustomHomeserver() {
    final homeserver = getMyHomeserver();
    return utils.isCustomHomeserver(homeserver);
  }

  /// Normalize a username to a full Matrix ID, matching createGroup's logic.
  /// Custom homeserver: caller passes "user:domain"; default: bare local part.
  String normalizeToMatrixId(String user) {
    if (user.startsWith('@')) return user;
    if (isCustomHomeserver()) return '@$user';
    final homeserver = getMyHomeserver().replaceFirst('https://', '');
    return '@$user:$homeserver';
  }

  void getAndUpdateDisplayName() async {

    final prefs = await SharedPreferences.getInstance();
    var userID = client.userID ?? "";
    var profileData = await client.getProfileField(userID, 'displayname');
    var displayName = profileData?['displayname'] as String? ?? '';
    if (displayName.isNotEmpty) {
      prefs.setString('displayName', displayName);
    }
  }

  Future<bool> sendLocationEvent(String roomId, LocationUpdate location,
      {bool allowUnchanged = false}) async {
    if (!await sharingGuard.allows(location) || _disposed) return false;
    final room = client.getRoomById(roomId);
    if (room == null || room.membership != Membership.join) {
      print("Skipping location update for room $roomId - no longer a member");
      return false;
    }
    if (room != null) {
      final latitude = location.latitude;
      final longitude = location.longitude;
      final accuracy = location.accuracy;

      // Filter out low-accuracy locations to save battery and improve quality
      if (accuracy > 100) {
        print("⚠️  Skipping low-accuracy location for $roomId: ${accuracy.toStringAsFixed(1)}m error (threshold: 100m)");
        return false;
      }

      // Distance-based duplicate prevention
      final lastLocation = _lastSentLocationByRoom[roomId];
      var unchanged = false;
      if (lastLocation != null) {
        final distance = _calculateDistance(
          lastLocation.latitude,
          lastLocation.longitude,
          latitude,
          longitude,
        );

        // The dispatcher already throttles agent updates. Preserve its
        // stationary heartbeats so capture time stays useful to the agent.
        unchanged = distance < 10;
        if (unchanged && !allowUnchanged && !isAgentRoom(room)) {
          print("⚠️  Skipping - only moved ${distance.toStringAsFixed(1)}m (threshold: 10m)");
          return false;
        }
        print("📍 Moved ${distance.toStringAsFixed(1)}m since last update");
      }

        // Create a unique hash for the location message (legacy fallback)
        var timestamp = DateTime.now().millisecondsSinceEpoch;
        final messageHash = '$latitude:$longitude:$timestamp';

        // Check if the message is already sent (legacy check)
        if (_recentlySentMessages[roomId]?.contains(messageHash) == true) {
          print("Duplicate location event skipped for room $roomId");
          return false;
        }

        // Build the event content. `gridv: 2` flags the additive payload:
        // accuracy/speed/heading and an optional battery block. Old
        // clients reading the event still only consume `geo_uri` and
        // ignore unknown fields, so this is backwards-compatible in
        // both directions.
        final eventContent = <String, dynamic>{
          'msgtype': 'm.location',
          'body': 'Current location',
          'geo_uri': 'geo:$latitude,$longitude',
          'description': 'Current location',
          'timestamp': DateTime.now().toUtc().toIso8601String(),
          'captured_at': location.timestamp.toUtc().toIso8601String(),
          'gridv': 2,
          'accuracy': accuracy,
          'speed': location.speed,
          'heading': location.heading,
        };
        if (location.batteryLevel != null) {
          eventContent['battery'] = <String, dynamic>{
            'level': location.batteryLevel,
            if (location.isCharging != null) 'charging': location.isCharging,
          };
        }

        try {
          if (!await sharingGuard.allows(location) || _disposed) return false;
          final content = isAgentRoom(room) ? agentLocationPayload(eventContent) : eventContent;
          final eventId = await sendLocationWithPolicy(room, userService, linkedAgents, content,
              isPaused: () => _disposed || (locationDispatch?.isPaused ?? false),
              canShareLocation: () => sharingGuard.allows(location));
          if (eventId == null) return false;
          await _recordAgentSend(room, content, eventId);
          print("✓ Location event sent to room $roomId: ${room.name}  $latitude, $longitude");

          // Track the sent message
          _recentlySentMessages.putIfAbsent(roomId, () => {}).add(messageHash);
          _lastSentLocationByRoom[roomId] = location; // Update last sent location

          // Trim history if needed
          if (_recentlySentMessages[roomId]!.length > _maxMessageHistory) {
            _recentlySentMessages[roomId]!.remove(_recentlySentMessages[roomId]!.first);
          }

          // Success! Try to process offline queue if any
          _processOfflineQueue();
          
          // Save to room-specific location history
          final myUserId = client.userID;
          if (myUserId != null && !(unchanged && allowUnchanged)) {
            // Save to room-specific history
            if (roomLocationHistoryRepository != null) {
              await roomLocationHistoryRepository!.addLocationPoint(
                roomId: roomId,
                userId: myUserId,
                latitude: latitude,
                longitude: longitude,
              );
            }
            
            // Also save to legacy global history (can be deprecated later)
            await locationHistoryRepository.addLocationPoint(myUserId, latitude, longitude);
          }
          return true;
        } catch (e) {
          print("✗ Failed to send location event: $e");

          // Queue for retry when network returns
          if (_offlineQueue.length < _maxOfflineQueueSize) {
            _offlineQueue.add({
              'roomId': roomId,
              'location': location,
              'eventContent': isAgentRoom(room) ? agentLocationPayload(eventContent) : eventContent,
              'timestamp': DateTime.now(),
            });
            print("📦 Queued location for offline sync (${_offlineQueue.length} pending)");
          } else {
            print("⚠️  Offline queue full (${_maxOfflineQueueSize}), dropping oldest");
            _offlineQueue.removeAt(0);
            _offlineQueue.add({
              'roomId': roomId,
              'location': location,
              'eventContent': isAgentRoom(room) ? agentLocationPayload(eventContent) : eventContent,
              'timestamp': DateTime.now(),
            });
          }
          return false;
        }
    }
    return false;
  }

  Future<int> getRoomMemberCount(String roomId) async {
    final room = client.getRoomById(roomId);
    if (room == null) return 0;

    return room
        .getParticipants()
        .where((member) =>
    member.membership == Membership.join ||
        member.membership == Membership.invite)
        .length;
  }

  Future<void> updateRooms(LocationUpdate location,
      {bool allowUnchanged = false}) async {
    // Prevent rapid duplicate updates
    final now = DateTime.now();
    if (_lastUpdateTime != null && 
        now.difference(_lastUpdateTime!).inSeconds < 3) {
      print("[RoomService] Skipping duplicate room update (too soon after last update)");
      return;
    }
    _lastUpdateTime = now;
    
    List<Room> rooms = client.rooms.where((r) => r.membership == Membership.join).toList();
    print("Grid: Found ${rooms.length} total rooms to process (filtered for joined only)");

    final currentTimestamp = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final List<String> roomsToUpdate = []; // Collect rooms that pass all checks

    for (Room room in rooms) {
      try {
        print("Grid: Processing room ${room.name} (${room.id})");

        // Skip non-Grid rooms
        if (!room.name.startsWith('Grid:')) {
          print("Grid: Skipping non-Grid room: ${room.name}");
          continue;
        }

        // Handle different room types
        if (room.name.startsWith('Grid:Group:')) {
          // Process group rooms
          final parts = room.name.split(':');
          if (parts.length < 3) continue;

          final expirationStr = parts[2];
          final expirationTimestamp = int.tryParse(expirationStr);
          print("Grid: Group room expiration: $expirationTimestamp, current: $currentTimestamp");

          // Skip expired group rooms
          if (expirationTimestamp != null &&
              expirationTimestamp != 0 &&
              expirationTimestamp < currentTimestamp) {
            print("Grid: Skipping expired group room");
            continue;
          }
        } else if (!room.name.startsWith('Grid:Direct:')) {
          print("Grid: Skipping unknown Grid room type: ${room.name}");
          continue;
        }

        // Get joined members and log
        var joinedMembers = (await room.requestParticipants())
            .where((member) => member.membership == Membership.join)
            .toList();
        print("Grid: Room has ${joinedMembers.length} joined members");

        if (!joinedMembers.any((member) => member.id == getMyUserId())) {
          print("Grid: Skipping room ${room.id} - I am not a joined member");
          continue;
        }

        if (joinedMembers.length > 1) {

          if (joinedMembers.length == 2 && room.name.startsWith('Grid:Direct:') && !isAgentRoom(room)) {
            final myUserId = getMyUserId();
            var otherUsers = joinedMembers.where((member) =>
            member.id != myUserId);
            var otherUser = otherUsers.first.id;
            final isSharing = await userService.isInSharingWindow(otherUser);
            if (!isSharing) {
              print("Grid: Skipping direct room ${room
                  .id} - not in sharing window with $otherUser");
              continue;
            } else {
              print("In sharing window");
            }
          }

          if (joinedMembers.length >= 2 && room.name.startsWith('Grid:Group:')) {

            final isSharing = await userService.isGroupInSharingWindow(room.id);
            if (!isSharing) {
              print("Grid: Skipping group room ${room
                  .id} - not in sharing window.");
              continue;
            } else {
              print("In sharing window");
            }
          }


          // Room passed all checks - add to batch
          print("Grid: ✓ Room ${room.id} / ${room.name} ready for update");
          roomsToUpdate.add(room.id);
        } else {
          print("Grid: Skipping room ${room.id} - insufficient members");
        }

      } catch (e) {
        print('Error processing room ${room.name}: $e');
        continue;
      }
    }

    // Batch send location to all rooms in parallel for faster processing
    if (roomsToUpdate.isNotEmpty) {
      print("📤 Sending location to ${roomsToUpdate.length} rooms in parallel...");
      final startTime = DateTime.now();

      final results = await Future.wait(
        roomsToUpdate.map((roomId) => sendLocationEvent(roomId, location,
            allowUnchanged: allowUnchanged)),
        eagerError: false, // Continue even if some sends fail
      );

      final elapsed = DateTime.now().difference(startTime).inMilliseconds;
      print("✓ Batch update complete in ${elapsed}ms");

      // Pulse the sharing pill when at least one room actually received it.
      if (results.any((sent) => sent)) {
        locationDispatch?.notifyBroadcast();
      }
    } else {
      print("No rooms to update");
    }
  }

// Helper method to check if a room is expired
  bool isRoomExpired(String roomName) {
    try {
      if (!roomName.startsWith('Grid:Group:')) return true;

      final parts = roomName.split(':');
      if (parts.length < 3) return true;

      final expirationStr = parts[2];
      final expirationTimestamp = int.tryParse(expirationStr);

      if (expirationTimestamp == null) return true;
      if (expirationTimestamp == 0) return false; // 0 means no expiration

      final currentTimestamp = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      return expirationTimestamp < currentTimestamp;
    } catch (e) {
      return true; // If there's any error parsing, consider the room expired
    }
  }

  Future<bool> kickMemberFromRoom(String roomId, String userId) async {
    final room = client.getRoomById(roomId);
    if (room != null && room.canKick) {
      try {
        await room.kick(userId);
        print("Successfully kicked user $userId from room $roomId");
      } catch (e) {
        print("Failed to remove member: $e");
        return false;
      }
      return true;
    }
    return false;
  }

  Future<void> updateSingleRoom(String roomId) async {
    final room = client.getRoomById(roomId);
    if (room != null && currentLocation != null) {
      // Verify it's a valid room to send to (direct room or group)
      var joinedMembers = (await room.requestParticipants())
          .where((member) => member.membership == Membership.join)
          .toList();

      if (joinedMembers.length >= 2) {  // Valid room with at least 2 members
        await sendLocationEvent(roomId, currentLocation!);
      }
    }
  }

  Map<String, Map<String, String>> getUserDeviceKeys(String userId) {
    final userDeviceKeys = client.userDeviceKeys[userId]?.deviceKeys.values;
    Map<String, Map<String, String>> deviceKeysMap = {};

    if (userDeviceKeys != null) {
      for (final deviceKeyEntry in userDeviceKeys) {
        final deviceId = deviceKeyEntry.deviceId;
        if (deviceId != null) {
          deviceKeysMap[deviceId] = {
            "curve25519": deviceKeyEntry.keys['curve25519:$deviceId'] ?? "",
            "ed25519": deviceKeyEntry.keys['ed25519:$deviceId'] ?? ""
          };
        }
      }
    }
    return deviceKeysMap;
  }

  Future<void> updateAllUsersDeviceKeys() async {
    final rooms = client.rooms;
    rooms.forEach((room) async => {
      await updateUsersInRoomKeysStatus(room)
    });
  }

  Future<void> addTag(String roomId, String tag, {double? order}) async {
    try {
      print("Attempting to add tag '$tag' to room ID $roomId");
      final room = client.getRoomById(roomId);
      if (room != null) {
        await room.addTag(tag, order: order);
        print("Tag added successfully.");
      }
    } catch (e) {
      print("Failed to add tag: $e");
    }
  }


  Future<bool> userHasNewDeviceKeys(String userId, Map<String, dynamic> newKeys) async {
    final curKeys = await userKeysRepository.getKeysByUserId(userId);

    if (curKeys == null) {
      // Log or handle cases where no keys exist for the user
      print("No existing keys found. Inserting new keys.");
      await userKeysRepository.upsertKeys(userId, newKeys['curve25519Key'], newKeys['ed25519Key']);
      return false; // No need to alert, as these are the first keys
    }

    // Check for new keys
    for (final key in newKeys.keys) {
      if (!curKeys.containsKey(key) || curKeys[key] != newKeys[key]) {
        return true; // New or updated key found
      }
    }

    // No new keys
    return false;
  }

  String? getMyUserId() {
    return client.userID;
  }
  Future<void> updateUsersInRoomKeysStatus(Room room) async {
    final members = room.getParticipants().where((member) => member.membership == Membership.join);

    for (final member in members) {
      // Get all device keys for the user
      final userDeviceKeys = getUserDeviceKeys(member.id);

      for (final deviceId in userDeviceKeys.keys) {
        final deviceKeys = userDeviceKeys[deviceId]!; // Keys for a specific device

        // Fetch existing keys for the user
        final existingKeys = await userKeysRepository.getKeysByUserId(member.id);

        if (existingKeys == null) {
          // No existing keys, insert the current device's keys
          await userKeysRepository.upsertKeys(
            member.id,
            deviceKeys['curve25519']!,
            deviceKeys['ed25519']!,
          );
        } else {
          // Check if the user has new or updated keys
          final hasNewKeys = await userHasNewDeviceKeys(member.id, deviceKeys);

          if (hasNewKeys) {
            // Update approval status (if applicable)
            // Example: Add this to UserKeysRepository if needed
            // await userKeysRepository.updateApprovalStatus(member.id, false);

            // Insert new keys to update the record
            await userKeysRepository.upsertKeys(
              member.id,
              deviceKeys['curve25519']!,
              deviceKeys['ed25519']!,
            );
          }
        }
      }
    }
  }

  Future<Map<String, dynamic>> getDirectRooms() async {
    try {
      List<User> directUsers = [];
      Map<User, String> userRoomMap = {};

      for (var room in client.rooms) {
        final participants = await room.getParticipants();

        // Find the current user's membership in the room.
        final ownMembership = participants
            .firstWhere((user) => user.id == client.userID)
            .membership;

        // Only include rooms where the current user has joined.
        if (room.name.contains("Grid:Direct") && ownMembership == Membership.join) {
          try {
            // Find the other member in the room (the one you are chatting with).
            final otherMember = participants.firstWhere(
                  (user) => user.id != client.userID,
            );

            // Only add if the other member has a valid membership status
            // Don't auto-leave here - this might just be a sync issue
            if (otherMember.membership == Membership.join || 
                otherMember.membership == Membership.invite) {
              directUsers.add(otherMember);
              userRoomMap[otherMember] = room.id;
            } else if (otherMember.membership == Membership.leave) {
              // Other person left - we can safely leave too
              print('Other member left room: ${room.id}, leaving as well');
              await leaveRoom(room.id);
            } else {
              // Unknown state - don't add but also don't leave yet
              print('Other member in unknown state in room: ${room.id}, skipping');
            }
          } catch (e) {
            // No other member found - but don't auto-leave!
            // This could be a temporary sync issue
            print('Warning: No other member found in room: ${room.id} (might be sync issue)');
            // Don't leave the room - just skip it for now
          }
        }
      }

      return {
        "users": directUsers,
        "userRoomMap": userRoomMap,
      };
    } catch (e) {
      print("Error getting direct rooms: $e");
      return {
        "users": [],
        "userRoomMap": {},
      };
    }
  }

  Future<void> _recordAgentSend(Room room, Map<String, dynamic> content, String eventId) async {
    final id = room.getState(agentRoomEvent)?.content['id'];
    if (id is! String) return;
    try {
      await linkedAgents.recordSent(id, content, eventId);
    } catch (_) {
      // A local storage failure must not resend an already delivered location.
      Logs().w('Could not save the last agent update.');
    }
  }

  // Process offline queue - retry failed location sends
  Future<void> _processOfflineQueue() async {
    if (_offlineQueue.isEmpty) return;

    final now = DateTime.now();
    final beforeCount = _offlineQueue.length;
    _offlineQueue.removeWhere((entry) {
      final ts = entry['timestamp'];
      if (ts is! DateTime) return true;
      return now.difference(ts) > _maxQueueAge;
    });
    final dropped = beforeCount - _offlineQueue.length;
    if (dropped > 0) {
      print("🗑  Dropped $dropped stale offline locations (>${_maxQueueAge.inMinutes}m old)");
    }
    if (_offlineQueue.isEmpty) return;

    print("📤 Processing ${_offlineQueue.length} offline locations...");

    final itemsToRetry = [..._offlineQueue];
    _offlineQueue.clear();

    int successCount = 0;
    int failedCount = 0;

    for (final item in itemsToRetry) {
      try {
        final room = client.getRoomById(item['roomId']);
        if (room != null && room.membership == Membership.join) {
          final location = item['location'];
          if (location is! LocationUpdate || _disposed ||
              !await sharingGuard.allows(location, observe: false)) {
            continue;
          }
          final queued = Map<String, dynamic>.from(item['eventContent']);
          final content = isAgentRoom(room) ? agentLocationPayload(queued) : queued;
          final eventId = await sendLocationWithPolicy(room, userService, linkedAgents, content,
              isPaused: () => _disposed || (locationDispatch?.isPaused ?? false),
              canShareLocation: () => sharingGuard.allows(location, observe: false));
          if (eventId == null) continue;
          await _recordAgentSend(room, content, eventId);
          successCount++;
        }
      } catch (e) {
        // Re-queue if still failing
        _offlineQueue.add(item);
        failedCount++;
      }
    }

    if (successCount > 0) {
      print("✓ Sent $successCount offline locations");
    }
    if (failedCount > 0) {
      print("⚠️  $failedCount locations still queued (network still down?)");
    }
  }

  // Helper: Calculate distance between two coordinates using Haversine formula
  double _calculateDistance(double lat1, double lon1, double lat2, double lon2) {
    const R = 6371000; // Earth radius in meters
    final dLat = (lat2 - lat1) * (pi / 180);
    final dLon = (lon2 - lon1) * (pi / 180);

    final lat1Rad = lat1 * (pi / 180);
    final lat2Rad = lat2 * (pi / 180);

    final a = sin(dLat / 2) * sin(dLat / 2) +
        cos(lat1Rad) * cos(lat2Rad) *
        sin(dLon / 2) * sin(dLon / 2);
    final c = 2 * atan2(sqrt(a), sqrt(1 - a));

    return R * c; // Distance in meters
  }
}
