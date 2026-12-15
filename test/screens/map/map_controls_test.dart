import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grid_frontend/dialogs/map_error_dialog.dart';
import 'package:grid_frontend/l10n/l10n.dart';
import 'package:grid_frontend/dialogs/passkey_warning_dialog.dart';
import 'package:grid_frontend/styles/grid_colors.dart';
import 'package:grid_frontend/widgets/buttons/compass_button.dart';
import 'package:grid_frontend/widgets/buttons/map_overlay_icon_button.dart';

Widget app(Widget child) => MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: ThemeData.light().copyWith(extensions: [GridColors.light()]),
      home: Scaffold(body: child),
    );

void main() {
  for (final choice in {
    'Add Passkey Now': true,
    'Remind Me Later': false,
  }.entries) {
    testWidgets('passkey dialog returns ${choice.value} for ${choice.key}',
        (tester) async {
      bool? result;
      var completed = false;
      await tester.pumpWidget(app(Builder(builder: (context) {
        return TextButton(
          onPressed: () async {
            result = await showPasskeyWarningDialog(context);
            completed = true;
          },
          child: const Text('Open'),
        );
      })));
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(completed, isFalse);
      await tester.tap(find.text(choice.key));
      await tester.pumpAndSettle();
      expect(completed, isTrue);
      expect(result, choice.value);
      expect(find.byType(PasskeyWarningDialog), findsNothing);
    });
  }

  testWidgets('dismissing the passkey dialog does not opt into registration',
      (tester) async {
    bool? result = true;
    await tester.pumpWidget(app(Builder(builder: (context) {
      return TextButton(
        onPressed: () async => result = await showPasskeyWarningDialog(context),
        child: const Text('Open'),
      );
    })));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(result, isNull);
    expect(find.byType(PasskeyWarningDialog), findsNothing);
  });

  testWidgets('connection error waits for Retry and returns its result',
      (tester) async {
    bool? result;
    await tester.pumpWidget(app(Builder(builder: (context) {
      return TextButton(
        onPressed: () async => result = await showMapErrorDialog(context),
        child: const Text('Open'),
      );
    })));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(result, isNull);
    expect(find.byType(MapErrorDialog), findsOneWidget);
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(result, isTrue);
    expect(find.byType(MapErrorDialog), findsNothing);
  });

  testWidgets(
      'multiple map buttons permit route push and pop without Hero collisions',
      (tester) async {
    Widget buttons() => Row(children: [
          MapOverlayIconButton(
            icon: Icons.public,
            active: false,
            onPressed: () {},
          ),
          MapOverlayIconButton(
            icon: Icons.my_location,
            active: true,
            onPressed: () {},
          ),
        ]);
    await tester.pumpWidget(app(Builder(builder: (context) {
      return Column(children: [
        buttons(),
        TextButton(
          onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
            builder: (context) => Scaffold(
              appBar: AppBar(title: const Text('Next route')),
              body: buttons(),
            ),
          )),
          child: const Text('Next'),
        ),
      ]);
    })));
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Next route'), findsOneWidget);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Next'), findsOneWidget);
  });

  testWidgets('compass follows new bearings and calls north reset on tap',
      (tester) async {
    final bearing = ValueNotifier(0.0);
    addTearDown(bearing.dispose);
    var resets = 0;
    await tester.pumpWidget(app(ValueListenableBuilder<double>(
      valueListenable: bearing,
      builder: (context, value, _) => CompassButton(
        rotation: value,
        onPressed: () {
          resets++;
          bearing.value = 0;
        },
      ),
    )));
    for (final degrees in [45.0, 90.0, 270.0]) {
      bearing.value = degrees;
      await tester.pump();
      final rotation = tester.widget<Transform>(find.byWidgetPredicate(
        (widget) => widget is Transform && widget.child is CustomPaint,
      ));
      final expected = -degrees * math.pi / 180;
      expect(
          rotation.transform.entry(0, 0), closeTo(math.cos(expected), 1e-12));
      expect(
          rotation.transform.entry(1, 0), closeTo(math.sin(expected), 1e-12));
    }
    await tester.tap(find.byType(CompassButton));
    await tester.pump();
    expect(resets, 1);
    expect(bearing.value, 0);
  });
}
