import 'dart:ui';

import 'package:grid_frontend/services/locale_controller.dart';

/// Each language's own name for itself, shown in the language picker so
/// people can find their language whatever the app is currently set to.
const Map<String, String> _endonyms = {
  'ar': 'العربية',
  'de': 'Deutsch',
  'en': 'English',
  'es': 'Español',
  'fa': 'فارسی',
  'fr': 'Français',
  'he': 'עברית',
  'hi': 'हिन्दी',
  'id': 'Bahasa Indonesia',
  'it': 'Italiano',
  'ja': '日本語',
  'ko': '한국어',
  'nl': 'Nederlands',
  'pl': 'Polski',
  'pt': 'Português',
  'ru': 'Русский',
  'sv': 'Svenska',
  'th': 'ไทย',
  'tr': 'Türkçe',
  'uk': 'Українська',
  'vi': 'Tiếng Việt',
  'zh': '简体中文',
  'zh_Hant': '繁體中文',
};

String languageName(Locale locale) =>
    _endonyms[LocaleController.encode(locale)] ??
    _endonyms[locale.languageCode] ??
    LocaleController.encode(locale);
