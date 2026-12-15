import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:grid_frontend/l10n/l10n.dart';
import 'package:grid_frontend/l10n/language_names.dart';
import 'package:grid_frontend/screens/settings/appearance_settings_screen.dart';
import 'package:grid_frontend/services/locale_controller.dart';
import 'package:grid_frontend/styles/grid_colors.dart';
import 'package:grid_frontend/styles/tokens.dart';

class LanguageSettingsScreen extends StatelessWidget {
  const LanguageSettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final locales = [...AppLocalizations.supportedLocales]
      ..sort((a, b) => languageName(a).compareTo(languageName(b)));

    return Scaffold(
      backgroundColor: context.gridColors.bg,
      appBar: AppBar(
        backgroundColor: context.gridColors.bg,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: true,
        title: Text(
          context.l10n.settingsLanguage,
          style: GoogleFonts.getFont(
            'Geist',
            fontSize: 17,
            fontWeight: FontWeight.w600,
            color: context.gridColors.text,
            letterSpacing: -0.01,
          ),
        ),
        leading: IconButton(
          icon: Icon(
            Icons.arrow_back_ios_new_rounded,
            color: context.gridColors.text,
            size: 20,
          ),
          onPressed: () => Navigator.of(context).maybePop(),
        ),
      ),
      body: SafeArea(
        top: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(18, 8, 18, 32),
          children: [
            AnimatedBuilder(
              animation: LocaleController.instance,
              builder: (context, _) {
                final selected = LocaleController.instance.selected;
                return Container(
                  decoration: BoxDecoration(
                    color: context.gridColors.surface,
                    borderRadius: BorderRadius.circular(GridTokens.rLg),
                    border: Border.all(color: context.gridColors.hairline),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    children: [
                      ThemeModeRow(
                        icon: Icons.phone_iphone_rounded,
                        title: context.l10n.settingsLanguageSystem,
                        subtitle: context.l10n.settingsLanguageSystemSubtitle,
                        selected: selected == null,
                        onTap: () => LocaleController.instance.setLocale(null),
                      ),
                      for (final locale in locales) ...[
                        _divider(context),
                        ThemeModeRow(
                          icon: Icons.language_rounded,
                          title: languageName(locale),
                          selected: selected == locale,
                          onTap: () =>
                              LocaleController.instance.setLocale(locale),
                        ),
                      ],
                    ],
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _divider(BuildContext context) => Padding(
        padding: const EdgeInsetsDirectional.only(start: 56),
        child: Divider(
          height: 1,
          thickness: 1,
          color: context.gridColors.hairline,
        ),
      );
}
