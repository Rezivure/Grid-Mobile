import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:mocktail/mocktail.dart';
import 'package:matrix/matrix.dart';
import 'package:matrix/src/utils/cached_stream_controller.dart';
import 'package:grid_frontend/blocs/contacts/contacts_bloc.dart';
import 'package:grid_frontend/blocs/contacts/contacts_event.dart';
import 'package:grid_frontend/blocs/groups/groups_bloc.dart';
import 'package:grid_frontend/blocs/invitations/invitations_bloc.dart';
import 'package:grid_frontend/blocs/map/map_bloc.dart';
import 'package:grid_frontend/models/grid_user.dart';
import 'package:grid_frontend/models/room.dart' as grid;
import 'package:grid_frontend/models/sharing_preferences.dart';
import 'package:grid_frontend/providers/user_location_provider.dart';
import 'package:grid_frontend/repositories/location_history_repository.dart';
import 'package:grid_frontend/repositories/location_repository.dart';
import 'package:grid_frontend/repositories/room_repository.dart';
import 'package:grid_frontend/repositories/sharing_preferences_repository.dart';
import 'package:grid_frontend/repositories/user_keys_repository.dart';
import 'package:grid_frontend/repositories/user_repository.dart';
import 'package:grid_frontend/services/location/location_update.dart';
import 'package:grid_frontend/services/location_manager.dart';
import 'package:grid_frontend/services/message_processor.dart';
import 'package:grid_frontend/services/room_service.dart';
import 'package:grid_frontend/services/sync_manager.dart';
import 'package:grid_frontend/services/user_service.dart';

class MockClient extends Mock implements Client {}

class MockRoom extends Mock implements Room {}

class MockUser extends Mock implements User {}

class MockEvent extends Mock implements Event {}

class MockUserRepository extends Mock implements UserRepository {}

class MockRoomRepository extends Mock implements RoomRepository {}

class MockLocationRepository extends Mock implements LocationRepository {}

class MockHistoryRepository extends Mock implements LocationHistoryRepository {}

class MockKeysRepository extends Mock implements UserKeysRepository {}

class MockSharingRepository extends Mock
    implements SharingPreferencesRepository {}

class MockLocationManager extends Mock implements LocationManager {}

class MockUserService extends Mock implements UserService {}

class MockRoomService extends Mock implements RoomService {}

class MockMessageProcessor extends Mock implements MessageProcessor {}

class MockMapBloc extends Mock implements MapBloc {}

class MockContactsBloc extends Mock implements ContactsBloc {}

class MockGroupsBloc extends Mock implements GroupsBloc {}

class MockInvitationsBloc extends Mock implements InvitationsBloc {}

class MockLocationProvider extends Mock implements UserLocationProvider {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const roomId = '!direct:example.org';
  const me = '@me:example.org';
  const peer = '@peer:example.org';
  const roomName = 'Grid:Direct:$me:$peer';
  late MockClient client;
  late MockRoom room;
  late MockUser ownMember;
  late MockUser peerMember;
  late MockUserRepository users;
  late MockRoomRepository rooms;
  late MockSharingRepository sharing;
  late MockContactsBloc contacts;
  late MockMessageProcessor processor;
  late SyncManager manager;
  late RoomService service;
  late CachedStreamController<SyncUpdate> sync;

  setUpAll(() {
    registerFallbackValue(Duration.zero);
    registerFallbackValue(GridUser(userId: peer, lastSeen: ''));
    registerFallbackValue(grid.Room(
      roomId: roomId,
      name: roomName,
      isGroup: false,
      lastActivity: '',
      members: [me, peer],
      expirationTimestamp: 0,
    ));
    registerFallbackValue(SharingPreferences(
      targetId: peer,
      targetType: 'user',
      activeSharing: true,
    ));
    registerFallbackValue(RefreshContacts());
    registerFallbackValue(MatrixEvent(
        type: EventTypes.RoomMember,
        content: {},
        senderId: peer,
        eventId: '',
        originServerTs: DateTime(2026)));
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({
      'nudge_locreq_$peer': DateTime.now().millisecondsSinceEpoch,
    });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (_) async => null,
    );
    client = MockClient();
    room = MockRoom();
    ownMember = MockUser();
    peerMember = MockUser();
    users = MockUserRepository();
    rooms = MockRoomRepository();
    sharing = MockSharingRepository();
    contacts = MockContactsBloc();
    processor = MockMessageProcessor();
    sync = CachedStreamController<SyncUpdate>();
    final locations = MockLocationRepository();
    final locationManager = MockLocationManager();
    when(() => locationManager.locationStream)
        .thenAnswer((_) => const Stream<LocationUpdate>.empty());
    when(() => client.userID).thenReturn(me);
    when(() => client.getRoomById(roomId)).thenReturn(room);
    when(() => client.rooms).thenReturn([room]);
    when(() => client.onSync).thenReturn(sync);
    when(() => client.syncPending).thenReturn(false);
    when(() => client.sync(
          since: any(named: 'since'),
          timeout: any(named: 'timeout'),
          setPresence: any(named: 'setPresence'),
        )).thenAnswer((_) async => SyncUpdate(nextBatch: ''));
    when(() => client.joinRoom(roomId)).thenAnswer((_) async => roomId);
    when(() => client.getUserProfile(any(), timeout: any(named: 'timeout')))
        .thenThrow(Exception('Profile lookup unavailable'));
    when(() => room.id).thenReturn(roomId);
    when(() => room.name).thenReturn(roomName);
    when(() => room.membership).thenReturn(Membership.join);
    when(() => room.getParticipants()).thenReturn([ownMember]);
    when(() => room.requestParticipants())
        .thenAnswer((_) async => [ownMember, peerMember]);
    when(() => ownMember.id).thenReturn(me);
    when(() => ownMember.membership).thenReturn(Membership.join);
    when(() => peerMember.id).thenReturn(peer);
    when(() => peerMember.membership).thenReturn(Membership.join);
    when(() => peerMember.displayName).thenReturn('Peer');
    when(() => rooms.getRoomById(roomId)).thenAnswer((_) async => grid.Room(
          roomId: roomId,
          name: roomName,
          isGroup: false,
          lastActivity: '',
          members: [me, peer],
          expirationTimestamp: 0,
        ));
    when(() => rooms.getRoomParticipants(roomId))
        .thenAnswer((_) async => [me, peer]);
    when(() => rooms.updateRoom(any())).thenAnswer((_) async {});
    when(() => rooms.insertRoom(any())).thenAnswer((_) async {});
    when(() => rooms.insertRoomParticipant(any(), any()))
        .thenAnswer((_) async {});
    when(() => users.getUserById(any())).thenAnswer((_) async => null);
    when(() => users.insertUser(any())).thenAnswer((_) async {});
    when(() => users.insertUserRelationship(
          any(),
          any(),
          any(),
          membershipStatus: any(named: 'membershipStatus'),
        )).thenAnswer((_) async {});
    when(() => sharing.getSharingPreferences(any(), any()))
        .thenAnswer((_) async => SharingPreferences(
              targetId: peer,
              targetType: 'user',
              activeSharing: false,
            ));
    when(() => processor.processEvent(any(), any()))
        .thenAnswer((_) async => null);
    service = RoomService(
        client,
        MockUserService(),
        users,
        MockKeysRepository(),
        rooms,
        locations,
        MockHistoryRepository(),
        sharing,
        locationManager);
    manager = SyncManager(
        client,
        processor,
        rooms,
        users,
        MockRoomService(),
        MockMapBloc(),
        contacts,
        locations,
        MockGroupsBloc(),
        MockLocationProvider(),
        sharing,
        MockInvitationsBloc());
  });

  tearDown(() async {
    service.dispose();
    manager.dispose();
    await sync.close();
  });

  test('accept succeeds before the joined room reaches sync', () async {
    when(() => client.getRoomById(roomId)).thenReturn(null);
    expect(await service.acceptInvitation(roomId), isTrue);
    verifyNever(() => client.leaveRoom(any()));
  });

  test('accept does not leave a room whose peer is not loaded yet', () async {
    expect(await service.acceptInvitation(roomId), isTrue);
    verifyNever(() => client.leaveRoom(any()));
    verifyNever(() => room.leave());
  });

  test('a rejected server join still reports failure', () async {
    when(() => client.joinRoom(roomId)).thenThrow(Exception('Forbidden'));
    expect(await service.acceptInvitation(roomId), isFalse);
  });

  test(
      'accepted invite stays successful when member loading is temporarily unavailable',
      () async {
    when(() => manager.roomService.acceptInvitation(roomId))
        .thenAnswer((_) async => true);
    when(() => room.requestParticipants()).thenThrow(Exception('Offline'));
    when(() => room.membership).thenReturn(Membership.invite);
    await expectLater(manager.acceptInviteAndSync(roomId), completes);
    verifyNever(() => room.leave());
  });

  test('own joined membership does not depend on lazy member state', () async {
    when(() => room.membership).thenReturn(Membership.join);
    expect(await service.getUserRoomMembership(roomId, me), 'join');
    verifyNever(() => client.getRoomStateWithKey(any(), any(), any()));
  });

  test('a missing direct room can confirm the owner already left', () async {
    when(() => client.getRoomById(roomId)).thenReturn(null);
    when(() => client.getRoomStateWithKey(roomId, EventTypes.RoomMember, me))
        .thenAnswer((_) async => {'membership': 'leave'});
    expect(await service.getUserRoomMembership(roomId, me), 'leave');
  });

  test('unavailable room membership stays unknown, never a fabricated leave', () async {
    when(() => client.getRoomById(roomId)).thenReturn(null);
    when(() => client.getRoomStateWithKey(roomId, EventTypes.RoomMember, me))
        .thenThrow(Exception('Offline'));
    expect(await service.getUserRoomMembership(roomId, me), isNull);
  });

  test('a newly synced join wins over an older membership response', () async {
    when(() => client.getRoomById(roomId)).thenReturn(null);
    when(() => room.membership).thenReturn(Membership.join);
    when(() => client.getRoomStateWithKey(roomId, EventTypes.RoomMember, me))
        .thenAnswer((_) async {
      when(() => client.getRoomById(roomId)).thenReturn(room);
      return {'membership': 'leave'};
    });
    expect(await service.getUserRoomMembership(roomId, me), 'join');
  });

  test('missing member state remains unknown rather than a fabricated invite',
      () async {
    expect(await service.getUserRoomMembership(roomId, peer), isNull);
  });

  test(
      'direct room loads omitted peer and keeps contact when profile lookup fails',
      () async {
    await manager.processJoinedRoom(room);
    verify(() => room.requestParticipants()).called(1);
    verify(() => users.insertUserRelationship(peer, roomId, true,
        membershipStatus: 'join')).called(1);
    final saved =
        verify(() => users.insertUser(captureAny())).captured.cast<GridUser>();
    expect(
        saved.singleWhere((user) => user.userId == peer).displayName, 'Peer');
    verify(() => contacts.add(any(that: isA<RefreshContacts>()))).called(1);
    final savedRoom = verify(() => rooms.updateRoom(captureAny()))
        .captured
        .single as grid.Room;
    expect(savedRoom.members, contains(peer));
  });

  test('failed member load leaves saved contacts untouched', () async {
    when(() => room.requestParticipants()).thenThrow(Exception('Offline'));
    await expectLater(manager.processJoinedRoom(room), throwsException);
    verifyNever(() => rooms.updateRoom(any()));
    verifyNever(() => users.removeUserRelationship(any(), any()));
  });

  test('initial room processing continues after a member-fetch failure',
      () async {
    final unavailable = MockRoom();
    const unavailableId = '!unavailable:example.org';
    when(() => unavailable.id).thenReturn(unavailableId);
    when(() => unavailable.name).thenReturn(roomName);
    when(() => unavailable.membership).thenReturn(Membership.join);
    when(() => unavailable.requestParticipants())
        .thenThrow(Exception('Offline'));
    when(() => rooms.getRoomById(unavailableId)).thenAnswer((_) async => null);
    for (final initialRoom in [unavailable, room]) {
      await manager.initialProcessRoom(initialRoom);
    }
    verify(() => users.insertUserRelationship(peer, roomId, true,
        membershipStatus: 'join')).called(1);
    verifyNever(() => users.removeUserRelationship(any(), unavailableId));
    verifyNever(() => rooms.deleteRoom(unavailableId));
  });

  test('historical leave cannot remove a contact with newer joined state',
      () async {
    final current = MockEvent();
    when(() => current.eventId).thenReturn(r'$new-join');
    when(() => current.originServerTs)
        .thenReturn(DateTime.fromMillisecondsSinceEpoch(1000));
    when(() => room.getState(EventTypes.RoomMember, peer)).thenReturn(current);
    final processed = Completer<void>();
    when(() => processor.processEvent(any(), any())).thenAnswer((_) async {
      processed.complete();
      return null;
    });
    await manager.startSync();
    sync.add(SyncUpdate.fromJson({
      'next_batch': '',
      'rooms': {
        'join': {
          roomId: {
            'timeline': {
              'events': [
                {
                  'type': 'm.room.member',
                  'state_key': peer,
                  'sender': peer,
                  'event_id': r'$old-leave',
                  'origin_server_ts': 0,
                  'content': {'membership': 'leave'},
                }
              ]
            },
          }
        }
      },
    }));
    await processed.future.timeout(const Duration(seconds: 2));
    verifyNever(() => users.removeContact(peer));
    verifyNever(() => rooms.deleteRoom(roomId));
  });

  test('cleanup preserves direct rooms with lazy-loaded peers', () async {
    when(() => client.isLogged()).thenReturn(true);
    when(() => client.prevBatch).thenReturn('already-synced');
    await service.cleanRooms();
    verify(() => room.requestParticipants()).called(1);
    verifyNever(() => room.leave());
    verifyNever(() => client.forgetRoom(any()));
  });

  test('cleanup skips a room when its full member list cannot load', () async {
    when(() => client.isLogged()).thenReturn(true);
    when(() => client.prevBatch).thenReturn('already-synced');
    when(() => room.requestParticipants()).thenThrow(Exception('Offline'));
    await service.cleanRooms();
    verifyNever(() => room.leave());
    verifyNever(() => client.forgetRoom(any()));
  });

  test('a new room with only timeline state creates the missing contact',
      () async {
    grid.Room? savedRoom;
    final processed = Completer<void>();
    when(() => rooms.getRoomById(roomId)).thenAnswer((_) async => savedRoom);
    when(() => rooms.insertRoom(any())).thenAnswer((invocation) async {
      savedRoom = invocation.positionalArguments.single as grid.Room;
    });
    when(() => rooms.getRoomParticipants(roomId)).thenAnswer((_) async => []);
    when(() => processor.processEvent(any(), any())).thenAnswer((_) async {
      processed.complete();
      return null;
    });
    await manager.startSync();
    sync.add(SyncUpdate.fromJson({
      'next_batch': '',
      'rooms': {
        'join': {
          roomId: {
            'timeline': {
              'events': [
                {
                  'type': 'm.room.member',
                  'state_key': me,
                  'sender': me,
                  'event_id': r'$own-join',
                  'origin_server_ts': 0,
                  'content': {'membership': 'join'},
                }
              ]
            },
          }
        }
      },
    }));
    await processed.future.timeout(const Duration(seconds: 2));
    expect(savedRoom?.members, contains(peer));
    verify(() => users.insertUserRelationship(peer, roomId, true,
        membershipStatus: 'join')).called(1);
  });

  test('timeline-only join updates a saved pending relationship', () async {
    final processed = Completer<void>();
    when(() => processor.processEvent(any(), any())).thenAnswer((_) async {
      processed.complete();
      return null;
    });
    await manager.startSync();
    sync.add(SyncUpdate.fromJson({
      'next_batch': '',
      'rooms': {
        'join': {
          roomId: {
            'timeline': {
              'events': [
                {
                  'type': 'm.room.member',
                  'state_key': peer,
                  'sender': peer,
                  'event_id': r'$join',
                  'origin_server_ts': 0,
                  'content': {'membership': 'join', 'displayname': 'Peer'},
                  'prev_content': {'membership': 'invite'},
                }
              ]
            },
          }
        }
      },
    }));
    await processed.future.timeout(const Duration(seconds: 2));
    verify(() => users.insertUserRelationship(peer, roomId, true,
        membershipStatus: 'join')).called(1);
    await Future<void>.delayed(Duration.zero);
    verify(() => contacts.add(any(that: isA<RefreshContacts>()))).called(1);
    verifyNever(
        () => client.getUserProfile(peer, timeout: any(named: 'timeout')));
  });
}
