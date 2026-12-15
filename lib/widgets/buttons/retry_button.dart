import 'package:flutter/material.dart';
import 'package:grid_frontend/l10n/l10n.dart';

class RetryButton extends StatelessWidget {
  final void Function()? onPressed;

  const RetryButton({super.key, this.onPressed});

  @override
  Widget build(BuildContext context) {
    ColorScheme scheme = ColorScheme.of(context);

    return ElevatedButton(
      onPressed: onPressed,
      style: ElevatedButton.styleFrom(
        backgroundColor: scheme.primary,
        foregroundColor: scheme.onPrimary,
        elevation: 0,
        padding: const EdgeInsets.symmetric(vertical: 16),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
        ),
      ),
      child: Text(
        context.l10n.commonRetry,
        style: const TextStyle(
          fontWeight: FontWeight.w600,
          fontSize: 16,
        ),
      ),
    );
  }
}
