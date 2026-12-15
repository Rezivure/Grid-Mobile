import 'package:matrix/encryption/encryption.dart';
import 'package:matrix/matrix.dart';

/// Establish a usable channel before trusting the SDK's room-key recipient cache.
/// A failed initial key claim can leave that cache populated without a channel.
Future<void> repairAgentOlmSessions(
    Encryption encryption, String roomId, Iterable<DeviceKeys> devices) async {
  final olm = encryption.olmManager;
  final needsChannel = <DeviceKeys>[];
  for (final device in devices) {
    if (!device.isValid || !device.encryptToDevice) continue;
    final key = device.curve25519Key;
    if (key == null) continue;
    final sessions = await olm.getOlmSessions(key);
    if (sessions.isEmpty ||
        sessions.first.session?.sessionConfig.version() == 2) {
      needsChannel.add(device);
    }
  }
  if (needsChannel.isEmpty) return;

  // Rotate before storing the replacement channels so interruption is retryable.
  await encryption.keyManager.loadOutboundGroupSession(roomId);
  await encryption.keyManager
      .clearOrUseOutboundGroupSession(roomId, wipe: true);
  await olm.startOutgoingOlmSessions(needsChannel);
  for (final device in needsChannel) {
    final sessions = await olm.getOlmSessions(device.curve25519Key!);
    if (sessions.isEmpty ||
        sessions.first.session?.sessionConfig.version() != 1) {
      throw StateError(
          'Agent encryption is not ready. Keep its receiver running and try again.');
    }
  }
}
