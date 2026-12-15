import 'package:flutter/widgets.dart';

import 'package:grid_frontend/l10n/generated/app_localizations.dart';
import 'package:grid_frontend/services/locale_controller.dart';

export 'package:grid_frontend/l10n/generated/app_localizations.dart';

extension AppLocalizationsX on BuildContext {
  /// Strings for the current app language: `context.l10n.cancel`.
  AppLocalizations get l10n => AppLocalizations.of(this);
}

/// Strings for code that runs without a BuildContext (services, push
/// notifications in a background isolate, formatters).
abstract final class L10n {
  static AppLocalizations get current =>
      lookupAppLocalizations(LocaleController.instance.resolved);
}
