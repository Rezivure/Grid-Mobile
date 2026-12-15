import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grid_frontend/utilities/time_ago_formatter.dart';

void main() {
  group('TimeAgoFormatter.format', () {
    test('null returns Off Grid', () {
      expect(TimeAgoFormatter.format(null), 'Offline');
    });

    test('Offline string returns Off Grid', () {
      expect(TimeAgoFormatter.format('Offline'), 'Offline');
    });

    test('just now (< 30 seconds)', () {
      final ts = DateTime.now().subtract(const Duration(seconds: 10)).toIso8601String();
      expect(TimeAgoFormatter.format(ts), 'Just now');
    });

    test('seconds ago (30-59s)', () {
      final ts = DateTime.now().subtract(const Duration(seconds: 45)).toIso8601String();
      expect(TimeAgoFormatter.format(ts), contains('s ago'));
    });

    test('minutes ago', () {
      final ts = DateTime.now().subtract(const Duration(minutes: 5)).toIso8601String();
      expect(TimeAgoFormatter.format(ts), '5m ago');
    });

    test('hours ago', () {
      final ts = DateTime.now().subtract(const Duration(hours: 3)).toIso8601String();
      expect(TimeAgoFormatter.format(ts), '3h ago');
    });

    test('days ago (< 7)', () {
      final ts = DateTime.now().subtract(const Duration(days: 3)).toIso8601String();
      expect(TimeAgoFormatter.format(ts), '3d ago');
    });

    test('7+ days returns Off Grid', () {
      final ts = DateTime.now().subtract(const Duration(days: 7)).toIso8601String();
      expect(TimeAgoFormatter.format(ts), 'Offline');
    });

    test('future timestamp returns Off Grid', () {
      final ts = DateTime.now().add(const Duration(hours: 1)).toIso8601String();
      expect(TimeAgoFormatter.format(ts), 'Offline');
    });

    test('invalid string returns Off Grid', () {
      expect(TimeAgoFormatter.format('not-a-date'), 'Offline');
    });

    test('empty string returns Off Grid', () {
      expect(TimeAgoFormatter.format(''), 'Offline');
    });

    test('1 minute ago', () {
      final ts = DateTime.now().subtract(const Duration(minutes: 1)).toIso8601String();
      expect(TimeAgoFormatter.format(ts), '1m ago');
    });

    test('23 hours ago', () {
      final ts = DateTime.now().subtract(const Duration(hours: 23)).toIso8601String();
      expect(TimeAgoFormatter.format(ts), '23h ago');
    });

    test('1 day ago', () {
      final ts = DateTime.now().subtract(const Duration(days: 1)).toIso8601String();
      expect(TimeAgoFormatter.format(ts), '1d ago');
    });

    test('6 days ago', () {
      final ts = DateTime.now().subtract(const Duration(days: 6)).toIso8601String();
      expect(TimeAgoFormatter.format(ts), '6d ago');
    });
  });

  group('TimeAgoFormatter.bandFor', () {
    test('null is offline', () {
      expect(TimeAgoFormatter.bandFor(null), FreshnessBand.offline);
    });

    test('invalid string is offline', () {
      expect(TimeAgoFormatter.bandFor('nope'), FreshnessBand.offline);
    });

    test('< 15m is fresh', () {
      final ts = DateTime.now().subtract(const Duration(minutes: 5)).toIso8601String();
      expect(TimeAgoFormatter.bandFor(ts), FreshnessBand.fresh);
    });

    test('15m-1h is recent', () {
      final ts = DateTime.now().subtract(const Duration(minutes: 40)).toIso8601String();
      expect(TimeAgoFormatter.bandFor(ts), FreshnessBand.recent);
    });

    test('1h-24h is stale', () {
      final ts = DateTime.now().subtract(const Duration(hours: 5)).toIso8601String();
      expect(TimeAgoFormatter.bandFor(ts), FreshnessBand.stale);
    });

    test('>= 24h is offline', () {
      final ts = DateTime.now().subtract(const Duration(hours: 30)).toIso8601String();
      expect(TimeAgoFormatter.bandFor(ts), FreshnessBand.offline);
    });

    test('future timestamp is offline', () {
      final ts = DateTime.now().add(const Duration(hours: 1)).toIso8601String();
      expect(TimeAgoFormatter.bandFor(ts), FreshnessBand.offline);
    });
  });
}
