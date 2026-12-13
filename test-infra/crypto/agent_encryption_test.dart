import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/encryption/encryption.dart';
import 'package:matrix/encryption/key_manager.dart';
import 'package:matrix/encryption/olm_manager.dart';
import 'package:matrix/encryption/utils/olm_session.dart';
import 'package:matrix/matrix.dart';
import 'package:mocktail/mocktail.dart';
import 'package:vodozemac/vodozemac.dart' as vod;
import 'package:vodozemac/src/generated/bindings.dart'
    show VodozemacOlmSessionConfig;
import 'package:grid_frontend/services/location/agent_encryption.dart';

class MockEncryption extends Mock implements Encryption {}

class MockOlm extends Mock implements OlmManager {}

class MockKeys extends Mock implements KeyManager {}

class MockDevice extends Mock implements DeviceKeys {}

void main() {
  late MockEncryption encryption;
  late MockOlm olm;
  late MockKeys keys;
  late MockDevice device;
  late vod.Account sender, receiver;
  late List<OlmSession> sessions;
  final calls = <String>[];
  const room = '!agent:example.test';

  OlmSession session({bool legacy = false}) {
    receiver.generateOneTimeKeys(1);
    final channel = sender.createOutboundSession(
      identityKey: receiver.curve25519Key,
      oneTimeKey: receiver.oneTimeKeys.values.first,
      config: legacy ? VodozemacOlmSessionConfig.version2() : null,
    );
    return OlmSession(
        key: 'test',
        identityKey: receiver.curve25519Key.toBase64(),
        sessionId: channel.sessionId,
        session: channel,
        lastReceived: DateTime.now());
  }

  setUpAll(() async {
    await vod.init(
        libraryPath: Platform.environment['GRID_TEST_CRYPTO_LIBRARY']!);
  });
  setUp(() {
    sender = vod.Account();
    receiver = vod.Account();
    encryption = MockEncryption();
    olm = MockOlm();
    keys = MockKeys();
    device = MockDevice();
    sessions = [];
    calls.clear();
    when(() => encryption.olmManager).thenReturn(olm);
    when(() => encryption.keyManager).thenReturn(keys);
    when(() => device.isValid).thenReturn(true);
    when(() => device.encryptToDevice).thenReturn(true);
    when(() => device.curve25519Key)
        .thenReturn(receiver.curve25519Key.toBase64());
    when(() => olm.getOlmSessions(any())).thenAnswer((_) async => sessions);
    when(() => keys.loadOutboundGroupSession(room)).thenAnswer((_) async {
      calls.add('load');
    });
    when(() => keys.clearOrUseOutboundGroupSession(room, wipe: true))
        .thenAnswer((_) async {
      calls.add('rotate');
      return true;
    });
    when(() => olm.startOutgoingOlmSessions(any())).thenAnswer((_) async {
      calls.add('replace');
      sessions = [session(), ...sessions];
    });
  });

  test('new outbound channels use the Matrix Olm v1 algorithm', () {
    final channel = session().session!;
    expect(channel.sessionConfig.version(), 1);
    final message = channel.encrypt('synthetic room key');
    final inbound = receiver.createInboundSession(
        theirIdentityKey: sender.curve25519Key,
        preKeyMessageBase64: message.ciphertext);
    expect(inbound.plaintext, 'synthetic room key');
  });

  test('a persisted v2 channel is replaced after rotating the room key',
      () async {
    final old = session(legacy: true);
    sessions = [
      OlmSession.fromJson({
        'identity_key': old.identityKey,
        'session_id': old.sessionId,
        'pickle': old.pickledSession,
        'last_received': old.lastReceived!.millisecondsSinceEpoch,
      }, old.key)
    ];
    expect(sessions.single.session!.sessionConfig.version(), 2);
    await repairAgentOlmSessions(encryption, room, [device]);
    expect(calls, ['load', 'rotate', 'replace']);
    expect(sessions.first.session!.sessionConfig.version(), 1);
    expect(sessions.last.sessionId, old.sessionId,
        reason: 'Preserve old inbound history');
    calls.clear();
    await repairAgentOlmSessions(encryption, room, [device]);
    expect(calls, isEmpty, reason: 'Do not rotate every location');
  });

  test('missing replacement keys fail closed and the repair can be retried',
      () async {
    sessions = [session(legacy: true)];
    when(() => olm.startOutgoingOlmSessions(any())).thenAnswer((_) async {});
    await expectLater(
        repairAgentOlmSessions(encryption, room, [device]), throwsStateError);
    expect(sessions.single.session!.sessionConfig.version(), 2);
    when(() => olm.startOutgoingOlmSessions(any())).thenAnswer((_) async {
      sessions = [session(), ...sessions];
    });
    await repairAgentOlmSessions(encryption, room, [device]);
    expect(sessions.first.session!.sessionConfig.version(), 1);
  });

  test('a fresh pairing establishes a channel and replaces a cached room key', () async {
    await repairAgentOlmSessions(encryption, room, [device]);
    expect(calls, ['load', 'rotate', 'replace']);
    final message = sessions.single.session!.encrypt('fresh pairing key');
    expect(receiver.createInboundSession(
      theirIdentityKey: sender.curve25519Key,
      preKeyMessageBase64: message.ciphertext,
    ).plaintext, 'fresh pairing key');
  });

  test('an empty initial key claim fails closed and retries without relinking', () async {
    when(() => olm.startOutgoingOlmSessions(any())).thenAnswer((_) async {});
    await expectLater(
        repairAgentOlmSessions(encryption, room, [device]), throwsStateError);
    expect(sessions, isEmpty);
    expect(calls, ['load', 'rotate']);
    calls.clear();
    when(() => olm.startOutgoingOlmSessions(any())).thenAnswer((_) async {
      sessions = [session()];
    });
    await repairAgentOlmSessions(encryption, room, [device]);
    expect(calls, ['load', 'rotate']);
    expect(sessions.single.session!.sessionConfig.version(), 1);
  });

  test('valid v1 channels do not rotate on each location', () async {
    sessions = [session()];
    await repairAgentOlmSessions(encryption, room, [device]);
    expect(calls, isEmpty);
  });

  test('blocked devices are never given a replacement channel', () async {
    sessions = [session(legacy: true)];
    when(() => device.encryptToDevice).thenReturn(false);
    await repairAgentOlmSessions(encryption, room, [device]);
    expect(calls, isEmpty);
    verifyNever(() => olm.getOlmSessions(any()));
  });
}
