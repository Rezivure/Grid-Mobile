import 'package:flutter/material.dart';
import 'package:grid_frontend/l10n/l10n.dart';

class RemindMeLaterButton extends StatelessWidget {
  final void Function()? onPressed;

  const RemindMeLaterButton({super.key, this.onPressed});

  @override
  Widget build(BuildContext context) {
    return TextButton(
      onPressed: onPressed,
      style: TextButton.styleFrom(
        padding: const EdgeInsets.symmetric(vertical: 16),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
        ),
      ),
      child: Text(
        context.l10n.appRemindMeLater,
        style: TextStyle(
          color: ColorScheme.of(context).onSurface.withValues(alpha: 0.6),
          fontWeight: FontWeight.w500,
          fontSize: 16,
        ),
      ),
    );
  }
}
