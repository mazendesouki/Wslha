import 'package:flutter/foundation.dart';

/// Single source of truth for whether this driver is currently receiving
/// requests — shared between DriverOrderReceptionScreen (where the actual
/// connect/disconnect toggle lives) and DriverHomeShell's center nav button
/// (which reflects it with color so the driver can see their status from
/// anywhere in the app, without first opening the reception screen).
/// Mirrors ActiveJobStore's singleton pattern for the same reason: it must
/// survive switching tabs, since it isn't tied to either screen's widget
/// lifecycle.
class DriverOnlineStatus extends ChangeNotifier {
  DriverOnlineStatus._();
  static final DriverOnlineStatus instance = DriverOnlineStatus._();

  bool online = false;

  void set(bool value) {
    if (online == value) return;
    online = value;
    notifyListeners();
  }
}
