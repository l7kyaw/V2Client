import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/subscription.dart';
import '../providers/providers.dart';

const _freeName = 'Free!!Public!!Server';
const _freeUrl = 'https://ts-sub.mrvpn-reality.workers.dev';
const _paidUrl = 'https://v2client-sub.mrvpn-reality.workers.dev/paid/';
const _buyUrl = 'https://t.me/GYP5009';

/// Adds the built-in free list once; offline, the next start tries again.
Future<void> ensureFreeSub(WidgetRef ref) async {
  try {
    final subs = await ref.read(subscriptionsProvider.future);
    final old = subs.where((s) => s.url.startsWith(_freeUrl)).firstOrNull;
    if (old != null) {
      // earlier builds called it just "Free"
      if (old.name == 'Free') {
        await ref
            .read(storageProvider)
            .upsertSubscription(old.copyWith(name: _freeName));
        ref.invalidate(subscriptionsProvider);
      }
      return;
    }
    await ref
        .read(subscriptionsProvider.notifier)
        .add(const Subscription(id: 'v2free', name: _freeName, url: _freeUrl));
  } catch (_) {}
}

void showV2Access(BuildContext context) => showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => const _AccessSheet(),
    );

class _AccessSheet extends ConsumerStatefulWidget {
  const _AccessSheet();

  @override
  ConsumerState<_AccessSheet> createState() => _AccessSheetState();
}

class _AccessSheetState extends ConsumerState<_AccessSheet> {
  final _code = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _activate() async {
    final code = _code.text.trim();
    if (!RegExp(r'^[A-Za-z0-9-]{4,40}$').hasMatch(code)) {
      setState(() => _error = 'Code မမှန်ပါ');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref.read(subscriptionsProvider.notifier).add(Subscription(
            id: 'v2vip-$code',
            name: 'VIP',
            url: '$_paidUrl$code',
          ));
      if (mounted) Navigator.pop(context);
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = 'မရပါ။ Code၊ သက်တမ်း၊ internet ကို စစ်ပါ';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => Padding(
        padding: EdgeInsets.fromLTRB(
            20, 20, 20, 20 + MediaQuery.viewInsetsOf(context).bottom),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _code,
              decoration: InputDecoration(
                labelText: 'Code ထည့်ရန်',
                errorText: _error,
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: _busy ? null : _activate,
              child: Text(_busy ? 'ခဏစောင့်ပါ…' : 'ဖွင့်မည်'),
            ),
            TextButton(
              onPressed: () => launchUrl(Uri.parse(_buyUrl),
                  mode: LaunchMode.externalApplication),
              child: const Text('ဝယ်ရန် (Telegram)'),
            ),
          ],
        ),
      );
}
