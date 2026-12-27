import '../services/vpn_engine.dart';

/// Lets the V2Client shell reach the logic that lives in ServersTab.
class V2Actions {
  static Future<void> Function(VpnStatus status)? toggle;
  static void Function()? addServer;
}
