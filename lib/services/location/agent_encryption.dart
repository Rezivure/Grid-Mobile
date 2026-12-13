import 'package:matrix/encryption/encryption.dart';
import 'package:matrix/matrix.dart';

/// Older vodozemac builds saved Olm v2 channels under Matrix's v1 algorithm.
/// Replace those channels and resend the room key without changing the pairing.
Future<void> repairAgentOlmSessions(
    Encryption encryption, String roomId, Iterable<DeviceKeys> devices) async {
  final olm = encryption.olmManager;
  final incompatible = <DeviceKeys>[];
  for (final device in devices) {
    if (!device.isValid || !device.encryptToDevice) continue;
    final key = device.curve25519Key;
    if (key == null) continue;
    final sessions = await olm.getOlmSessions(key);
    if (sessions.isNotEmpty &&
        sessions.first.session?.sessionConfig.version() == 2) {
      incompatible.add(device);
    }
  }
  if (incompatible.isEmpty) return;

  // Rotate before storing the replacement channels so interruption is retryable.
  await encryption.keyManager.loadOutboundGroupSession(roomId);
  await encryption.keyManager
      .clearOrUseOutboundGroupSession(roomId, wipe: true);
  await olm.startOutgoingOlmSessions(incompatible);
  for (final device in incompatible) {
    final sessions = await olm.getOlmSessions(device.curve25519Key!);
    if (sessions.isEmpty ||
        sessions.first.session?.sessionConfig.version() != 1) {
      throw StateError(
          'Agent encryption could not be repaired. Keep its receiver running and try again.');
    }
  }
}
