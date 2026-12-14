import 'dart:ui';

import 'package:flutter/widgets.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:grid_frontend/l10n/generated/app_localizations.dart';

/// User-selectable app language. `null` follows the device language; the
/// user can pin a specific language from Settings.
class LocaleController extends ChangeNotifier with WidgetsBindingObserver {
  LocaleController._();
  static final LocaleController instance = LocaleController._();

  static const _prefsKey = 'app_locale';

  Locale? _override;

  /// The language the user picked, or null to follow the device.
  Locale? get selected => _override;

  /// The language the app is actually shown in.
  Locale get resolved => _override ?? resolveDeviceLocale();

  Future<void> load() async {
    await loadSaved();
    if (!_observing) {
      WidgetsBinding.instance.addObserver(this);
      _observing = true;
    }
    notifyListeners();
  }

  bool _observing = false;

  /// Reads the saved language without watching the device. Use this from
  /// background isolates (push handlers) before building notification text.
  Future<void> loadSaved() async {
    final prefs = await SharedPreferences.getInstance();
    _override = decode(prefs.getString(_prefsKey));
    await _applyIntlDefaults();
  }

  @override
  void didChangeLocales(List<Locale>? locales) {
    onDeviceLocalesChanged();
  }

  /// Pass null to follow the device language again.
  Future<void> setLocale(Locale? locale) async {
    if (locale == _override) return;
    _override = locale;
    await _applyIntlDefaults();
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    if (locale == null) {
      await prefs.remove(_prefsKey);
    } else {
      await prefs.setString(_prefsKey, encode(locale));
    }
  }

  /// Called when the device language changes while the app is running.
  Future<void> onDeviceLocalesChanged() async {
    if (_override != null) return;
    await _applyIntlDefaults();
    notifyListeners();
  }

  Future<void> _applyIntlDefaults() async {
    final tag = intlTag(resolved);
    Intl.defaultLocale = tag;
    try {
      await initializeDateFormatting(tag);
    } catch (_) {
      // Date formatting falls back to English patterns.
    }
  }

  /// Best match for the device's preferred languages among the ones Grid ships.
  static Locale resolveDeviceLocale() {
    final device = PlatformDispatcher.instance.locales;
    return basicLocaleListResolution(device, AppLocalizations.supportedLocales);
  }

  static String encode(Locale l) => [
        l.languageCode,
        if (l.scriptCode != null) l.scriptCode!,
        if (l.countryCode != null) l.countryCode!,
      ].join('_');

  static Locale? decode(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    // A saved language that is no longer shipped falls back to the device.
    for (final l in AppLocalizations.supportedLocales) {
      if (encode(l) == raw) return l;
    }
    return null;
  }

  /// Locale tag in the form package:intl expects (e.g. `zh_Hant`, `pt`).
  static String intlTag(Locale l) => encode(l);
}
