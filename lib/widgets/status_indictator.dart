
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../l10n/l10n.dart';
import '../utilities/time_ago_formatter.dart';

class StatusIndicator extends StatelessWidget {
  /// Last-seen timestamp (ISO 8601), or null / 'Offline' when unknown.
  final String? lastSeen;
  final String? membershipStatus;

  const StatusIndicator({
    Key? key,
    required this.lastSeen,
    this.membershipStatus,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    // Handle membership status first
    if (membershipStatus == 'invite') {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: Colors.orange.withOpacity(0.1),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: Colors.orange.withOpacity(0.2),
            width: 1,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.mail_outline,
              size: 12,
              color: Colors.orange,
            ),
            const SizedBox(width: 4),
            Text(
              context.l10n.invitesInvitationSent,
              style: theme.textTheme.bodySmall?.copyWith(
                color: Colors.orange,
                fontWeight: FontWeight.w500,
                fontSize: 11,
              ),
            ),
          ],
        ),
      );
    }

    // Get status color and text
    final age = _age();
    Color statusColor = _getStatusColor(age, colorScheme);
    IconData statusIcon = _getStatusIcon(age);
    String enhancedText = _getEnhancedStatusText(context, age);

    // Handle regular time ago status with enhanced styling
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: statusColor.withOpacity(0.1),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: statusColor.withOpacity(0.2),
          width: 1,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            statusIcon,
            size: 12,
            color: statusColor,
          ),
          const SizedBox(width: 4),
          Text(
            enhancedText,
            style: theme.textTheme.bodySmall?.copyWith(
              color: statusColor,
              fontWeight: FontWeight.w500,
              fontSize: 11,
            ),
          ),
        ],
      ),
    );
  }

  /// Age of [lastSeen], or null when it counts as offline.
  Duration? _age() {
    if (TimeAgoFormatter.isOffline(lastSeen)) return null;
    return DateTime.now().difference(DateTime.parse(lastSeen!).toLocal());
  }

  Color _getStatusColor(Duration? age, ColorScheme colorScheme) {
    if (age == null) return colorScheme.onSurface.withOpacity(0.4);
    if (age.inMinutes < 1) return colorScheme.primary; // Use primary green
    if (age.inHours < 1) {
      return age.inMinutes <= 10 ? colorScheme.primary : Colors.orange;
    }
    if (age.inHours < 24) return Colors.orange;
    return Colors.red;
  }

  IconData _getStatusIcon(Duration? age) {
    if (age == null) return Icons.circle_outlined;
    if (age.inHours < 1) return Icons.circle;
    if (age.inHours < 24) return Icons.schedule;
    return Icons.access_time;
  }

  String _getEnhancedStatusText(BuildContext context, Duration? age) {
    if (age == null) return context.l10n.commonOffline;
    if (age.inMinutes < 1) return context.l10n.contactsActiveNow;
    return TimeAgoFormatter.format(lastSeen);
  }
}
