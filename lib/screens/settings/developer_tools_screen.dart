import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:grid_frontend/l10n/l10n.dart';

import '../../styles/tokens.dart';
import '../../styles/grid_colors.dart';
import '../../widgets/grid/grid_segmented.dart';
import 'developer_settings_screen.dart';
import 'synapse_logs_screen.dart';

/// Hidden developer tools page, reached by tapping the version footer in
/// Settings 5 times in quick succession. Mirrors the dark-mode Geist styling
/// used by the rest of the settings tree (see [SettingsPage]) so it feels
/// like a normal screen rather than a debug pane.
class DeveloperToolsScreen extends StatelessWidget {
  const DeveloperToolsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.gridColors.bg,
      appBar: AppBar(
        backgroundColor: context.gridColors.bg,
        elevation: 0,
        scrolledUnderElevation: 0,
        leading: IconButton(
          icon: Icon(
            Icons.arrow_back_ios_new_rounded,
            color: context.gridColors.text,
            size: 20,
          ),
          onPressed: () => Navigator.of(context).maybePop(),
        ),
        title: Text(
          context.l10n.settingsDevToolsTitle,
          style: GoogleFonts.getFont(
            'Geist',
            color: context.gridColors.text,
            fontSize: 18,
            fontWeight: FontWeight.w600,
            letterSpacing: -0.015,
          ),
        ),
        centerTitle: true,
      ),
      body: SafeArea(
        top: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(18, 8, 18, 32),
          children: [
            GridSectionHeader(text: context.l10n.settingsDevDiagnostics),
            Container(
              decoration: BoxDecoration(
                color: context.gridColors.surface,
                borderRadius: BorderRadius.circular(GridTokens.rLg),
                border: Border.all(color: context.gridColors.hairline),
              ),
              clipBehavior: Clip.antiAlias,
              child: Column(
                children: [
                  _DevMenuOption(
                    icon: Icons.bug_report_outlined,
                    title: context.l10n.settingsDevLocationDebugging,
                    onTap: () {
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => const DeveloperSettingsScreen(),
                        ),
                      );
                    },
                  ),
                  Divider(
                    height: 1,
                    thickness: 1,
                    color: context.gridColors.hairline,
                    indent: 16,
                    endIndent: 16,
                  ),
                  _DevMenuOption(
                    icon: Icons.terminal_rounded,
                    title: context.l10n.settingsDevSynapseLogs,
                    onTap: () {
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => const SynapseLogsScreen(),
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Local copy of the settings-page row pattern. Kept private to this file so
/// the dev-tools screen stays self-contained and we don't widen the public
/// API of [SettingsPage].
class _DevMenuOption extends StatelessWidget {
  const _DevMenuOption({
    required this.icon,
    required this.title,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Row(
            children: [
              Icon(icon, size: 20, color: context.gridColors.text2),
              const SizedBox(width: 16),
              Expanded(
                child: Text(
                  title,
                  style: GoogleFonts.getFont(
                    'Geist',
                    color: context.gridColors.text,
                    fontSize: 15,
                    fontWeight: FontWeight.w500,
                    letterSpacing: -0.01,
                  ),
                ),
              ),
              Icon(
                Icons.arrow_forward_ios_rounded,
                size: 14,
                color: context.gridColors.text3,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
