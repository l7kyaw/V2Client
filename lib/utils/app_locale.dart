import 'package:flutter/material.dart';

import '../models/app_settings.dart';

String appLanguageLabel(AppSettings settings, {required String systemLabel}) {
  return switch (settings.appLanguageCode) {
    'en' => 'English',
    'my' => 'မြန်မာ',
    _ => systemLabel,
  };
}

// первый из supported брать нельзя: gen-l10n сортирует их, и незнакомый язык системы становился немецким
Locale resolveAppLocale(
  Locale? chosen,
  Locale? device,
  Iterable<Locale> supported,
) {
  if (chosen != null) {
    return supported.contains(chosen) ? chosen : const Locale('en');
  }
  if (device != null) {
    for (final l in supported) {
      // the other translations are hidden in V2Client
      if (l.languageCode == device.languageCode &&
          const ['en', 'my'].contains(l.languageCode)) {
        return l;
      }
    }
  }
  return const Locale('en');
}

Locale? localeFromSettings(AppSettings settings) {
  return switch (settings.appLanguageCode) {
    'en' => const Locale('en'),
    'my' => const Locale('my'),
    _ => null,
  };
}
