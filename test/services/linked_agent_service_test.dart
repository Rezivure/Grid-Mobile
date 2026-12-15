import 'dart:convert';
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:matrix/matrix.dart';
import 'package:matrix/src/utils/cached_stream_controller.dart';
import 'package:matrix/encryption/encryption.dart';
import 'package:matrix/encryption/key_manager.dart';
import 'package:matrix/encryption/olm_manager.dart';
import 'package:matrix/encryption/utils/olm_session.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:grid_frontend/services/linked_agent_service.dart';
import 'package:grid_frontend/services/location/location_sharing_guard.dart';
import 'package:grid_frontend/services/location/location_update.dart';
import 'package:grid_frontend/services/user_service.dart';
import 'package:grid_frontend/services/avatar_announcement_service.dart';
import 'package:grid_frontend/services/map_icon_sync_service.dart';
import 'package:grid_frontend/repositories/map_icon_repository.dart';

class MockMatrixClient extends Mock implements Client {}

class MockDatabase extends Mock implements DatabaseApi {}

class MockRoom extends Mock implements Room {}

class MockUser extends Mock implements User {}

class MockUsers extends Mock implements UserService {}

class MockOlmManager extends Mock implements OlmManager {}

class MockKeyManager extends Mock implements KeyManager {}

// Native session creation and protocol compatibility are tested in test-infra/crypto.
class MockOlmSession extends Mock implements OlmSession {}

class MockEncryption extends Mock implements Encryption {
  MockEncryption() {
    final olm = MockOlmManager();
    when(() => olmManager).thenReturn(olm);
    when(() => olm.getOlmSessions(any()))
        .thenAnswer((_) async => [MockOlmSession()]);
  }
}

class MockDeviceKeys extends Mock implements DeviceKeys {}

class MockIcons extends Mock implements MapIconRepository {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const id = '0123456789abcdef0123456789abcdef';
  const owner = '@alice:example.test';
  const bot = '@grid_agent_$id:example.test';
  const roomId = '!private:example.test';
  late MockMatrixClient client;
  late MockRoom room;
  late MockUsers users;
  late Map<String, dynamic> row;
  late List<http.Request> requests;
  late bool offline, removed;
  late LinkedAgentService service;

  User member(String userId) {
    final user = MockUser();
    when(() => user.id).thenReturn(userId);
    when(() => user.membership).thenReturn(Membership.join);
    return user;
  }

  void setMembers(List<String> ids) {
    final members = ids.map(member).toList();
    when(() => room.getParticipants()).thenReturn(members);
    when(() => room.requestParticipants()).thenAnswer((_) async => members);
  }

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({'loginToken': 'owner-test-token'});
    client = MockMatrixClient();
    room = MockRoom();
    users = MockUsers();
    when(() => client.userID).thenReturn(owner);
    when(() => client.accessToken).thenReturn('owner-test-token');
    when(() => client.homeserver)
        .thenReturn(Uri.parse('https://matrix.example.test'));
    final device = MockDeviceKeys();
    when(() => device.isValid).thenReturn(true);
    when(() => device.encryptToDevice).thenReturn(true);
    when(() => device.curve25519Key).thenReturn('test-identity-key');
    final deviceList = DeviceKeysList(bot, client)
      ..outdated = false
      ..deviceKeys = {'agent-device': device};
    when(() => client.userDeviceKeys).thenReturn({bot: deviceList});
    when(() => client.updateUserDeviceKeys(
            additionalUsers: any(named: 'additionalUsers')))
        .thenAnswer((_) async {});
    when(() => room.postLoad()).thenAnswer((_) async {});
    when(() => room.client).thenReturn(client);
    when(() => room.id).thenReturn(roomId);
    when(() => room.name).thenReturn('Grid:Direct:$owner:$bot');
    when(() => room.membership).thenReturn(Membership.join);
    when(() => room.encrypted).thenReturn(true);
    setMembers([owner, bot]);
    when(() => room.getState(agentRoomEvent)).thenReturn(StrippedStateEvent(
        type: agentRoomEvent,
        stateKey: '',
        senderId: owner,
        content: {'id': id, 'owner': owner, 'agent_user_id': bot}));
    row = {
      'id': id,
      'name': 'Home agent',
      'agent_user_id': bot,
      'room_id': roomId,
      'state': 'active',
      'sharing_enabled': true,
      'confirmation_code': '123456',
      'created_at': '2026-12-10T12:00:00Z'
    };
    offline = false;
    removed = false;
    requests = [];
    service = LinkedAgentService(client, baseUrl: 'https://auth.example.test',
        httpClient: MockClient((request) async {
      if (request.url.path.endsWith('/capabilities')) {
        expect(request.headers.containsKey('Authorization'), isFalse);
        return http.Response(
            jsonEncode({
              'version': 1,
              'modules': {
                'agents': {'version': 1, 'enabled': true}
              }
            }),
            200);
      }
      requests.add(request);
      if (offline) throw http.ClientException('offline');
      if (request.method == 'DELETE') removed = true;
      if (request.method == 'PATCH') {
        row['sharing_enabled'] = jsonDecode(request.body)['sharing_enabled'];
      }
      return http.Response(
          jsonEncode(request.method == 'GET'
              ? {
                  'agents': removed ? [] : [row]
                }
              : row),
          200);
    }));
  });
  tearDown(() => service.dispose());

  test('service can be created before Matrix login without resolving a server',
      () async {
    when(() => client.homeserver).thenReturn(null);
    when(() => client.userID).thenReturn(null);
    when(() => client.accessToken).thenReturn(null);
    final signedOut = LinkedAgentService(client);
    await expectLater(signedOut.refresh(), throwsA(isA<StateError>()));
    signedOut.dispose();
  });

  test(
      'self-hosted discovery uses the configured Matrix server without sending credentials',
      () async {
    final seen = <http.Request>[];
    final custom =
        LinkedAgentService(client, httpClient: MockClient((request) async {
      seen.add(request);
      return http.Response('Not found', 404);
    }));
    await expectLater(custom.refresh(), throwsA(isA<StateError>()));
    expect(seen.single.url.toString(),
        'https://matrix.example.test/_grid/v1/capabilities');
    expect(seen.single.headers.containsKey('Authorization'), isFalse);
    expect(seen.single.followRedirects, isFalse);
    custom.dispose();
  });

  test(
      'QR contains only an opaque pairing id and rejects embedded authorities or secrets',
      () {
    expect(parseAgentPairingQr('grid-agent://pair/$id'), id);
    for (final value in [
      'https://pair/$id',
      'grid-agent://attacker/$id',
      'grid-agent://secret@pair/$id',
      'grid-agent://pair:443/$id',
      'grid-agent://pair/$id?secret=abc',
      'grid-agent://pair/$id#abc',
      'grid-agent://pair/$id/extra',
      'grid-agent://pair/short'
    ]) {
      expect(parseAgentPairingQr(value), isNull, reason: value);
    }
  });

  test('agent payload omits battery, charging, heading and speed', () {
    final result = agentLocationPayload({
      'msgtype': 'm.location',
      'body': 'Location',
      'geo_uri': 'geo:40,-73',
      'captured_at': '2026-12-10T12:00:00Z',
      'timestamp': '2026-12-10T12:01:00Z',
      'accuracy': 5,
      'gridv': 2,
      'battery': 99,
      'charging': true,
      'heading': 90,
      'speed': 4,
      'other': 'private'
    });
    expect(
        result.keys,
        unorderedEquals([
          'msgtype',
          'body',
          'geo_uri',
          'captured_at',
          'timestamp',
          'accuracy',
          'gridv'
        ]));
  });

  test(
      'agent rooms never receive avatar keys, avatar requests or map-marker state',
      () async {
    when(() => client.getRoomById(roomId)).thenReturn(room);
    final avatars = AvatarAnnouncementService(client);
    await avatars.announceProfPicToRoom(roomId);
    await avatars.sendAvatarState(roomId);
    await avatars.requestAvatars(roomId);
    final icons = MockIcons();
    expect(
        await MapIconSyncService(client: client, mapIconRepository: icons)
            .sendIconState(roomId),
        isFalse);
    verifyZeroInteractions(icons);
    verifyNever(() => room.sendEvent(any()));
  });

  test('only an approved encrypted two-member room may receive locations',
      () async {
    expect(await canSendLocationToRoom(room, users, service), isTrue);
    verifyNever(() => users.isInSharingWindow(any()));
    expect(requests.single.headers['Authorization'], 'Bearer owner-test-token');
    when(() => room.encrypted).thenReturn(false);
    expect(await service.canShare(room), isFalse);
    when(() => room.encrypted).thenReturn(true);
    setMembers([owner, bot, '@third:test']);
    expect(await service.canShare(room), isFalse);
    setMembers([owner, bot]);
    when(() => room.id).thenReturn('!unapproved:test');
    expect(await service.canShare(room), isFalse);
  });

  test('recovers an older agent marker after it becomes a preloaded state type',
      () async {
    final database = MockDatabase();
    final changes =
        CachedStreamController<({String roomId, StrippedStateEvent state})>();
    addTearDown(changes.close);
    when(() => client.onRoomState).thenReturn(changes);
    when(() => client.database).thenReturn(database);
    when(() => client.importantStateEvents).thenReturn(
        {EventTypes.RoomName, EventTypes.Encryption, agentRoomEvent});
    final restored = Room(
        id: roomId,
        client: client,
        summary: RoomSummary.fromJson(
            {'m.joined_member_count': 2, 'm.invited_member_count': 0}));
    Event state(String type, Map<String, dynamic> content, [String key = '']) =>
        Event.fromJson({
          'type': type,
          'content': content,
          'state_key': key,
          'sender': owner,
          'event_id': '\$fixture',
          'origin_server_ts': 1
        }, restored);
    restored.setState(
        state(EventTypes.RoomName, {'name': 'Grid:Direct:$owner:$bot'}));
    restored.setState(
        state(EventTypes.Encryption, {'algorithm': 'm.megolm.v1.aes-sha2'}));
    final marker =
        state(agentRoomEvent, {'id': id, 'owner': owner, 'agent_user_id': bot});
    final members = [owner, bot]
        .map((id) => state(EventTypes.RoomMember, {'membership': 'join'}, id))
        .toList();
    when(() => database.getUnimportantRoomEventStatesForRoom(any(), restored))
        .thenAnswer((call) async {
      // Matrix leaves existing rows in the non-preloaded box after an upgrade,
      // but postLoad excludes types newly added to importantStateEvents.
      final excluded = call.positionalArguments.first as List<String>;
      return excluded.contains(agentRoomEvent) ? [] : [marker];
    });
    when(() => database.getUsers(restored))
        .thenAnswer((_) async => members.map((e) => e.asUser).toList());

    expect(restored.getState(agentRoomEvent), isNull);
    expect(restored.getParticipants(), isEmpty);
    expect(await canSendLocationToRoom(restored, users, service), isTrue);
    expect(restored.partial, isFalse);
    expect(restored.getParticipants(), hasLength(2));
    verifyNever(() => users.isInSharingWindow(any()));

    // A newly loaded extra member must still block sharing.
    restored.setState(
        state(EventTypes.RoomMember, {'membership': 'join'}, '@extra:test'));
    restored.summary = RoomSummary.fromJson(
        {'m.joined_member_count': 3, 'm.invited_member_count': 0});
    expect(await canSendLocationToRoom(restored, users, service), isFalse);
  });

  test('missing metadata and unavailable consent fail closed', () async {
    offline = true;
    expect(await service.canShare(room), isFalse);
    offline = false;
    when(() => room.getState(agentRoomEvent)).thenReturn(null);
    expect(isAgentRoom(room),
        isTrue); // A bot cannot bypass checks by losing its marker.
    expect(await canSendLocationToRoom(room, users, service), isFalse);
  });

  test(
      'global and home pauses block foreground, requested and background sends',
      () async {
    final prefs = await SharedPreferences.getInstance();
    for (final key in ['incognito_mode', 'paused_at_home']) {
      await prefs.setBool(key, true);
      expect(await canSendLocationToRoom(room, users, service), isFalse);
      await prefs.setBool(key, false);
    }
    expect(await canSendLocationToRoom(room, users, service, paused: true),
        isFalse);
    expect(requests, isEmpty);
  });

  test(
      'offline removal immediately blocks cached approval, survives recreation and retries',
      () async {
    expect(await service.canShare(room), isTrue);
    offline = true;
    await expectLater(service.remove(id), throwsA(isA<http.ClientException>()));
    expect(await service.canShare(room), isFalse);
    final another =
        LinkedAgentService(client, baseUrl: 'https://auth.example.test');
    expect(await another.pendingRemovals(), {id});
    another.dispose();
    offline = false;
    await service.retryPendingChanges();
    expect(await service.pendingRemovals(), isEmpty);
    expect(await service.canShare(room), isFalse);
    expect(removed, isTrue);
  });

  test('failed pause remains blocked and failed resume never grants access',
      () async {
    expect(await service.canShare(room), isTrue);
    offline = true;
    await expectLater(service.setSharing(LinkedAgent.fromJson(row), false),
        throwsA(isA<http.ClientException>()));
    expect(await service.canShare(room), isFalse);
    await expectLater(service.setSharing(LinkedAgent.fromJson(row), true),
        throwsA(isA<http.ClientException>()));
    expect(await service.canShare(room), isFalse);
    offline = false;
    await service.retryPendingChanges();
    expect(row['sharing_enabled'], isFalse);
    expect(await service.canShare(room), isFalse);
    await service.setSharing(LinkedAgent.fromJson(row), true);
    expect(await service.canShare(room), isTrue);
  });

  test('regular contacts still respect sharing windows on the final send check',
      () async {
    when(() => room.getState(agentRoomEvent)).thenReturn(null);
    setMembers([owner, '@friend:test']);
    when(() => users.isInSharingWindow('@friend:test'))
        .thenAnswer((_) async => false);
    expect(await canSendLocationToRoom(room, users, service), isFalse);
    when(() => users.isInSharingWindow('@friend:test'))
        .thenAnswer((_) async => true);
    expect(await canSendLocationToRoom(room, users, service), isTrue);
    expect(requests, isEmpty);
  });

  test(
      'recent sends retain the last 24 hours, migrate the last receipt and deduplicate',
      () async {
    final now = DateTime.now().toUtc();
    final recent = {
      'event_id': 'recent',
      'geo_uri': 'geo:40,-73',
      'sent_at': now.subtract(const Duration(hours: 1)).toIso8601String()
    };
    final old = {
      'event_id': 'old',
      'geo_uri': 'geo:41,-74',
      'sent_at': now.subtract(const Duration(hours: 25)).toIso8601String()
    };
    FlutterSecureStorage.setMockInitialValues({
      'linked_agents:last:$id:$owner': jsonEncode(recent),
      'linked_agents:history:$id:$owner': jsonEncode([old, recent]),
    });
    expect((await service.sentHistory(id)).map((entry) => entry['event_id']),
        ['recent']);
    await service.recordSent(
        id, {'geo_uri': 'geo:42,-75', 'accuracy': 5, 'battery': 99}, 'new');
    final history = await service.sentHistory(id);
    expect(history.map((entry) => entry['event_id']), ['new', 'recent']);
    expect(history.first.containsKey('battery'), isFalse);
    expect((await service.lastSent(id))?['event_id'], 'new');
    await service.remove(id);
    expect(await service.sentHistory(id), isEmpty);
    expect(await service.lastSent(id), isNull);
  });

  test('concurrent confirmed sends are preserved and history is capped at 100',
      () async {
    await Future.wait(List.generate(
        105,
        (index) =>
            service.recordSent(id, {'geo_uri': 'geo:40,-73'}, 'event-$index')));
    final history = await service.sentHistory(id);
    expect(history, hasLength(100));
    expect(history.first['event_id'], 'event-104');
    expect(history.map((entry) => entry['event_id']).toSet(), hasLength(100));
  });

  test('pause during key setup cancels the send before any location leaves',
      () async {
    final encryption = MockEncryption();
    when(() => client.encryption).thenReturn(encryption);
    when(() => client.encryptionEnabled).thenReturn(true);
    final started = Completer<void>(), finish = Completer<void>();
    when(() => encryption.encryptGroupMessagePayload(roomId, any(),
        type: EventTypes.Message)).thenAnswer((_) async {
      started.complete();
      await finish.future;
      return {'ciphertext': 'encrypted'};
    });
    final sending =
        sendLocationWithPolicy(room, users, service, {'msgtype': 'm.location'});
    await started.future;
    await service.setSharing(LinkedAgent.fromJson(row), false);
    finish.complete();
    expect(await sending, isNull);
    verifyNever(() => client.sendMessage(any(), any(), any(), any()));
    verifyNever(() => room.sendEvent(any()));
  });

  test('home entry during agent encryption blocks the final send', () async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('auto_pause_at_home_enabled', true);
    await prefs.setString('home_location', '0,0');
    var now = DateTime.now();
    final guard = LocationSharingGuard(now: () => now);
    LocationUpdate outside() => LocationUpdate(
        latitude: .01,
        longitude: 0,
        accuracy: 10,
        timestamp: now,
        altitude: 0,
        speed: 0,
        heading: 0,
        isMoving: true);
    expect(await guard.allows(outside()), isFalse);
    now = now.add(const Duration(seconds: 30));
    expect(await guard.allows(outside()), isTrue);
    final location = outside();
    final encryption = MockEncryption();
    when(() => client.encryption).thenReturn(encryption);
    when(() => client.encryptionEnabled).thenReturn(true);
    when(() => encryption.encryptGroupMessagePayload(roomId, any(),
        type: EventTypes.Message)).thenAnswer((_) async {
      await guard.onHomeEntry();
      return {'ciphertext': 'encrypted'};
    });
    expect(
        await sendLocationWithPolicy(
            room, users, service, {'msgtype': 'm.location'},
            canShareLocation: () => guard.allows(location)),
        isNull);
    verifyNever(() => client.sendMessage(any(), any(), any(), any()));
  });

  test('headless departure uses fresh evidence despite a stale UI pause',
      () async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('auto_pause_at_home_enabled', true);
    await prefs.setString('home_location', '0,0');
    await prefs.setBool('paused_at_home', true);
    var now = DateTime.now();
    final guard = LocationSharingGuard(now: () => now);
    LocationUpdate outside() => LocationUpdate(
        latitude: .01,
        longitude: 0,
        accuracy: 10,
        timestamp: now,
        altitude: 0,
        speed: 0,
        heading: 0,
        isMoving: true);
    expect(
        await canSendLocationToRoom(room, users, service,
            canShareLocation: () => guard.allows(outside())),
        isFalse);
    now = now.add(const Duration(seconds: 30));
    expect(
        await canSendLocationToRoom(room, users, service,
            canShareLocation: () => guard.allows(outside())),
        isTrue);
    await prefs.setBool('incognito_mode', true);
    expect(
        await canSendLocationToRoom(room, users, service,
            canShareLocation: () => guard.allows(outside())),
        isFalse);
  });

  test(
      'fetches a newly linked agent device before encrypting its first location',
      () async {
    final encryption = MockEncryption();
    when(() => client.encryption).thenReturn(encryption);
    when(() => client.encryptionEnabled).thenReturn(true);
    final deviceList = client.userDeviceKeys[bot]!;
    final published = Map<String, DeviceKeys>.from(deviceList.deviceKeys);
    deviceList.deviceKeys.clear();
    deviceList.outdated = true;
    var refreshed = false;
    when(() => client.updateUserDeviceKeys(additionalUsers: {bot}))
        .thenAnswer((_) async {
      deviceList.deviceKeys = published;
      deviceList.outdated = false;
      refreshed = true;
    });
    when(() => encryption.encryptGroupMessagePayload(roomId, any(),
        type: EventTypes.Message)).thenAnswer((_) async {
      expect(refreshed, isTrue);
      expect(deviceList.deviceKeys, isNotEmpty);
      return {'ciphertext': 'encrypted'};
    });
    when(() => client.generateUniqueTransactionId()).thenReturn('tx1');
    when(() => client.sendMessage(roomId, EventTypes.Encrypted, 'tx1', any()))
        .thenAnswer((_) async => 'event1');
    expect(
        await sendLocationWithPolicy(
            room, users, service, {'msgtype': 'm.location'}),
        'event1');
  });

  test('does not send an undecryptable location when agent keys are missing',
      () async {
    final encryption = MockEncryption();
    when(() => client.encryption).thenReturn(encryption);
    when(() => client.encryptionEnabled).thenReturn(true);
    client.userDeviceKeys[bot]!.deviceKeys.clear();
    await expectLater(
        sendLocationWithPolicy(room, users, service, {'msgtype': 'm.location'}),
        throwsStateError);
    verifyNever(() => encryption.encryptGroupMessagePayload(any(), any(),
        type: any(named: 'type')));
    verifyNever(() => client.sendMessage(any(), any(), any(), any()));
  });

  test('pause during channel recovery cancels encryption and delivery',
      () async {
    final encryption = MockEncryption();
    when(() => client.encryption).thenReturn(encryption);
    when(() => client.encryptionEnabled).thenReturn(true);
    final olm = encryption.olmManager;
    when(() => olm.getOlmSessions(any())).thenAnswer((_) async {
      await service.setSharing(LinkedAgent.fromJson(row), false);
      return [MockOlmSession()];
    });
    expect(
        await sendLocationWithPolicy(
            room, users, service, {'msgtype': 'm.location'}),
        isNull);
    verifyNever(() => encryption.encryptGroupMessagePayload(any(), any(),
        type: any(named: 'type')));
    verifyNever(() => client.sendMessage(any(), any(), any(), any()));
  });

  test('an empty one-time key claim prevents location encryption and delivery',
      () async {
    final encryption = MockEncryption();
    final olm = encryption.olmManager;
    final keys = MockKeyManager();
    when(() => client.encryption).thenReturn(encryption);
    when(() => client.encryptionEnabled).thenReturn(true);
    when(() => encryption.keyManager).thenReturn(keys);
    when(() => keys.loadOutboundGroupSession(roomId)).thenAnswer((_) async {});
    when(() => keys.clearOrUseOutboundGroupSession(roomId, wipe: true))
        .thenAnswer((_) async => true);
    when(() => olm.getOlmSessions(any())).thenAnswer((_) async => []);
    when(() => olm.startOutgoingOlmSessions(any())).thenAnswer((_) async {});
    await expectLater(
        sendLocationWithPolicy(room, users, service, {'msgtype': 'm.location'}),
        throwsStateError);
    verifyNever(() => encryption.encryptGroupMessagePayload(any(), any(),
        type: any(named: 'type')));
    verifyNever(() => client.sendMessage(any(), any(), any(), any()));
  });

  test('pause during device discovery cancels encryption and delivery',
      () async {
    final encryption = MockEncryption();
    when(() => client.encryption).thenReturn(encryption);
    when(() => client.encryptionEnabled).thenReturn(true);
    client.userDeviceKeys[bot]!.outdated = true;
    when(() => client.updateUserDeviceKeys(additionalUsers: {bot}))
        .thenAnswer((_) async {
      client.userDeviceKeys[bot]!.outdated = false;
      await service.setSharing(LinkedAgent.fromJson(row), false);
    });
    expect(
        await sendLocationWithPolicy(
            room, users, service, {'msgtype': 'm.location'}),
        isNull);
    verifyNever(() => encryption.encryptGroupMessagePayload(any(), any(),
        type: any(named: 'type')));
    verifyNever(() => client.sendMessage(any(), any(), any(), any()));
  });

  test(
      'agent send is encrypted, excludes unrelated fields and does not retry inside the SDK queue',
      () async {
    final encryption = MockEncryption();
    when(() => client.encryption).thenReturn(encryption);
    when(() => client.encryptionEnabled).thenReturn(true);
    when(() => client.generateUniqueTransactionId()).thenReturn('tx1');
    when(() => encryption.encryptGroupMessagePayload(roomId, any(),
        type: EventTypes.Message)).thenAnswer((invocation) async {
      expect(invocation.positionalArguments[1],
          {'msgtype': 'm.location', 'geo_uri': 'geo:40,-73'});
      return {'ciphertext': 'encrypted'};
    });
    when(() => client.sendMessage(roomId, EventTypes.Encrypted, 'tx1', any()))
        .thenThrow(StateError('offline'));
    await expectLater(
        sendLocationWithPolicy(room, users, service,
            {'msgtype': 'm.location', 'geo_uri': 'geo:40,-73', 'battery': 99}),
        throwsStateError);
    verify(() => client.sendMessage(roomId, EventTypes.Encrypted, 'tx1', any()))
        .called(1);
    verifyNever(() => client.updateUserDeviceKeys(
        additionalUsers: any(named: 'additionalUsers')));
    verifyNever(() => room.sendEvent(any()));
  });
}
