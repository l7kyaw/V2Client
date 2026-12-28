import 'package:shared_preferences/shared_preferences.dart';

import 'server_flag.dart';

/// Exit countries learned by connecting, for servers whose name has no flag.
final knownFlags = <String, FlagArt>{};

const _key = 'v2_known_flags';

Future<void> loadKnownFlags() async {
  // a broken prefs file must not stop the app from starting
  try {
    final prefs = await SharedPreferences.getInstance();
    for (final line in prefs.getStringList(_key) ?? const <String>[]) {
      final i = line.lastIndexOf('=');
      if (i > 0) {
        knownFlags[line.substring(0, i)] = FlagArt(line.substring(i + 1));
      }
    }
  } catch (_) {}
}

void rememberFlag(String id, FlagArt flag) {
  if (knownFlags[id] == flag) return;
  knownFlags[id] = flag;
  SharedPreferences.getInstance().then(
    (p) => p.setStringList(_key, [
      for (final e in knownFlags.entries) '${e.key}=${e.value.code}',
    ]),
  );
}
