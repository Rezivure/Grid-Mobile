# Translations

Grid's UI text lives in ARB files here. `app_en.arb` is the source of truth;
every other `app_<locale>.arb` translates it.

## Adding or changing text

1. Add the English message to `app_en.arb` with a key prefixed by its area
   (`contacts…`, `groups…`, `settings…`). Add an `@key` entry with a
   `description` when the context isn't obvious, and declare placeholders.
2. Use it from a widget with `context.l10n.yourKey`, or `L10n.current.yourKey`
   where there is no `BuildContext` (services, push notifications).
3. Add the translation to every other `app_*.arb`.
   `test/l10n/localization_test.dart` fails if a language is missing a key or
   drops a placeholder.

Write whole sentences with placeholders (`"{name} joined"`), never by joining
pieces, and use ICU plurals for anything with a count. Format dates with
`DateFormat` skeletons (`DateFormat.jm()`), not fixed English patterns.

`flutter pub get` regenerates `generated/`; run `flutter gen-l10n` to do it by
hand.

## Adding a language

1. Copy `app_en.arb` to `app_<code>.arb`, set `@@locale`, translate, and drop
   the `@key` metadata entries.
2. Add the language's own name to `language_names.dart`.
3. Add it to `android/app/src/main/res/xml/locales_config.xml`.
4. iOS: add `ios/Runner/<code>.lproj/InfoPlist.strings` (permission prompts),
   add the code to `CFBundleLocalizations` in `ios/Runner/Info.plist`, and add
   the file to the `InfoPlist.strings` variant group in Xcode.
