import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:grid_frontend/l10n/l10n.dart';
import 'package:grid_frontend/l10n/language_names.dart';
import 'package:grid_frontend/services/locale_controller.dart';

Map<String, dynamic> _readArb(File f) =>
    jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;

/// Placeholder names the English template declares for [key].
Set<String> _declared(Map<String, dynamic> template, String key) {
  final meta = template['@$key'];
  if (meta is! Map || meta['placeholders'] is! Map) return {};
  return (meta['placeholders'] as Map).keys.cast<String>().toSet();
}

void main() {
  final dir = Directory('lib/l10n');
  final template = _readArb(File('lib/l10n/app_en.arb'));
  final messageKeys = template.keys.where((k) => !k.startsWith('@')).toSet();
  final arbs = dir
      .listSync()
      .whereType<File>()
      .where((f) => RegExp(r'app_[\w]+\.arb$').hasMatch(f.path) && !f.path.endsWith('app_en.arb'))
      .toList();

  test('ships translations beyond English', () {
    expect(arbs, isNotEmpty);
    expect(AppLocalizations.supportedLocales.length, arbs.length + 1);
  });

  for (final file in arbs) {
    final name = file.uri.pathSegments.last;
    group(name, () {
      final arb = _readArb(file);

      test('only contains keys from the English template', () {
        final extra = arb.keys.where((k) => !k.startsWith('@') && !messageKeys.contains(k));
        expect(extra, isEmpty);
      });

      test('translates every message', () {
        final missing = messageKeys.where((k) => !arb.containsKey(k)).toList();
        expect(missing, isEmpty, reason: 'untranslated keys');
      });

      test('keeps the same placeholders as English', () {
        for (final key in messageKeys.where(arb.containsKey)) {
          final message = arb[key] as String;
          for (final p in _declared(template, key)) {
            expect(RegExp('\\{\\s*$p\\s*[,}]').hasMatch(message), isTrue,
                reason: '$name: $key is missing {$p}');
          }
        }
      });
    });
  }

  test('every supported locale loads and has a native name', () {
    for (final locale in AppLocalizations.supportedLocales) {
      final l10n = lookupAppLocalizations(locale);
      expect(l10n.commonCancel, isNotEmpty);
      expect(l10n.timeAgoMinutes(5), contains('5'));
      expect(languageName(locale), isNot(LocaleController.encode(locale)),
          reason: 'add ${LocaleController.encode(locale)} to language_names.dart');
    }
  });

  test('saved language codes round-trip', () {
    for (final locale in AppLocalizations.supportedLocales) {
      expect(LocaleController.decode(LocaleController.encode(locale)), locale);
    }
    expect(LocaleController.decode(null), isNull);
    expect(LocaleController.decode('xx'), isNull);
  });

  test('Chinese from Taiwan or Hong Kong resolves to Traditional', () {
    const supported = AppLocalizations.supportedLocales;
    for (final country in ['TW', 'HK', 'MO']) {
      final resolved = LocaleController.resolve(
          [Locale('zh', country)], supported);
      expect(resolved.scriptCode, 'Hant', reason: 'zh_$country');
    }
    expect(LocaleController.resolve(const [Locale('zh', 'CN')], supported),
        const Locale('zh'));
    expect(LocaleController.resolve(const [Locale('de', 'AT')], supported),
        const Locale('de'));
    expect(LocaleController.resolve(const [Locale('xx')], supported),
        const Locale('en'));
  });

  test('Traditional Chinese uses Taiwan date formats', () {
    expect(LocaleController.intlTag(
            const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant')),
        'zh_TW');
    expect(LocaleController.intlTag(const Locale('pt')), 'pt');
  });

  test('Traditional Chinese is distinct from Simplified', () {
    final hant = lookupAppLocalizations(
        const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'));
    final hans = lookupAppLocalizations(const Locale('zh'));
    expect(hant.localeName, isNot(hans.localeName));
  });
}
