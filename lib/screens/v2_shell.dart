import '../models/known_flags.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:jovial_svg/jovial_svg.dart';

import '../models/app_settings.dart';
import '../models/server_flag.dart';
import '../models/server_item.dart';
import '../providers/providers.dart';
import '../services/exit_ip_service.dart';
import '../tunnel/local_port_plan.dart';
import '../services/vpn_engine.dart';
import '../utils/socks5_credentials.dart';
import '../shared/ui/server_avatar.dart';
import 'servers_tab.dart';
import 'settings_tab.dart';
import 'v2_actions.dart';
import '../v2/v2_access.dart';

const _green = Color(0xFF4FC27F);

/// Delay through the running core, in ms, like a URL test in Hiddify:
/// the second request on an open connection is the one that is timed.
/// Null means nothing came back.
final _checkProvider = FutureProvider.autoDispose<int?>((ref) async {
  final connected = ref.watch(
    vpnStateProvider.select((a) => a.value?.status == VpnStatus.connected),
  );
  ref.watch(serversProvider.select((s) => s.activeServer?.id));
  final switching = ref.watch(vpnServerSwitchInProgressProvider);
  if (!connected || switching) return null;
  // One 4 second budget, so a dead config shows quickly. A refused first try
  // (the core is still getting ready) leaves time for another.
  final total = Stopwatch()..start();
  while (total.elapsedMilliseconds < 3500) {
    if (!ref.mounted) return null;
    final port = ActiveLocalPorts().httpPort ??
        ref.read(settingsNotifierProvider).value?.httpPort ??
        const AppSettings().httpPort;
    final left = Duration(milliseconds: 4000 - total.elapsedMilliseconds);
    final delay = await _urlTest(port, left);
    if (delay != null) return delay;
    await Future<void>.delayed(const Duration(milliseconds: 500));
  }
  return null;
});

/// Address and country of the exit, asked once the tunnel is known to work.
final _exitProvider = FutureProvider.autoDispose<ExitIp?>((ref) async {
  final delay = await ref.watch(_checkProvider.future);
  if (delay == null || !ref.mounted) return null;
  final port = ActiveLocalPorts().httpPort ??
      ref.read(settingsNotifierProvider).value?.httpPort ??
      const AppSettings().httpPort;
  return ref.read(exitIpLookupProvider)(port);
});


Future<int?> _urlTest(int port, Duration limit) async {
  // the same site the list's ping uses: a Cloudflare Worker server cannot
  // reach Cloudflare's own test host, though the config works elsewhere
  const host = 'connectivitycheck.gstatic.com';
  Socket? socket;

  // One tunnel, written by hand so the timed request cannot open a new one.
  Future<int?> run() async {
    final tunnel = socket = await Socket.connect(
      InternetAddress.loopbackIPv4,
      port,
      timeout: limit,
    );
    final input = StreamIterator(tunnel);
    var seen = '';

    Future<bool> ask(String request, String status) async {
      tunnel.write(request);
      while (!seen.contains('\r\n\r\n')) {
        if (!await input.moveNext()) return false;
        seen += latin1.decode(input.current);
      }
      final end = seen.indexOf('\r\n\r\n');
      final ok = seen.substring(0, seen.indexOf('\r\n')).contains(status);
      seen = seen.substring(end + 4);
      return ok;
    }

    final login = Socks5Credentials();
    final auth = login.username.isEmpty
        ? ''
        : 'Proxy-Authorization: Basic '
            '${base64.encode(utf8.encode('${login.username}:${login.password}'))}'
            '\r\n';
    final used = Stopwatch()..start();
    if (!await ask('CONNECT $host:80 HTTP/1.1\r\nHost: $host:80\r\n$auth\r\n',
        ' 200')) {
      return null;
    }
    const get = 'GET /generate_204 HTTP/1.1\r\nHost: $host\r\n\r\n';
    if (!await ask(get, ' 204')) return null;
    final first = used.elapsedMilliseconds;
    try {
      // give up before the outer limit does, so the first answer still counts
      final left = limit - used.elapsed - const Duration(milliseconds: 200);
      if (!await ask(get, ' 204').timeout(left)) return first;
    } catch (_) {
      return first;
    }
    return used.elapsedMilliseconds - first;
  }

  try {
    return await run().timeout(limit);
  } catch (_) {
    return null;
  } finally {
    socket?.destroy();
  }
}

Widget _flag(ServerItem server, FlagArt? exit, [double size = 28]) {
  if (exit != null) rememberFlag(server.id, exit);
  final ServerFlag? flag = exit ?? knownFlags[server.id] ?? server.flag;
  if (flag is FlagArt) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: SizedBox.square(
        dimension: size,
        child: ScalableImageWidget.fromSISource(
          si: ScalableImageSource.fromSI(rootBundle, flag.assetPath),
          fit: BoxFit.cover,
          // a little left of centre, so hoist-side emblems stay whole
          // Myanmar's star sits in the middle of the flag
          alignment: flag.code == 'mm'
              ? Alignment.center
              : const Alignment(-0.5, 0),
        ),
      ),
    );
  }
  return ServerAvatar(flag: flag, protocol: server.protocol, size: size);
}

class V2Shell extends ConsumerStatefulWidget {
  const V2Shell({super.key});

  @override
  ConsumerState<V2Shell> createState() => _V2ShellState();
}

class _V2ShellState extends ConsumerState<V2Shell> {
  int _tab = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => ensureFreeSub(ref));
    WidgetsBinding.instance.addPostFrameCallback((_) => _select(0));
  }

  // ServersTab reads these to know whether it is on screen.
  void _select(int tab) {
    if (!mounted) return;
    ref.read(homeTabIndexProvider.notifier).set(tab == 1 ? 0 : 1);
    ref.read(homeTabPageProvider.notifier).set(tab == 1 ? 0.0 : 1.0);
    setState(() => _tab = tab);
  }

  @override
  Widget build(BuildContext context) {
    final pages = <Widget>[
      TickerMode(enabled: _tab == 0, child: _Home(onPickServer: () => _select(1))),
      const ServersTab(listOnly: true),
      const SettingsTab(),
    ];
    return PopScope(
      canPop: _tab == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _select(0);
      },
      child: Scaffold(
        backgroundColor: _tab == 0 ? Colors.black : null,
        resizeToAvoidBottomInset: false,
        body: IndexedStack(
          index: _tab,
          children: [
            for (var i = 0; i < pages.length; i++)
              TickerMode(enabled: i == _tab, child: pages[i]),
          ],
        ),
        bottomNavigationBar: Container(
          decoration: const BoxDecoration(
            color: Color(0xFF000000),
            border: Border(top: BorderSide(color: Color(0x22FFFFFF))),
          ),
          child: SafeArea(
            top: false,
            child: SizedBox(
              height: 72,
              child: Row(children: [
                _item(Icons.home_outlined, 'Home', 0),
                _item(Icons.settings_outlined, 'Settings', 2),
              ]),
            ),
          ),
        ),
      ),
    );
  }

  Widget _item(IconData icon, String label, int i) {
    final selected = i == _tab;
    const grey = Color(0xFF9AA0A6);
    return Expanded(
      child: InkWell(
        onTap: () => _select(i),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, color: selected ? _green : grey, size: 28),
            const SizedBox(height: 4),
            Text(
              label,
              style: TextStyle(
                color: selected ? _green : grey,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Glass look without a blur, which would cost battery: a see-through white
/// wash, brighter at the top left, inside a thin light edge.
BoxDecoration _box(double radius, {bool bright = false}) => BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: bright
            ? const [Color(0x38FFFFFF), Color(0x1CFFFFFF)]
            : const [Color(0x26FFFFFF), Color(0x12FFFFFF)],
      ),
      borderRadius: BorderRadius.circular(radius),
      border: Border.all(color: Color(bright ? 0x80FFFFFF : 0x55FFFFFF)),
    );

/// The address sites see through the connection, hidden until tapped.
class _IpLine extends ConsumerStatefulWidget {
  final String details;
  final bool showIp;
  const _IpLine({required this.details, required this.showIp});

  @override
  ConsumerState<_IpLine> createState() => _IpLineState();
}

class _IpLineState extends ConsumerState<_IpLine> {
  bool _show = false;

  static String _mask(String ip) {
    final sep = ip.contains(':') ? ':' : '.';
    final parts = ip.split(sep);
    return '${parts.first}$sep*$sep*$sep${parts.last}';
  }

  @override
  Widget build(BuildContext context) {
    final ip = widget.showIp ? ref.watch(_exitProvider).value?.ip : null;
    return GestureDetector(
      onTap: ip == null ? null : () => setState(() => _show = !_show),
      child: Text(
        [if (ip != null) _show ? ip : _mask(ip), widget.details].join(' · '),
        maxLines: _show ? 2 : 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(
          color: Color(0xE6FFFFFF),
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

/// AmneziaWG version, told apart by the options the config uses.
String _awgName(String config) {
  bool has(String keys) => RegExp(
        '^\\s*($keys)\\s*=',
        multiLine: true,
        caseSensitive: false,
      ).hasMatch(config);
  final ranged = RegExp(
    r'^\s*PersistentKeepalive\s*=\s*\d+-\d+',
    multiLine: true,
    caseSensitive: false,
  ).hasMatch(config);
  if (ranged || has('headerprotectionkey|contentpaddingaddition|rekeyaftertime|rekeytimeout|rejectaftertime|keepalivetimeout|maxhandshakeattempts|randomtrailers|disablecookies')) return 'AWG 3.x';
  final rangedHeaders = RegExp(
    r'^\s*H[1-4]\s*=\s*\d+-\d+',
    multiLine: true,
    caseSensitive: false,
  ).hasMatch(config);
  if (rangedHeaders || has('s3|s4')) return 'AWG 2.0';
  if (has('i[1-5]')) return 'AWG 1.5';
  if (has('jc|s1|s2|h1')) return 'AWG 1.0';
  return 'AWG';
}

/// Protocol, transport and security of a share link, e.g. VLESS · TCP · REALITY.
String _details(ServerItem server) {
  final parts = [server.protocol];
  if (server.protocol.toUpperCase() == 'AWG') return _awgName(server.config);
  try {
    final config = server.config.trim();
    if (config.startsWith('vmess://')) {
      var body = config.substring(8).split('#').first;
      body = base64.normalize(body);
      final json = jsonDecode(utf8.decode(base64.decode(body))) as Map;
      parts.addAll(['${json['net'] ?? ''}', '${json['tls'] ?? ''}']);
    } else if (config.startsWith('vless://') ||
        config.startsWith('trojan://')) {
      final query = Uri.parse(config.split('#').first).queryParameters;
      parts.addAll([query['type'] ?? 'tcp', query['security'] ?? '']);
    }
  } catch (_) {
    // An unusual link: show the protocol alone.
  }
  return parts
      .where((p) => p.isNotEmpty && p != 'none')
      .map((p) => p.toUpperCase())
      .join(' · ');
}

class _Home extends ConsumerWidget {
  final VoidCallback onPickServer;
  const _Home({required this.onPickServer});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final vpn = ref.watch(vpnStateProvider).value;
    final status = vpn?.status ?? VpnStatus.disconnected;
    final server = ref.watch(serversProvider.select((s) => s.activeServer));
    // subscription servers show the subscription's name, manual ones their own
    final subId = server?.subscriptionId;
    final subName = ref
        .watch(subscriptionsProvider)
        .value
        ?.where((x) => x.id == subId)
        .firstOrNull
        ?.name;
    final switching = ref.watch(vpnServerSwitchInProgressProvider);
    final on = status == VpnStatus.connected && !switching;
    final busy = switching ||
        status == VpnStatus.connecting ||
        status == VpnStatus.disconnecting;
    final check = on ? ref.watch(_checkProvider) : null;
    final checking = check?.isLoading ?? false;
    final delay = checking ? null : check?.value;
    final broken = on && !checking && delay == null;
    final accent = broken ? Colors.redAccent : _green;
    final my = Localizations.localeOf(context).languageCode == 'my';
    final label = busy
        ? (my ? 'ခဏစောင့်ပါ…' : 'Please wait…')
        : !on
            ? (my ? 'ချိတ်ဆက်မထားပါ' : 'Disconnected')
            : checking
                ? (my ? 'စစ်ဆေးနေသည်…' : 'Checking…')
                : broken
                    ? (my ? 'Config မှားနေသည်' : 'Config error')
                    : (my ? 'ချိတ်ဆက်ပြီး' : 'Connected');
    final error = vpn?.errorMessage;

    final flag = server == null
        ? null
        : (on && !checking && !broken
                ? ref.watch(_exitProvider).whenOrNull(
                    skipLoadingOnReload: false,
                    skipLoadingOnRefresh: false,
                    data: (e) => e?.flag,
                  )
                : null) ??
            knownFlags[server.id] ??
            server.flag;
    final country = flag is FlagArt
        ? (my ? _countriesMy[flag.code] : null) ??
            _countries[flag.code] ??
            flag.code.toUpperCase()
        : server?.displayName ?? '';
    final d = (on ? vpn?.duration : null) ?? Duration.zero;
    String two(int n) => n.toString().padLeft(2, '0');
    String mbps(int? b) => ((on ? b ?? 0 : 0) * 8 / 1000000).toStringAsFixed(1);
    const grey = TextStyle(color: Color(0xFF9AA3AD), fontSize: 13);

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Stack(children: [
        Positioned.fill(
          child: Image.asset('assets/v2/map_bg.png', fit: BoxFit.cover),
        ),
        SafeArea(
        child: LayoutBuilder(
          builder: (context, box) => SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: box.maxHeight - 24),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Column(children: [
                    Row(children: [
                      Image.asset('assets/v2/logo.png', height: 52),
                      const SizedBox(width: 10),
                      const Expanded(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: Text.rich(
                            TextSpan(text: 'V2Client', children: [
                              TextSpan(
                                text: '  |  ',
                                style: TextStyle(
                                    color: Color(0xFF8A929A), fontSize: 16),
                              ),
                              TextSpan(
                                text: 'Secure Fast',
                                style: TextStyle(color: _green, fontSize: 16),
                              ),
                            ]),
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 22,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ),
                      IconButton(
                        onPressed: () => V2Actions.addServer?.call(),
                        icon: SizedBox.square(
                          dimension: 28,
                          child: Stack(alignment: Alignment.center, children: [
                            for (final size in const [Size(22, 2.5), Size(2.5, 22)])
                              Container(
                                width: size.width,
                                height: size.height,
                                decoration: BoxDecoration(
                                  color: Colors.white,
                                  borderRadius: BorderRadius.circular(3),
                                ),
                              ),
                          ]),
                        ),
                      ),
                    ]),
                    const SizedBox(height: 16),
                    _nameBox(
                      onPickServer,
                      Row(children: [
                        if (subName != null) ...[
                          const Icon(Icons.link_rounded,
                              color: _green, size: 22),
                          const SizedBox(width: 10),
                        ],
                        Expanded(
                          child: Text(
                            subName ?? server?.displayName ?? 'Select a server',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: _title,
                          ),
                        ),
                        if (on && !broken && !checking)
                          Container(
                            margin: const EdgeInsets.only(left: 8, right: 8),
                            padding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 3),
                            decoration: ShapeDecoration(
                              color: _green.withValues(alpha: 0.15),
                              shape: StadiumBorder(
                                side: BorderSide(
                                    color: _green.withValues(alpha: 0.35)),
                              ),
                            ),
                            child: Text(my ? 'သုံးနေသည်' : 'Active',
                                style: const TextStyle(
                                    color: _green, fontSize: 13)),
                          ),
                        const Icon(Icons.chevron_right_rounded,
                            color: Colors.white),
                      ]),
                    ),
                  ]),
                  Column(children: [
                    const SizedBox(height: 16),
                    Text(
                      '${two(d.inHours)}:${two(d.inMinutes % 60)}:${two(d.inSeconds % 60)}',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 40,
                        fontWeight: FontWeight.w500,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                    const SizedBox(height: 30),
                    Stack(alignment: Alignment.center, children: [
                      GestureDetector(
                        onTap: busy && status != VpnStatus.connecting
                            ? null
                            : () => V2Actions.toggle?.call(status),
                        child: SizedBox.square(
                            dimension: 210,
                            child: Center(
                              child: Container(
                                width: 156,
                                height: 156,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: on
                                      ? (broken
                                          ? accent
                                          : const Color(0xFF1FA34A))
                                      : const Color(0xFF26282C),
                                  boxShadow: [
                                    if (on)
                                      BoxShadow(
                                        color: (broken
                                                ? accent
                                                : const Color(0xFF1FA34A))
                                            .withValues(alpha: 0.45),
                                        blurRadius: 40,
                                        spreadRadius: 4,
                                      ),
                                  ],
                                ),
                                child: const Icon(
                                    Icons.power_settings_new_rounded,
                                    size: 76,
                                    color: Colors.white),
                              ),
                            ),
                          ),
                        ),
                    ]),
                    const SizedBox(height: 18),
                    Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                      Icon(Icons.circle,
                          size: 12, color: on ? accent : Colors.grey),
                      const SizedBox(width: 8),
                      Text(label, style: _title),
                    ]),
                    const SizedBox(height: 8),
                    if (on && !checking)
                      InkWell(
                        onTap: () => ref.invalidate(_checkProvider),
                        child: Text(
                          broken ? '↻ Check config' : '↻ $delay ms',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 15,
                          ),
                        ),
                      ),
                    const SizedBox(height: 14),
                    Wrap(
                      alignment: WrapAlignment.center,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 8,
                      children: [
                        // a white arrow where the colon was
                        Row(mainAxisSize: MainAxisSize.min, children: [
                          const Text('Download', style: grey),
                          const Icon(Icons.arrow_downward_rounded,
                              color: Colors.white, size: 16),
                          Text(' ${mbps(vpn?.downloadSpeed)} Mbps', style: grey),
                        ]),
                        const Text('|', style: grey),
                        // a white arrow where the colon was
                        Row(mainAxisSize: MainAxisSize.min, children: [
                          const Text('Upload', style: grey),
                          const Icon(Icons.arrow_upward_rounded,
                              color: Colors.white, size: 16),
                          Text(' ${mbps(vpn?.uploadSpeed)} Mbps', style: grey),
                        ]),
                      ],
                    ),
                    if (error != null && !on && !busy)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Text(error,
                            textAlign: TextAlign.center,
                            maxLines: 4,
                            style: const TextStyle(color: Colors.redAccent)),
                      ),
                    const SizedBox(height: 28),
                  ]),
                  Padding(
                    padding: const EdgeInsets.only(top: 20, bottom: 40),
                    child: _card(
                      onPickServer,
                      Row(children: [
                        if (server != null) ...[
                          ClipOval(
                            child: _flag(
                                server, flag is FlagArt ? flag : null, 40),
                          ),
                          const SizedBox(width: 14),
                        ],
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(server == null ? 'No server' : country,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: _title),
                              if (server != null)
                                _IpLine(
                                  details: _details(server),
                                  showIp: on && !checking && !broken,
                                ),
                            ],
                          ),
                        ),
                        const Icon(Icons.chevron_right_rounded,
                            color: Colors.white),
                      ]),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
      ]),
    );
  }

  /// Box for the config name, styled like the server card.
  Widget _nameBox(VoidCallback onTap, Widget child) => GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
          // fully rounded with a faint rim
          decoration: BoxDecoration(
            color: const Color(0xB31C1D21),
            borderRadius: BorderRadius.circular(40),
            border: Border.all(color: const Color(0x40FFFFFF)),
          ),
          child: child,
        ),
      );

  /// Flat dark grey card.
  Widget _card(VoidCallback onTap, Widget child) => GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 5),
          decoration: _cardBox,
          child: child,
        ),
      );
}

/// Flat dark grey, no rim.
final _cardBox = BoxDecoration(
  color: const Color(0xB31C1D21),
  borderRadius: BorderRadius.circular(18),
);

const _title = TextStyle(
  color: Colors.white,
  fontSize: 18,
  fontWeight: FontWeight.w700,
);

const _countriesMy = {
  'sg': 'စင်ကာပူ', 'mm': 'မြန်မာ', 'th': 'ထိုင်း', 'jp': 'ဂျပန်',
  'us': 'အမေရိကန်', 'gb': 'ဗြိတိန်', 'de': 'ဂျာမနီ', 'nl': 'နယ်သာလန်',
  'fr': 'ပြင်သစ်', 'hk': 'ဟောင်ကောင်', 'tw': 'ထိုင်ဝမ်',
  'kr': 'တောင်ကိုရီးယား', 'in': 'အိန္ဒိယ', 'my': 'မလေးရှား', 'vn': 'ဗီယက်နမ်',
};

const _countries = {
  'sg': 'Singapore', 'mm': 'Myanmar', 'th': 'Thailand', 'jp': 'Japan',
  'us': 'United States', 'gb': 'United Kingdom', 'de': 'Germany',
  'nl': 'Netherlands', 'fr': 'France', 'hk': 'Hong Kong', 'tw': 'Taiwan',
  'kr': 'South Korea', 'in': 'India', 'my': 'Malaysia', 'vn': 'Vietnam',
};

