import 'package:matrix/matrix.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../linked_agent_service.dart';
import '../user_service.dart';
import 'agent_encryption.dart';

/// Final check shared by foreground, headless, requested and queued sends.
Future<bool> canSendLocationToRoom(
    Room room, UserService users, LinkedAgentService agents,
    {bool paused = false}) async {
  // Matrix keeps custom state and lazy-loaded members in its database.
  await room.postLoad();
  final members = (await room.requestParticipants())
      .where((p) => p.membership == Membership.join)
      .toList();
  final prefs = await SharedPreferences.getInstance();
  await prefs.reload();
  if (paused ||
      prefs.getBool('incognito_mode') == true ||
      prefs.getBool('paused_at_home') == true ||
      room.membership != Membership.join) {
    return false;
  }
  if (!members.any((p) => p.id == room.client.userID)) return false;
  if (isAgentRoom(room)) return agents.canShare(room);
  if (room.name.startsWith('Grid:Direct:') && members.length == 2) {
    return users.isInSharingWindow(
        members.firstWhere((p) => p.id != room.client.userID).id);
  }
  if (room.name.startsWith('Grid:Group:') && members.length >= 2) {
    final expiration =
        int.tryParse(room.name.split(':').elementAtOrNull(2) ?? '');
    if (expiration != null &&
        expiration != 0 &&
        expiration < DateTime.now().millisecondsSinceEpoch ~/ 1000) {
      return false;
    }
    return users.isGroupInSharingWindow(room.id);
  }
  return false;
}

/// Room.sendEvent queues/retries internally. An agent location must instead
/// retry through our consent guard, including after potentially slow key setup.
Future<String?> sendLocationWithPolicy(Room room, UserService users,
    LinkedAgentService agents, Map<String, dynamic> content,
    {bool Function()? isPaused}) async {
  if (!await canSendLocationToRoom(room, users, agents,
      paused: isPaused?.call() ?? false)) {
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
      paused: isPaused?.call() ?? false)) {
    return null;
  }
  final encrypted = await encryption.encryptGroupMessagePayload(
      room.id, agentLocationPayload(content),
      type: EventTypes.Message);
  if (!encrypted.containsKey('ciphertext')) {
    throw StateError('Agent location encryption is not ready.');
  }
  if (!await canSendLocationToRoom(room, users, agents,
      paused: isPaused?.call() ?? false)) {
    return null;
  }
  return room.client.sendMessage(room.id, EventTypes.Encrypted,
      room.client.generateUniqueTransactionId(), {
    ...encrypted,
    agentRoomEvent: room.getState(agentRoomEvent)!.content['id'],
  });
}
