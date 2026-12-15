import 'package:grid_frontend/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:matrix/matrix.dart';
import 'package:provider/provider.dart';

import '../../services/account_deletion_cleanup.dart';
import '../../services/account_deletion_service.dart';
import '../../services/sync_manager.dart';
import '../../styles/grid_colors.dart';

Widget buildAccountDeletionScreen(BuildContext context,
    {PendingAccountDeletion? pending}) {
  final client = context.read<Client>();
  if (client.userID != null &&
      !usesGridDeletionServer(
          client.homeserver, dotenv.env['MATRIX_SERVER_URL'])) {
    throw AccountDeletionException(
        context.l10n.accountDeletionDifferentServer);
  }
  final userId = pending?.userId ?? client.userID!;
  final cleanup = AccountDeletionCleanup.fromContext(context, userId);
  return AccountDeletionScreen(
    service: AccountDeletionService(
      userId: userId,
      matrixAccessToken: client.accessToken,
      activeUserId: () => client.userID,
    ),
    clearLocalData: cleanup.run,
    syncManager: context.read<SyncManager>(),
  );
}

class AccountDeletionScreen extends StatefulWidget {
  const AccountDeletionScreen({
    super.key,
    required this.service,
    required this.clearLocalData,
    this.syncManager,
    this.onFinished,
  });

  final AccountDeletionService service;
  final Future<void> Function() clearLocalData;
  final SyncManager? syncManager;
  final VoidCallback? onFinished;

  @override
  State<AccountDeletionScreen> createState() => _AccountDeletionScreenState();
}

class _AccountDeletionScreenState extends State<AccountDeletionScreen> {
  final _password = TextEditingController();
  AccountDeletionOptions? _options;
  PendingAccountDeletion? _pending;
  String? _method;
  String? _error;
  bool _loading = true;
  bool _busy = false;
  bool _confirmed = false;
  VoidCallback? _releaseAuthenticationNavigation;

  @override
  void initState() {
    super.initState();
    _releaseAuthenticationNavigation =
        widget.syncManager?.deferAuthenticationNavigation();
    _load();
  }

  @override
  void dispose() {
    _password.dispose();
    widget.service.close();
    _releaseAuthenticationNavigation?.call();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final pending = await widget.service.store.load();
      if (pending != null) {
        if (pending.userId != widget.service.userId ||
            pending.baseUrl != widget.service.baseUrl) {
          throw AccountDeletionException(
            L10n.current.accountDeletionSavedRequestMismatch,
          );
        }
        if (mounted) setState(() => _pending = pending);
      } else {
        final options = await widget.service.options();
        if (mounted) {
          setState(() {
            _options = options;
            _method = options.methods.contains('passkey')
                ? 'passkey'
                : options.methods.firstOrNull;
          });
        }
      }
    } catch (error) {
      if (mounted) setState(() => _error = _message(error));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _delete() async {
    if (_busy || (_pending == null && (!_confirmed || _method == null))) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (_pending == null) {
        // Every attempt gets a fresh single-use challenge. Never reuse an
        // assertion or password challenge after cancellation or a wrong code.
        final options = await widget.service.options();
        _pending = await widget.service.authorize(
          options,
          method: _method!,
          password: _method == 'password' ? _password.text : null,
        );
        _password.clear();
      }
      _pending = await widget.service.complete(_pending!);
      // A deletion token or an accepted request is not a deletion receipt.
      // Clear this device only after the server explicitly confirms deletion.
      await widget.clearLocalData();
      await widget.service.store.clear();
      if (!mounted) return;
      if (widget.onFinished != null) {
        widget.onFinished!();
      } else {
        Navigator.of(context).pushNamedAndRemoveUntil('/welcome', (_) => false);
      }
    } on DeletionAuthorizationExpired catch (error) {
      try {
        // Only this server code proves the grant expired before any deletion.
        // Other errors retain the capability so partial work stays retryable.
        await widget.service.store.clear();
        _pending = null;
        _confirmed = false;
        _password.clear();
        final options = await widget.service.options();
        if (mounted) {
          setState(() {
            _options = options;
            _method = options.methods.contains('passkey')
                ? 'passkey'
                : options.methods.firstOrNull;
            _error = error.message;
          });
        }
      } catch (_) {
        if (mounted) {
          setState(() {
            _options = null;
            _error = context.l10n.accountDeletionExpiredSignInAgain;
          });
        }
      }
    } catch (error) {
      // A secure write can reach the device before its result is interrupted.
      // Recover that saved grant instead of trying to authorize over it.
      if (_pending == null) {
        try {
          final saved = await widget.service.store.load();
          if (saved?.userId == widget.service.userId &&
              saved?.baseUrl == widget.service.baseUrl) {
            _pending = saved;
          }
        } catch (_) {}
      }
      if (mounted) setState(() => _error = _message(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _message(Object error) => error is AccountDeletionException
      ? error.message
      : L10n.current.accountDeletionStepFailed;

  @override
  Widget build(BuildContext context) {
    final colors = context.gridColors;
    final pending = _pending;
    final methods = _options?.methods ?? const <String>[];
    return PopScope(
      canPop: !_busy && pending == null,
      child: Scaffold(
        backgroundColor: colors.bg,
        appBar: AppBar(
          title: Text(
              pending?.deleted == true
                  ? context.l10n.accountDeletionDeletedTitle
                  : context.l10n.accountDeletionTitle),
          automaticallyImplyLeading: !_busy && pending == null,
        ),
        body: SafeArea(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : ListView(
                  padding: const EdgeInsets.all(24),
                  children: [
                    Text(widget.service.userId,
                        style: Theme.of(context).textTheme.titleMedium),
                    const SizedBox(height: 20),
                    if (pending != null) ...[
                      Text(pending.deleted
                          ? context.l10n.accountDeletionDeletedFinishClearing
                          : context.l10n.accountDeletionRequestSaved),
                    ] else ...[
                      Text(context.l10n.accountDeletionWarning),
                      const SizedBox(height: 12),
                      Text(context.l10n.accountDeletionRetentionNotice),
                      const SizedBox(height: 24),
                      if (methods.isEmpty && _options != null)
                        Text(context.l10n.accountDeletionNoMethods),
                      if (methods.length > 1) ...[
                        Text(context.l10n.accountDeletionVerifyWith),
                        DropdownButtonFormField<String>(
                          initialValue: _method,
                          items: methods
                              .map((method) => DropdownMenuItem(
                                    value: method,
                                    child: Text(method == 'passkey'
                                        ? context.l10n.accountDeletionMethodPasskey
                                        : context.l10n.accountDeletionMethodPassword),
                                  ))
                              .toList(),
                          onChanged: _busy
                              ? null
                              : (method) => setState(() {
                                    _method = method;
                                    _password.clear();
                                  }),
                        ),
                      ],
                      if (_method == 'password') ...[
                        const SizedBox(height: 16),
                        TextField(
                          controller: _password,
                          enabled: !_busy,
                          obscureText: true,
                          autocorrect: false,
                          enableSuggestions: false,
                          decoration: InputDecoration(
                              labelText:
                                  context.l10n.accountDeletionCurrentPassword),
                        ),
                      ],
                      if (_method == 'passkey') ...[
                        const SizedBox(height: 16),
                        Text(context.l10n.accountDeletionPasskeyPrompt),
                      ],
                      if (methods.isNotEmpty) ...[
                        const SizedBox(height: 16),
                        CheckboxListTile(
                          contentPadding: EdgeInsets.zero,
                          value: _confirmed,
                          onChanged: _busy
                              ? null
                              : (value) =>
                                  setState(() => _confirmed = value ?? false),
                          title: Text(context.l10n.accountDeletionConfirmCheckbox),
                          controlAffinity: ListTileControlAffinity.leading,
                        ),
                      ],
                    ],
                    if (_error != null) ...[
                      const SizedBox(height: 16),
                      Text(_error!,
                          style: TextStyle(color: colors.danger),
                          semanticsLabel: _error),
                    ],
                    const SizedBox(height: 24),
                    if (pending != null || methods.isNotEmpty)
                      FilledButton(
                        style: FilledButton.styleFrom(
                            backgroundColor: colors.danger),
                        onPressed: _busy || (pending == null && !_confirmed)
                            ? null
                            : _delete,
                        child: _busy
                            ? const SizedBox(
                                width: 20,
                                height: 20,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2))
                            : Text(pending != null
                                ? context.l10n.accountDeletionFinishButton
                                : context.l10n.accountDeletionTitle),
                      ),
                    if (_options == null && pending == null)
                      TextButton(
                        onPressed: _busy
                            ? null
                            : () => Navigator.of(context)
                                .pushNamedAndRemoveUntil(
                                    '/welcome', (_) => false),
                        child: Text(context.l10n.accountDeletionSignInAgain),
                      ),
                    if (_options == null && pending == null)
                      TextButton(
                          onPressed: _busy ? null : _load,
                          child: Text(context.l10n.commonTryAgain)),
                  ],
                ),
        ),
      ),
    );
  }
}
