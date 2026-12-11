import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mocktail/mocktail.dart';
import 'package:grid_frontend/services/account_deletion_service.dart';
import 'package:grid_frontend/services/account_deletion_cleanup.dart';

class MemoryDeletionStore extends AccountDeletionStore {
  PendingAccountDeletion? pending;
  bool failWrite = false;
  @override
  Future<PendingAccountDeletion?> load() async => pending;
  @override
  Future<void> save(PendingAccountDeletion value) async {
    if (failWrite) throw PlatformException(code: 'locked');
    pending = value;
  }

  @override
  Future<void> clear() async {
    pending = null;
  }
}

class MockSecureStorage extends Mock implements FlutterSecureStorage {}

const user = '@alice:matrix.example';
const base = 'https://auth.example';
const pending = PendingAccountDeletion(
  userId: user,
  operationId: 'op-1',
  token: 'delete-capability',
  baseUrl: base,
);
const options = AccountDeletionOptions(
  userId: user,
  methods: ['password', 'passkey'],
  challengeId: 'challenge-1',
  publicKey: {'challenge': 'test', 'rpId': 'auth.example'},
);
http.Response response(Map<String, dynamic> body, [int status = 200]) =>
    http.Response(jsonEncode(body), status);
Map<String, dynamic> authorized({String userId = user}) => {
      'user_id': userId,
      'operation_id': 'op-1',
      'deletion_token': 'delete-capability',
    };
Map<String, dynamic> deleted(
        {String userId = user, String operation = 'op-1'}) =>
    {
      'user_id': userId,
      'operation_id': operation,
      'status': 'deleted',
    };

void main() {
  late MemoryDeletionStore store;
  setUp(() {
    store = MemoryDeletionStore();
  });

  AccountDeletionService service(
    http.Client client, {
    String? token = 'matrix-token',
    String? Function()? activeUserId,
    DeletionPasskeyAuthenticator? authenticate,
    String userId = user,
    String url = base,
  }) =>
      AccountDeletionService(
        userId: userId,
        matrixAccessToken: token,
        baseUrl: url,
        client: client,
        store: store,
        activeUserId: activeUserId,
        authenticate: authenticate,
      );

  test('password proof is bound to session; token is saved before deletion',
      () async {
    final calls = <String>[];
    final api = service(MockClient((request) async {
      calls.add(request.url.path);
      expect(request.followRedirects, isFalse);
      if (request.url.path.endsWith('/authorize')) {
        expect(request.headers['Authorization'], 'Bearer matrix-token');
        expect(jsonDecode(request.body), {
          'challenge_id': 'challenge-1',
          'method': 'password',
          'password': ' spaces stay ',
        });
        return response(authorized());
      }
      expect(store.pending?.token, 'delete-capability');
      expect(request.headers['Authorization'], 'Bearer delete-capability');
      expect(request.body, isEmpty);
      return response(deleted());
    }));
    final request = await api.authorize(options,
        method: 'password', password: ' spaces stay ');
    expect(calls, ['/account/deletion/authorize']);
    expect(request.deleted, isFalse);
    expect((await api.complete(request)).deleted, isTrue);
    expect(store.pending?.deleted, isTrue);
  });

  test('passkey uses deletion challenge, not a general sign-in JWT', () async {
    final api = service(MockClient((request) async {
      final body = jsonDecode(request.body) as Map;
      expect(
          body.keys, unorderedEquals(['challenge_id', 'method', 'credential']));
      expect(body['credential'], {'id': 'signed-passkey'});
      return response(authorized());
    }), authenticate: (publicKey) async {
      expect(publicKey, options.publicKey);
      return {'id': 'signed-passkey'};
    });
    await api.authorize(options, method: 'passkey');
    expect(store.pending, isNotNull);
  });

  test('canceled passkey never authorizes or starts deletion', () async {
    var calls = 0;
    final api = service(MockClient((_) async {
      calls++;
      return response(authorized());
    }), authenticate: (_) async => throw PlatformException(code: 'canceled'));
    await expectLater(api.authorize(options, method: 'passkey'),
        throwsA(isA<AccountDeletionException>()));
    expect(calls, 0);
    expect(store.pending, isNull);
  });

  test('secure storage failure prevents starting deletion', () async {
    store.failWrite = true;
    final calls = <String>[];
    final api = service(MockClient((request) async {
      calls.add(request.url.path);
      return response(authorized());
    }));
    await expectLater(
        api.authorize(options, method: 'password', password: 'secret'),
        throwsA(isA<PlatformException>()));
    expect(calls, ['/account/deletion/authorize']);
    expect(store.pending, isNull);
  });

  test('wrong password does not create a pending deletion', () async {
    final api =
        service(MockClient((_) async => response({'detail': 'wrong'}, 401)));
    await expectLater(
        api.authorize(options, method: 'password', password: 'wrong'),
        throwsA(isA<AccountDeletionException>()));
    expect(store.pending, isNull);
  });

  test('missing backend endpoint cannot look like success', () async {
    final api = service(MockClient((_) async => response({}, 404)));
    await expectLater(api.options(), throwsA(isA<AccountDeletionException>()));
    expect(store.pending, isNull);
  });

  test('legacy phone account with no current proof gets no invented method',
      () async {
    final api = service(
        MockClient((_) async => response({'user_id': user, 'methods': []})));
    expect((await api.options()).methods, isEmpty);
  });

  test('another user in options or authorization response is rejected',
      () async {
    final api = service(MockClient(
        (_) async => response(authorized(userId: '@bob:matrix.example'))));
    await expectLater(api.options(), throwsA(isA<AccountDeletionException>()));
    await expectLater(
        api.authorize(options, method: 'password', password: 'secret'),
        throwsA(isA<AccountDeletionException>()));
    expect(store.pending, isNull);
  });

  test('account switch during passkey prompt prevents authorization', () async {
    String? active = user;
    var calls = 0;
    final api = service(
        MockClient((_) async {
          calls++;
          return response(authorized());
        }),
        activeUserId: () => active,
        authenticate: (_) async {
          active = '@bob:matrix.example';
          return {'id': 'assertion'};
        });
    await expectLater(api.authorize(options, method: 'passkey'),
        throwsA(isA<AccountDeletionException>()));
    expect(calls, 0);
  });

  test('a saved deletion cannot be replaced by a new authorization', () async {
    store.pending = pending;
    var calls = 0;
    final api = service(MockClient((_) async {
      calls++;
      return response(authorized());
    }));
    await expectLater(
        api.authorize(options, method: 'password', password: 'secret'),
        throwsA(isA<AccountDeletionException>()));
    expect(calls, 0);
    expect(store.pending, same(pending));
  });

  test('lost deletion response can resume after Matrix logout and restart',
      () async {
    store.pending = pending;
    final original = service(
        MockClient((_) async => throw http.ClientException('connection lost')));
    await expectLater(
        original.complete(pending), throwsA(isA<AccountDeletionException>()));
    expect(store.pending?.deleted, isFalse);
    final restarted = service(MockClient((request) async {
      expect(request.headers['Authorization'], 'Bearer delete-capability');
      expect(request.url.path, '/account/deletion/complete');
      return response(deleted());
    }), token: null, activeUserId: () => null);
    expect((await restarted.complete((await store.load())!)).deleted, isTrue);
  });

  test('pending retry does not cross accounts or servers', () async {
    var calls = 0;
    final client = MockClient((_) async {
      calls++;
      return response(deleted());
    });
    await expectLater(
        service(client, userId: '@bob:matrix.example').complete(pending),
        throwsA(isA<AccountDeletionException>()));
    await expectLater(
        service(client, url: 'https://other.example').complete(pending),
        throwsA(isA<AccountDeletionException>()));
    await expectLater(
        service(client, activeUserId: () => '@bob:matrix.example')
            .complete(pending),
        throwsA(isA<AccountDeletionException>()));
    expect(calls, 0);
  });

  test('partial failure retains token and does not record deleted', () async {
    store.pending = pending;
    final api =
        service(MockClient((_) async => response({'status': 'pending'}, 503)));
    await expectLater(
        api.complete(pending), throwsA(isA<AccountDeletionException>()));
    expect(store.pending, same(pending));
  });

  test('receipt must match account, operation, and completed status', () async {
    for (final body in [
      deleted(userId: '@bob:matrix.example'),
      deleted(operation: 'op-other'),
      {'user_id': user, 'operation_id': 'op-1', 'status': 'pending'}
    ]) {
      store.pending = pending;
      final api = service(MockClient((_) async => response(body)));
      await expectLater(
          api.complete(pending), throwsA(isA<AccountDeletionException>()));
      expect(store.pending?.deleted, isFalse);
    }
  });

  test('confirmed receipt permits cleanup retry without another server request',
      () async {
    var calls = 0;
    final api = service(MockClient((_) async {
      calls++;
      return response({});
    }), token: null);
    expect((await api.complete(pending.confirmed())).deleted, isTrue);
    expect(calls, 0);
  });

  test('secure pending record survives a new store instance', () async {
    final storage = MockSecureStorage();
    String? value;
    when(() => storage.write(
        key: AccountDeletionStore.key,
        value: any(named: 'value'))).thenAnswer((invocation) async {
      value = invocation.namedArguments[#value] as String;
    });
    when(() => storage.read(key: AccountDeletionStore.key))
        .thenAnswer((_) async => value);
    await AccountDeletionStore(storage: storage).save(pending);
    final restored = await AccountDeletionStore(storage: storage).load();
    expect(restored?.userId, user);
    expect(restored?.token, 'delete-capability');
    expect(restored?.baseUrl, base);
  });

  test('only the explicit unused-grant expiry permits fresh verification',
      () async {
    store.pending = pending;
    final api = service(MockClient((_) async => response({
          'detail': {
            'code': 'deletion_token_expired',
            'message': 'Verify again.'
          },
        }, 401)));
    await expectLater(
        api.complete(pending), throwsA(isA<DeletionAuthorizationExpired>()));
    expect(store.pending, same(pending));

    final invalid = service(MockClient((_) async => response({
          'detail': {'code': 'invalid_token'},
        }, 401)));
    await expectLater(
        invalid.complete(pending),
        throwsA(
          isA<AccountDeletionException>().having(
              (error) => error is DeletionAuthorizationExpired,
              'expired',
              false),
        ));
    expect(store.pending, same(pending));
  });

  test('deletion server selection uses the actual normalized homeserver', () {
    // A cached serverType=default must not authorize another server's bearer.
    expect(
        usesGridDeletionServer(
            Uri.parse('https://custom.example'), 'https://matrix.example/'),
        isFalse);
    expect(
        usesGridDeletionServer(
            Uri.parse('https://matrix.example/'), 'https://matrix.example'),
        isTrue);
    expect(
        usesGridDeletionServer(
            Uri.parse('https://matrix.example:8448'), 'https://matrix.example'),
        isFalse);
    expect(
        usesGridDeletionServer(
            Uri.parse('http://matrix.example'), 'https://matrix.example'),
        isFalse);
    expect(usesGridDeletionServer(null, null), isFalse);
  });

  test('device cleanup continues clearing credentials if an earlier step fails',
      () async {
    final cleared = <String>[];
    final cleanup =
        AccountDeletionCleanup(userId: user, activeUserId: () => user, steps: [
      () async => throw Exception('tracking stop failed'),
      () async {
        cleared.add('credentials');
      },
      () async {
        cleared.add('local data');
      },
    ]);
    await expectLater(cleanup.run(), throwsA(isA<AccountDeletionException>()));
    expect(cleared, ['credentials', 'local data']);
  });

  test('device cleanup cannot clear a newly signed-in account', () async {
    var cleared = false;
    final cleanup = AccountDeletionCleanup(
        userId: user,
        activeUserId: () => '@bob:matrix.example',
        steps: [
          () async {
            cleared = true;
          },
        ]);
    await expectLater(cleanup.run(), throwsA(isA<AccountDeletionException>()));
    expect(cleared, isFalse);
  });
}
