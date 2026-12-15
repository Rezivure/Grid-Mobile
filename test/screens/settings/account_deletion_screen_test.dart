import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grid_frontend/l10n/l10n.dart';
import 'package:grid_frontend/screens/settings/account_deletion_screen.dart';
import 'package:grid_frontend/services/account_deletion_service.dart';
import 'package:grid_frontend/styles/grid_colors.dart';

class MemoryStore extends AccountDeletionStore {
  PendingAccountDeletion? pending;
  @override
  Future<PendingAccountDeletion?> load() async => pending;
  @override
  Future<void> save(PendingAccountDeletion value) async {
    pending = value;
  }

  @override
  Future<void> clear() async {
    pending = null;
  }
}

const user = '@alice:matrix.example';
const base = 'https://auth.example';
const pending = PendingAccountDeletion(
    userId: user, operationId: 'op', token: 'retry-token', baseUrl: base);

class FakeService extends AccountDeletionService {
  FakeService(this.memory) : super(userId: user, baseUrl: base, store: memory);
  final MemoryStore memory;
  List<String> methods = ['password'];
  int optionCalls = 0;
  int authorizeCalls = 0;
  int completeCalls = 0;
  Object? optionError;
  Object? authorizeError;
  Object? completeError;
  Completer<PendingAccountDeletion>? completion;
  @override
  Future<AccountDeletionOptions> options() async {
    optionCalls++;
    if (optionError != null) throw optionError!;
    return AccountDeletionOptions(
        userId: user, methods: methods, challengeId: 'challenge-$optionCalls');
  }

  @override
  Future<PendingAccountDeletion> authorize(AccountDeletionOptions options,
      {required String method, String? password}) async {
    authorizeCalls++;
    if (authorizeError != null) throw authorizeError!;
    await memory.save(pending);
    return pending;
  }

  @override
  Future<PendingAccountDeletion> complete(PendingAccountDeletion value) async {
    completeCalls++;
    if (completeError != null) throw completeError!;
    final result =
        completion == null ? value.confirmed() : await completion!.future;
    await memory.save(result);
    return result;
  }
}

void main() {
  late MemoryStore store;
  late FakeService service;
  late int cleanups;
  late int finished;
  Object? cleanupError;

  setUp(() {
    store = MemoryStore();
    service = FakeService(store);
    cleanups = 0;
    finished = 0;
    cleanupError = null;
  });

  Future<void> show(WidgetTester tester) async {
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: ThemeData.light().copyWith(extensions: [GridColors.light()]),
      home: AccountDeletionScreen(
        service: service,
        clearLocalData: () async {
          cleanups++;
          if (cleanupError != null) throw cleanupError!;
        },
        onFinished: () {
          finished++;
        },
      ),
      routes: {'/welcome': (_) => const Scaffold(body: Text('Welcome again'))},
    ));
    await tester.pumpAndSettle();
  }

  Future<void> confirmAndDelete(WidgetTester tester) async {
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pump();
    await tester.tap(find.byType(FilledButton));
    await tester.pumpAndSettle();
  }

  testWidgets('explicit confirmation is required before verification',
      (tester) async {
    await show(tester);
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull);
    expect(service.authorizeCalls, 0);
    expect(find.textContaining('Old messages and shared media may remain'),
        findsOneWidget);
    expect(find.textContaining('subscriptions must be canceled separately'),
        findsOneWidget);
    expect(cleanups, 0);
  });

  testWidgets(
      'failed proof leaves account and local data intact, next attempt gets new challenge',
      (tester) async {
    service.authorizeError = const AccountDeletionException('Wrong password.');
    await show(tester);
    await confirmAndDelete(tester);
    expect(find.text('Wrong password.'), findsOneWidget);
    expect(cleanups, 0);
    expect(service.completeCalls, 0);
    expect(store.pending, isNull);
    service.authorizeError = null;
    await tester.tap(find.byType(FilledButton));
    await tester.pumpAndSettle();
    expect(service.optionCalls, 3); // initial load, failed proof, fresh retry
    expect(finished, 1);
  });

  testWidgets('no cleanup or success before a completed server receipt',
      (tester) async {
    service.completion = Completer<PendingAccountDeletion>();
    await show(tester);
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pump();
    await tester.tap(find.byType(FilledButton));
    await tester.pump();
    expect(cleanups, 0);
    expect(finished, 0);
    expect(store.pending?.deleted, isFalse);
    service.completion!.complete(pending.confirmed());
    await tester.pumpAndSettle();
    expect(cleanups, 1);
    expect(finished, 1);
    expect(store.pending, isNull);
  });

  testWidgets('lost response keeps retry state and does not report deleted',
      (tester) async {
    service.completeError = const AccountDeletionException('Connection lost.');
    await show(tester);
    await confirmAndDelete(tester);
    expect(cleanups, 0);
    expect(finished, 0);
    expect(store.pending?.deleted, isFalse);
    expect(find.text('Finish deletion'), findsOneWidget);
    service.completeError = null;
    await tester.tap(find.text('Finish deletion'));
    await tester.pumpAndSettle();
    expect(service.authorizeCalls, 1);
    expect(finished, 1);
  });

  testWidgets('saved request resumes without a Matrix session or another proof',
      (tester) async {
    store.pending = pending;
    await show(tester);
    expect(service.optionCalls, 0);
    expect(find.byType(CheckboxListTile), findsNothing);
    await tester.tap(find.text('Finish deletion'));
    await tester.pumpAndSettle();
    expect(service.authorizeCalls, 0);
    expect(finished, 1);
  });

  testWidgets('cleanup failure keeps confirmed receipt for another attempt',
      (tester) async {
    cleanupError =
        const AccountDeletionException('Please retry device cleanup.');
    await show(tester);
    await confirmAndDelete(tester);
    expect(find.text('Account deleted'), findsOneWidget);
    expect(store.pending?.deleted, isTrue);
    expect(finished, 0);
    cleanupError = null;
    await tester.tap(find.text('Finish deletion'));
    await tester.pumpAndSettle();
    expect(finished, 1);
    expect(store.pending, isNull);
  });

  testWidgets('unsupported server never shows a working delete action',
      (tester) async {
    service.optionError =
        const AccountDeletionException('Deletion is not available yet.');
    await show(tester);
    expect(find.text('Deletion is not available yet.'), findsOneWidget);
    expect(find.byType(FilledButton), findsNothing);
    expect(cleanups, 0);
  });

  testWidgets('legacy phone-only account gets a credential setup path',
      (tester) async {
    service.methods = [];
    await show(tester);
    expect(find.textContaining('Add a passkey or password in Settings'),
        findsOneWidget);
    expect(find.byType(FilledButton), findsNothing);
  });

  testWidgets('expired unstarted grant allows fresh verification',
      (tester) async {
    store.pending = pending;
    service.completeError = const DeletionAuthorizationExpired();
    await show(tester);
    await tester.tap(find.text('Finish deletion'));
    await tester.pumpAndSettle();
    expect(store.pending, isNull);
    expect(cleanups, 0);
    expect(find.textContaining('Your account has not been deleted'),
        findsOneWidget);
    expect(find.byType(CheckboxListTile), findsOneWidget);
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull);
  });

  testWidgets('expired unstarted grant after logout provides sign-in',
      (tester) async {
    store.pending = pending;
    service.completeError = const DeletionAuthorizationExpired();
    service.optionError = const AccountDeletionException('Sign in again.');
    await show(tester);
    await tester.tap(find.text('Finish deletion'));
    await tester.pumpAndSettle();
    expect(store.pending, isNull);
    await tester.tap(find.text('Sign in again'));
    await tester.pumpAndSettle();
    expect(find.text('Welcome again'), findsOneWidget);
    expect(cleanups, 0);
  });
}
