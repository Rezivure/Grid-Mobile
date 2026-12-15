import 'package:grid_frontend/l10n/l10n.dart';
import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:passkeys/authenticator.dart';
import 'package:passkeys/types.dart';

import 'secure_storage_provider.dart';

/// Use the live Matrix connection, never a cached sign-in preference, before
/// sending its access token to Grid's authentication service.
bool usesGridDeletionServer(Uri? homeserver, String? configuredServer) {
  final configured = Uri.tryParse(configuredServer?.trim() ?? '');
  if (homeserver == null || configured == null) return false;
  String? normalized(Uri uri) {
    if (!uri.hasScheme ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment) {
      return null;
    }
    return uri
        .replace(path: uri.path.replaceFirst(RegExp(r'/+$'), ''))
        .toString();
  }

  final current = normalized(homeserver);
  return current != null && current == normalized(configured);
}

class AccountDeletionException implements Exception {
  const AccountDeletionException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// The server guarantees this grant expired before deletion began.
class DeletionAuthorizationExpired extends AccountDeletionException {
  const DeletionAuthorizationExpired() : super('');

  // A getter keeps this constructor const while the text follows the app
  // language at the moment it is shown.
  @override
  String get message => L10n.current.accountDeletionAuthorizationExpired;
}

class AccountDeletionOptions {
  const AccountDeletionOptions({
    required this.userId,
    required this.methods,
    this.challengeId,
    this.publicKey,
  });

  final String userId;
  final List<String> methods;
  final String? challengeId;
  final Map<String, dynamic>? publicKey;
}

/// A narrow deletion capability. Never put this in preferences, logs, or reports.
class PendingAccountDeletion {
  const PendingAccountDeletion({
    required this.userId,
    required this.operationId,
    required this.token,
    required this.baseUrl,
    this.deleted = false,
  });

  final String userId;
  final String operationId;
  final String token;
  final String baseUrl;
  final bool deleted;

  Map<String, dynamic> toJson() => {
        'user_id': userId,
        'operation_id': operationId,
        'deletion_token': token,
        'base_url': baseUrl,
        'deleted': deleted,
      };

  PendingAccountDeletion confirmed() => PendingAccountDeletion(
        userId: userId,
        operationId: operationId,
        token: token,
        baseUrl: baseUrl,
        deleted: true,
      );
}

class AccountDeletionStore {
  AccountDeletionStore({FlutterSecureStorage? storage})
      : _storage = storage ?? SecureStorageProvider.instance();

  static const key = 'pending_account_deletion';
  final FlutterSecureStorage _storage;

  Future<PendingAccountDeletion?> load() async {
    final raw = await _storage.read(key: key);
    if (raw == null) return null;
    try {
      final data = jsonDecode(raw) as Map<String, dynamic>;
      return PendingAccountDeletion(
        userId: _requiredString(data, 'user_id'),
        operationId: _requiredString(data, 'operation_id'),
        token: _requiredString(data, 'deletion_token'),
        baseUrl: _requiredString(data, 'base_url'),
        deleted: data['deleted'] == true,
      );
    } catch (_) {
      throw AccountDeletionException(
          L10n.current.accountDeletionSavedRequestUnreadable);
    }
  }

  Future<void> save(PendingAccountDeletion pending) =>
      _storage.write(key: key, value: jsonEncode(pending.toJson()));

  Future<void> clear() => _storage.delete(key: key);
}

typedef DeletionPasskeyAuthenticator = Future<Map<String, dynamic>> Function(
  Map<String, dynamic> options,
);

class AccountDeletionService {
  AccountDeletionService({
    required this.userId,
    this.matrixAccessToken,
    String? baseUrl,
    http.Client? client,
    AccountDeletionStore? store,
    DeletionPasskeyAuthenticator? authenticate,
    this.activeUserId,
  })  : baseUrl =
            (baseUrl ?? dotenv.env['GAUTH_URL'] ?? 'https://gauth.mygrid.app')
                .replaceFirst(RegExp(r'/+$'), ''),
        _client = client ?? http.Client(),
        store = store ?? AccountDeletionStore(),
        _authenticate = authenticate ?? _authenticatePasskey;

  final String userId;
  final String? matrixAccessToken;
  final String? Function()? activeUserId;
  final String baseUrl;
  final http.Client _client;
  final AccountDeletionStore store;
  final DeletionPasskeyAuthenticator _authenticate;

  Future<AccountDeletionOptions> options() async {
    final data = await _post('/account/deletion/options', _sessionToken());
    _checkUser(data);
    final methods = (data['methods'] as List?)
            ?.whereType<String>()
            .where((method) => method == 'passkey' || method == 'password')
            .toList() ??
        <String>[];
    return AccountDeletionOptions(
      userId: userId,
      methods: methods,
      challengeId:
          methods.isEmpty ? null : _requiredString(data, 'challenge_id'),
      publicKey: data['public_key'] == null
          ? null
          : Map<String, dynamic>.from(data['public_key'] as Map),
    );
  }

  /// The server chooses the account from the Matrix session, never this body.
  Future<PendingAccountDeletion> authorize(
    AccountDeletionOptions options, {
    required String method,
    String? password,
  }) async {
    _checkActiveAccount();
    if (await store.load() != null) {
      throw AccountDeletionException(
          L10n.current.accountDeletionPendingExists);
    }
    if (options.userId != userId ||
        !options.methods.contains(method) ||
        options.challengeId == null) {
      throw AccountDeletionException(
          L10n.current.accountDeletionVerifyAgain);
    }
    final body = <String, dynamic>{
      'challenge_id': options.challengeId,
      'method': method,
    };
    if (method == 'password') {
      if (password == null || password.isEmpty) {
        throw AccountDeletionException(
          L10n.current.accountDeletionEnterPassword);
      }
      body['password'] = password;
    } else if (method == 'passkey') {
      if (options.publicKey == null) {
        throw AccountDeletionException(
          L10n.current.accountDeletionPasskeyStartFailed);
      }
      try {
        body['credential'] = await _authenticate(options.publicKey!);
      } on PlatformException {
        throw AccountDeletionException(
          L10n.current.accountDeletionPasskeyNotFinished);
      }
    }
    _checkActiveAccount();
    final data =
        await _post('/account/deletion/authorize', _sessionToken(), body);
    _checkUser(data);
    _checkActiveAccount();
    final pending = PendingAccountDeletion(
      userId: userId,
      operationId: _requiredString(data, 'operation_id'),
      token: _requiredString(data, 'deletion_token'),
      baseUrl: baseUrl,
    );
    // If this write fails, do not start deletion: we would lose the ability to
    // retry once Synapse revokes the normal account session.
    await store.save(pending);
    return pending;
  }

  Future<PendingAccountDeletion> complete(
      PendingAccountDeletion pending) async {
    _checkActiveAccount(allowSignedOut: true);
    if (pending.userId != userId || pending.baseUrl != baseUrl) {
      throw AccountDeletionException(
          L10n.current.accountDeletionRequestMismatch);
    }
    if (pending.deleted) return pending;
    final data = await _post('/account/deletion/complete', pending.token);
    _checkUser(data);
    if (data['status'] != 'deleted' ||
        data['operation_id'] != pending.operationId) {
      throw AccountDeletionException(
          L10n.current.accountDeletionConfirmFailed);
    }
    final confirmed = pending.confirmed();
    await store.save(confirmed);
    return confirmed;
  }

  void _checkActiveAccount({bool allowSignedOut = false}) {
    if (activeUserId == null) return;
    final active = activeUserId!();
    if (active != userId && !(allowSignedOut && active == null)) {
      throw AccountDeletionException(
          L10n.current.accountDeletionAccountChanged);
    }
  }

  void _checkUser(Map<String, dynamic> data) {
    if (data['user_id'] != userId) {
      throw AccountDeletionException(
          L10n.current.accountDeletionVerificationMismatch);
    }
  }

  String _sessionToken() {
    if (matrixAccessToken == null || matrixAccessToken!.isEmpty) {
      throw AccountDeletionException(
          L10n.current.accountDeletionSignInToDelete);
    }
    return matrixAccessToken!;
  }

  Future<Map<String, dynamic>> _post(String path, String token,
      [Map<String, dynamic>? body]) async {
    http.Response response;
    try {
      final request = http.Request('POST', Uri.parse('$baseUrl$path'))
        ..followRedirects = false
        ..headers.addAll({
          'Authorization': 'Bearer $token',
          'Content-Type': 'application/json'
        });
      if (body != null) request.body = jsonEncode(body);
      response = await _send(request).timeout(const Duration(seconds: 30));
    } catch (_) {
      throw AccountDeletionException(
          L10n.current.accountDeletionServerUnreachable);
    }
    if (response.statusCode == 404 || response.statusCode == 405) {
      throw AccountDeletionException(
          L10n.current.accountDeletionUnavailable);
    }
    if (path.endsWith('/complete') && response.statusCode == 401) {
      try {
        final body = jsonDecode(response.body) as Map<String, dynamic>;
        final detail = body['detail'];
        if (detail is Map && detail['code'] == 'deletion_token_expired') {
          throw const DeletionAuthorizationExpired();
        }
      } on DeletionAuthorizationExpired {
        rethrow;
      } catch (_) {
        // An unknown or malformed error is not proof that deletion never began.
      }
    }
    if (response.statusCode == 400 ||
        response.statusCode == 401 ||
        response.statusCode == 403) {
      throw AccountDeletionException(path.endsWith('/complete')
          ? L10n.current.accountDeletionResumeFailed
          : L10n.current.accountDeletionVerificationFailed);
    }
    if (response.statusCode == 429) {
      throw AccountDeletionException(
          L10n.current.accountDeletionTooManyAttempts);
    }
    if (response.statusCode != 200) {
      throw AccountDeletionException(
          L10n.current.accountDeletionServerError);
    }
    try {
      return jsonDecode(response.body) as Map<String, dynamic>;
    } catch (_) {
      throw AccountDeletionException(
          L10n.current.accountDeletionBadResponse);
    }
  }

  Future<http.Response> _send(http.Request request) async =>
      http.Response.fromStream(await _client.send(request));

  void close() => _client.close();

  static Future<Map<String, dynamic>> _authenticatePasskey(
      Map<String, dynamic> options) async {
    final request = Map<String, dynamic>.from(options);
    request['userVerification'] = 'required';
    final credentials = request['allowCredentials'];
    if (credentials is List) {
      request['allowCredentials'] = credentials
          .map((credential) => {
                ...Map<String, dynamic>.from(credential as Map),
                'transports': credential['transports'] ?? <String>[],
              })
          .toList();
    }
    final result = await PasskeyAuthenticator().authenticate(
      AuthenticateRequestType.fromJson(request,
          preferImmediatelyAvailableCredentials: false),
    );
    return result.toJson();
  }
}

String _requiredString(Map<String, dynamic> data, String key) {
  final value = data[key];
  if (value is! String || value.isEmpty) {
    throw AccountDeletionException(
          L10n.current.accountDeletionIncompleteResponse);
  }
  return value;
}
