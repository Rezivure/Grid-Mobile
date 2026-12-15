import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart' show NumberFormat;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:grid_frontend/l10n/l10n.dart';

/// Unit used to show contacts' speed. Speeds are always sent and stored in
/// meters per second; this only changes how they're displayed.
enum SpeedUnit {
  mph,
  kmh,
  mps;

  /// Short symbol in the app language, e.g. "km/h" or "км/ч".
  String get label => switch (this) {
        SpeedUnit.mph => L10n.current.unitsMph,
        SpeedUnit.kmh => L10n.current.unitsKmh,
        SpeedUnit.mps => L10n.current.unitsMps,
      };

  static SpeedUnit fromPrefValue(String? raw) => SpeedUnit.values.firstWhere(
        (u) => u.name == raw,
        orElse: () => SpeedUnit.mph,
      );
}

/// Below this a contact counts as not moving, so no speed is shown.
const double minDisplaySpeedMps = 1.4;

/// Speed as "12 mph" / "19 km/h" / "5.4 m/s". Null when no useful motion or
/// speed isn't known.
String? formatSpeed(double? speedMps, SpeedUnit unit) {
  if (speedMps == null || speedMps < minDisplaySpeedMps) return null;
  final value = switch (unit) {
    SpeedUnit.mph => NumberFormat('0').format(speedMps * 2.236936),
    SpeedUnit.kmh => NumberFormat('0').format(speedMps * 3.6),
    // Walking speeds are only a few m/s, so keep one decimal.
    SpeedUnit.mps => NumberFormat('0.0').format(speedMps),
  };
  return L10n.current.unitsSpeedValue(value, unit.label);
}

/// User-selectable speed unit. Defaults to mph, which is what Grid showed
/// before the setting existed; the user can change it from Settings.
class UnitsController extends ChangeNotifier {
  UnitsController._();
  static final UnitsController instance = UnitsController._();

  static const _prefsKey = 'speed_unit';

  SpeedUnit _speedUnit = SpeedUnit.mph;
  SpeedUnit get speedUnit => _speedUnit;

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    _speedUnit = SpeedUnit.fromPrefValue(prefs.getString(_prefsKey));
    notifyListeners();
  }

  Future<void> setSpeedUnit(SpeedUnit unit) async {
    if (unit == _speedUnit) return;
    _speedUnit = unit;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefsKey, unit.name);
  }
}
