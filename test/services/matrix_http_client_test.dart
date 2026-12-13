import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:grid_frontend/services/matrix_http_client.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:matrix/matrix.dart';
import 'package:mocktail/mocktail.dart';

class _MockHttpClient extends Mock implements HttpClient {}

class _MockCertificate extends Mock implements X509Certificate {}

void main() {
  final matrix = Uri.parse('https://matrix.example.test');
  const tlsError = HandshakeException('CERTIFICATE_VERIFY_FAILED');
  late DateTime now;

  setUp(() => now = DateTime.utc(2026));

  test('failed rooms share a cooldown and recover with one probe', () async {
    var attempts = 0;
    final recovery = Completer<http.Response>();
    final client = MatrixHttpClient(
      now: () => now,
      inner: MockClient((_) async {
        attempts++;
        if (attempts == 1) throw tlsError;
        if (attempts == 2) return recovery.future;
        return http.Response('{}', 200);
      }),
    );
    addTearDown(client.close);

    await expectLater(client.get(matrix), throwsA(same(tlsError)));
    for (var second = 1; second < 30; second++) {
      now = now.add(const Duration(seconds: 1));
      await Future.wait(List.generate(10, (room) {
        return expectLater(
          client.put(matrix.resolve('/rooms/$room/send')),
          throwsA(same(tlsError)),
        );
      }));
    }
    expect(attempts, 1);

    now = now.add(const Duration(seconds: 1));
    final probe = client.get(matrix);
    await expectLater(client.get(matrix), throwsA(same(tlsError)));
    recovery.complete(http.Response('{}', 200));
    expect((await probe).statusCode, 200);
    expect(attempts, 2);
    expect((await client.get(matrix)).statusCode, 200);
    expect(attempts, 3);
  });

  test('a failed probe starts a new cooldown', () async {
    var attempts = 0;
    final client = MatrixHttpClient(
      now: () => now,
      inner: MockClient((_) async {
        attempts++;
        throw tlsError;
      }),
    );
    addTearDown(client.close);

    await expectLater(client.get(matrix), throwsA(same(tlsError)));
    now = now.add(const Duration(seconds: 30));
    await expectLater(client.get(matrix), throwsA(same(tlsError)));
    now = now.add(const Duration(seconds: 29));
    await expectLater(client.get(matrix), throwsA(same(tlsError)));
    expect(attempts, 2);
  });

  test('an older successful request cannot clear a TLS failure', () async {
    var attempts = 0;
    final older = Completer<http.Response>();
    final client = MatrixHttpClient(
      now: () => now,
      inner: MockClient((_) async {
        attempts++;
        if (attempts == 1) return older.future;
        throw tlsError;
      }),
    );
    addTearDown(client.close);

    final pending = client.get(matrix);
    await Future<void>.delayed(Duration.zero);
    await expectLater(client.get(matrix), throwsA(same(tlsError)));
    older.complete(http.Response('{}', 200));
    await pending;
    await expectLater(client.get(matrix), throwsA(same(tlsError)));
    expect(attempts, 2);
  });

  test('TLS backoff does not block another server or port', () async {
    var attempts = 0;
    final client = MatrixHttpClient(
      inner: MockClient((request) async {
        attempts++;
        if (request.url.origin == matrix.origin) throw tlsError;
        return http.Response('{}', 200);
      }),
    );
    addTearDown(client.close);

    await expectLater(client.get(matrix), throwsA(same(tlsError)));
    expect(
        (await client.get(Uri.parse('https://other.example.test'))).statusCode,
        200);
    expect((await client.get(matrix.replace(port: 8448))).statusCode, 200);
    expect(attempts, 3);
  });

  test('ordinary network errors and HTTP responses keep existing behavior',
      () async {
    var attempts = 0;
    final client = MatrixHttpClient(
      inner: MockClient((_) async {
        attempts++;
        if (attempts == 1) throw const SocketException('Offline');
        if (attempts == 2) return http.Response('{}', 429);
        return http.Response('{}', 200);
      }),
    );
    addTearDown(client.close);

    await expectLater(client.get(matrix), throwsA(isA<SocketException>()));
    expect((await client.get(matrix)).statusCode, 429);
    expect((await client.get(matrix)).statusCode, 200);
    expect(attempts, 3);
  });

  test('logs rejected certificate metadata and still rejects the certificate',
      () {
    final transport = _MockHttpClient();
    final certificate = _MockCertificate();
    bool Function(X509Certificate, String, int)? checkCertificate;
    when(() => transport.badCertificateCallback = any())
        .thenAnswer((invocation) {
      checkCertificate = invocation.positionalArguments.single as bool Function(
          X509Certificate, String, int);
      return null;
    });
    when(() => certificate.issuer).thenReturn('CN=Test CA\nline break');
    when(() => certificate.startValidity).thenReturn(DateTime.utc(2026));
    when(() => certificate.endValidity).thenReturn(DateTime.utc(2027));
    when(() => certificate.der).thenReturn(Uint8List.fromList([1, 2, 3]));

    HttpOverrides.runZoned(() {
      final client = MatrixHttpClient();
      expect(
          checkCertificate!(certificate, 'matrix.example.test', 443), isFalse);
      final log = Logs().outputEvents.last.title;
      expect(log, contains('"host":"matrix.example.test"'));
      expect(log, contains('"issuer":"CN=Test CA\\nline break"'));
      expect(log, contains('"sha256":'));
      expect(log, isNot(contains('\n')));
      client.close();
    }, createHttpClient: (_) => transport);
    verify(() => transport.close(force: true)).called(1);
  });
}
