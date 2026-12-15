import 'package:flutter/material.dart';
import 'package:grid_frontend/l10n/l10n.dart';
import 'package:grid_frontend/widgets/grid/grid_button.dart';

class OpenDiscordButton extends StatelessWidget {
  final void Function()? onPressed;

  const OpenDiscordButton({super.key, this.onPressed});

  @override
  Widget build(BuildContext context) {
    return GridButton(
      label: context.l10n.appOpenDiscord,
      onPressed: onPressed,
      style: GridButtonStyle.secondary,
      icon: Icons.open_in_new,
    );
  }
}
