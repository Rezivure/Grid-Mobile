import 'package:flutter/material.dart';
import 'package:grid_frontend/l10n/l10n.dart';

/// Freshness band for a last-seen timestamp, palette-agnostic so callers
/// can map it onto their own theme tokens (and so it's unit-testable).
enum FreshnessBand { fresh, recent, stale, offline }

class TimeAgoFormatter {
  static String format(String? timestamp) {
    final l10n = L10n.current;
    final age = _age(timestamp);
    if (age == null) return l10n.commonOffline;
    if (age.inSeconds < 30) return l10n.commonJustNow;
    if (age.inMinutes < 1) return l10n.timeAgoSeconds(age.inSeconds);
    if (age.inHours < 1) return l10n.timeAgoMinutes(age.inMinutes);
    if (age.inHours < 24) return l10n.timeAgoHours(age.inHours);
    return l10n.timeAgoDays(age.inDays);
  }

  /// True when [format] would show "Offline": no usable timestamp, or older
  /// than a week. Use this instead of comparing [format]'s translated text.
  static bool isOffline(String? timestamp) => _age(timestamp) == null;

  /// Age of a last-seen timestamp, or null when it counts as offline.
  static Duration? _age(String? timestamp) {
    if (timestamp == null || timestamp == 'Offline') return null;
    try {
      final lastSeenDateTime = DateTime.parse(timestamp).toLocal();
      final now = DateTime.now();
      if (lastSeenDateTime.isAfter(now)) {
        print("Warning: Future timestamp detected: $timestamp");
        return null;
      }
      final difference = now.difference(lastSeenDateTime);
      if (difference.inDays >= 7) return null;
      return difference;
    } catch (e) {
      print("Error parsing timestamp: $e");
      return null;
    }
  }

  /// Pure freshness classifier used to color the last-seen pill. Mirrors
  /// [format]'s thresholds: < 15m fresh, < 1h recent, < 24h stale, else offline.
  static FreshnessBand bandFor(String? timestamp) {
    if (timestamp == null || timestamp == 'Offline') return FreshnessBand.offline;
    try {
      final lastSeen = DateTime.parse(timestamp).toLocal();
      final now = DateTime.now();
      if (lastSeen.isAfter(now)) return FreshnessBand.offline;
      final diff = now.difference(lastSeen);
      if (diff.inMinutes < 15) return FreshnessBand.fresh;
      if (diff.inHours < 1) return FreshnessBand.recent;
      if (diff.inHours < 24) return FreshnessBand.stale;
      return FreshnessBand.offline;
    } catch (_) {
      return FreshnessBand.offline;
    }
  }

  static Color getStatusColor(String timeAgoText, ColorScheme colorScheme) {
    if (timeAgoText == 'Offline' || timeAgoText == 'Invitation Sent') {
      return colorScheme.onSurface.withOpacity(0.5);
    } else if (timeAgoText.contains('m ago') ||
        timeAgoText.contains('s ago') ||
        timeAgoText == 'Just now') {
      return colorScheme.primary;
    } else if (timeAgoText.contains('h ago')) {
      return Colors.yellow;
    } else {
      return Colors.red;
    }
  }
}