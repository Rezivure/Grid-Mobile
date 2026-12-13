import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:matrix/matrix.dart';

/// Share TLS failure backoff across rooms, which otherwise retry every second.
class MatrixHttpClient extends http.BaseClient {
  MatrixHttpClient({http.Client? inner, DateTime Function()? now})
      : _inner = inner ?? _createClient(),
        _now = now ?? DateTime.now;

  final http.Client _inner;
  final DateTime Function() _now;
  final Map<String, _TlsFailure> _failures = {};
  static const _retryDelay = Duration(seconds: 30);

  static http.Client _createClient() {
    final client = HttpClient();
    client.badCertificateCallback = (certificate, host, port) {
      // Log certificate metadata only; never request paths, tokens or bodies.
      Logs().w('[TLS] Rejected certificate: ${jsonEncode({
            'host': host,
            'port': port,
            'issuer': certificate.issuer,
            'valid_from': certificate.startValidity.toUtc().toIso8601String(),
            'valid_until': certificate.endValidity.toUtc().toIso8601String(),
            'sha256': sha256.convert(certificate.der).toString(),
          })}');
      return false;
    };
    return IOClient(client);
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final origin = request.url.origin;
    final failure = _failures[origin];
    if (failure != null) {
      if (_now().isBefore(failure.retryAt) || failure.probing) {
        throw failure.error;
      }
      // Allow one recovery attempt, even when many rooms retry together.
      failure.probing = true;
    }
    try {
      final response = await _inner.send(request);
      // An older successful request must not clear a newer TLS failure.
      if (identical(_failures[origin], failure)) _failures.remove(origin);
      return response;
    } on HandshakeException catch (error) {
      _failures[origin] = _TlsFailure(error, _now().add(_retryDelay));
      Logs().w('[TLS] Connection to $origin failed; retrying in 30 seconds.');
      rethrow;
    } finally {
      failure?.probing = false;
    }
  }

  @override
  void close() {
    _failures.clear();
    _inner.close();
  }
}

class _TlsFailure {
  _TlsFailure(this.error, this.retryAt);

  final HandshakeException error;
  final DateTime retryAt;
  bool probing = false;
}
