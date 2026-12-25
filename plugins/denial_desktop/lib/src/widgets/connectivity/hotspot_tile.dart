import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:material_ui/material_ui.dart' show Icons;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:denial_flutter_sdk/localization.dart';
import 'package:denial_flutter_sdk/system_services.dart';

import '../../desktop/settings_application.dart';
import '../shade/quick_settings_tiles.dart';
import '../shade/shade_live_scope.dart';

const String _hotspotStatusPath = '/run/bixi-hotspot/status.json';
const String _hotspotCtlPath = '/usr/lib/bixi/bixi-hotspot-ctl';
const String _hotspotProfileName = 'Denial Hotspot';
const Duration _hotspotStatusTimeout = Duration(seconds: 3);
const Duration _hotspotCommandTimeout = Duration(seconds: 30);

/// Control-center tile for the portable Wi-Fi hotspot.
///
/// It follows the hostapd helper's `/run/bixi-hotspot/status.json` and falls
/// back to NetworkManager's `Denial Hotspot` profile, so the tile reflects
/// either backend. Polling only runs while the shade is open and live.
class HotspotTile extends ConsumerStatefulWidget {
  const HotspotTile({super.key, this.active = true});

  /// True while the tile is shown in an active shade page. When false, the
  /// tile avoids polling hotspot state.
  final bool active;

  @override
  ConsumerState<HotspotTile> createState() => _HotspotTileState();
}

class _HotspotTileState extends ConsumerState<HotspotTile> {
  static const Duration _pollInterval = Duration(seconds: 2);

  Timer? _poll;
  AppLifecycleListener? _lifecycle;
  bool _live = false;
  bool _displayVisible = true;
  bool _refreshing = false;
  int _generation = 0;
  bool _busy = false;
  bool _failed = false;
  bool _active = false;
  bool _nmActive = false;
  String? _ssid;
  Widget? _frozen;

  static bool _isDisplayVisible(AppLifecycleState? state) =>
      state == null ||
      state == AppLifecycleState.resumed ||
      state == AppLifecycleState.inactive;

  @override
  void initState() {
    super.initState();
    _displayVisible = _isDisplayVisible(
      WidgetsBinding.instance.lifecycleState,
    );
    _lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        final visible = _isDisplayVisible(state);
        if (visible == _displayVisible) return;
        _displayVisible = visible;
        _syncLive();
      },
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncLive();
  }

  @override
  void didUpdateWidget(covariant HotspotTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active) _syncLive();
  }

  @override
  void dispose() {
    _lifecycle?.dispose();
    _lifecycle = null;
    _poll?.cancel();
    super.dispose();
  }

  /// Runs the periodic refresh only while the shade is live.
  void _syncLive() {
    if (!mounted) return;
    final live =
        widget.active && _displayVisible && ShadeLiveScope.of(context);
    if (live == _live) return;
    _live = live;
    _poll?.cancel();
    _poll = null;
    if (!live) return;
    unawaited(_refresh());
    _poll = Timer.periodic(_pollInterval, (_) {
      unawaited(_refresh());
    });
  }

  Future<void> _refresh() async {
    if (_refreshing || _busy || !_live) return;
    final generation = _generation;
    _refreshing = true;
    try {
      var active = false;
      String? ssid;
      final status = await _readJson(_hotspotStatusPath);
      final rawActive = status?['active'];
      if (rawActive == true || rawActive == 1 || rawActive == 'true') {
        active = true;
        final rawSsid = status?['ssid'];
        if (rawSsid is String && rawSsid.trim().isNotEmpty) {
          ssid = rawSsid.trim();
        }
      }
      var nmActive = false;
      if (!active) {
        nmActive = await _networkManagerHotspotActive();
        active = nmActive;
      }
      if (!mounted || !_live || _busy || generation != _generation) return;
      if (active != _active || ssid != _ssid || nmActive != _nmActive) {
        setState(() {
          _active = active;
          _ssid = ssid;
          _nmActive = nmActive;
          _failed = false;
        });
      }
    } finally {
      _refreshing = false;
    }
  }

  Future<void> _toggle() async {
    if (_busy) return;
    _generation += 1;
    ref.read(hapticsServiceProvider).pulse();
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      if (_active) {
        final ok = await _stopHotspot();
        if (!mounted) return;
        if (ok) {
          setState(() {
            _active = false;
            _ssid = null;
            _nmActive = false;
            _failed = false;
          });
        } else {
          setState(() => _failed = true);
        }
      } else {
        final started = await _startHotspot();
        if (!mounted) return;
        if (started.ok) {
          setState(() {
            _active = true;
            _ssid = started.ssid;
            _nmActive = !started.helper;
            _failed = false;
          });
        } else {
          setState(() => _failed = true);
        }
      }
    } on Object {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) {
        setState(() => _busy = false);
        if (_live) unawaited(_refresh());
      }
    }
  }

  Future<({bool ok, bool helper, String? ssid})> _startHotspot() async {
    final hasCtl = await File(_hotspotCtlPath).exists();
    if (!hasCtl) {
      final ok = await _run(
        'nmcli',
        const <String>['con', 'up', 'id', _hotspotProfileName],
        timeout: _hotspotCommandTimeout,
      );
      return (ok: ok, helper: false, ssid: null);
    }
    final config = await _loadOrCreateConfig();
    if (config == null) {
      // A saved file that exists but is unusable: Settings falls back to the
      // NetworkManager profile, so the tile does the same.
      final ok = await _run(
        'nmcli',
        const <String>['con', 'up', 'id', _hotspotProfileName],
        timeout: _hotspotCommandTimeout,
      );
      return (ok: ok, helper: false, ssid: null);
    }
    if (_nmActive) {
      await _run(
        'nmcli',
        const <String>['con', 'down', 'id', _hotspotProfileName],
        timeout: _hotspotStatusTimeout,
      );
    }
    final arguments = <String>[
      'start',
      config.ssid,
      config.band,
      config.standard,
      config.security,
      config.hidden ? '1' : '0',
      if (config.security != 'open' && config.password.isNotEmpty)
        config.password,
    ];
    final ok = await _runPrivileged(_hotspotCtlPath, arguments);
    return (ok: ok, helper: true, ssid: ok ? config.ssid : null);
  }

  Future<bool> _stopHotspot() async {
    final hasCtl = await File(_hotspotCtlPath).exists();
    // Both backends may have been touched across restarts; stopping either
    // that is not running is harmless.
    final nmStopped = await _run(
      'nmcli',
      const <String>['con', 'down', 'id', _hotspotProfileName],
      timeout: _hotspotCommandTimeout,
    );
    if (!hasCtl) return nmStopped;
    final ctlStopped = await _runPrivileged(
      _hotspotCtlPath,
      const <String>['stop'],
    );
    return ctlStopped || nmStopped;
  }

  Future<bool> _run(
    String executable,
    List<String> arguments, {
    Duration timeout = _hotspotStatusTimeout,
  }) async {
    try {
      final result = await Process.run(
        executable,
        arguments,
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      ).timeout(timeout);
      return result.exitCode == 0;
    } on Object {
      return false;
    }
  }

  Future<bool> _runPrivileged(String executable, List<String> arguments) =>
      _run(
        'pkexec',
        <String>[executable, ...arguments],
        timeout: _hotspotCommandTimeout,
      );

  Future<String?> _capture(String executable, List<String> arguments) async {
    try {
      final result = await Process.run(
        executable,
        arguments,
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      ).timeout(_hotspotStatusTimeout);
      if (result.exitCode != 0) return null;
      final stdout = result.stdout.toString();
      return stdout.trim().isEmpty ? null : stdout;
    } on Object {
      return null;
    }
  }

  Future<bool> _networkManagerHotspotActive() async {
    final output = await _capture(
      'nmcli',
      const <String>['-t', '-f', 'NAME,TYPE,STATE', 'con', 'show', '--active'],
    );
    if (output == null) return false;
    for (final rawLine in const LineSplitter().convert(output)) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;
      final fields = _splitNmcliFields(line);
      if (fields.isEmpty || fields[0] != _hotspotProfileName) continue;
      if (fields.length < 2) return true;
      final type = fields[1];
      if (type.isEmpty || type.contains('wireless') || type == 'wifi') {
        return true;
      }
    }
    return false;
  }

  /// Splits nmcli terse output, honouring its backslash escapes.
  List<String> _splitNmcliFields(String line) {
    final fields = <String>[];
    final current = StringBuffer();
    for (var index = 0; index < line.length; index++) {
      final char = line[index];
      if (char == '\\' && index + 1 < line.length) {
        index += 1;
        current.write(line[index]);
      } else if (char == ':') {
        fields.add(current.toString());
        current.clear();
      } else {
        current.write(char);
      }
    }
    fields.add(current.toString());
    return fields;
  }

  Future<Map<String, Object?>?> _readJson(String path) async {
    try {
      final file = File(path);
      if (!await file.exists()) return null;
      final text = await file.readAsString();
      if (text.trim().isEmpty) return null;
      final decoded = jsonDecode(text);
      return decoded is Map<String, Object?> ? decoded : null;
    } on Object {
      return null;
    }
  }

  String? _configPath() {
    final environment = Platform.environment;
    final configHome = environment['XDG_CONFIG_HOME']?.trim();
    if (configHome != null && configHome.startsWith('/')) {
      return '$configHome/denial/hotspot.json';
    }
    final home = environment['HOME']?.trim();
    if (home == null || !home.startsWith('/')) return null;
    return '$home/.config/denial/hotspot.json';
  }

  Future<_HotspotConfig?> _loadOrCreateConfig() async {
    final path = _configPath();
    if (path != null) {
      if (await File(path).exists()) {
        final raw = await _readJson(path);
        return raw == null ? null : _parseConfig(raw);
      }
    }
    final config = _HotspotConfig(
      ssid: _defaultSsid(),
      password: _randomPassword(),
      band: 'a',
      standard: '7',
      security: 'wpa2',
      hidden: false,
    );
    if (path != null) {
      try {
        final file = File(path);
        await file.parent.create(recursive: true);
        await file.writeAsString(jsonEncode(config.toJson()), flush: true);
        await Process.run(
          'chmod',
          <String>['600', path],
        ).timeout(_hotspotStatusTimeout);
      } on Object {
        // Without a saved file the helper still starts with this password.
      }
    }
    return config;
  }

  _HotspotConfig? _parseConfig(Map<String, Object?> json) {
    final rawSsid = json['ssid'];
    if (rawSsid is! String || !_isValidSsid(rawSsid)) return null;
    var band = _normalizeBand(json['band']);
    var security = _normalizeSecurity(json['security']);
    final rawPassword = json['password'];
    var password = rawPassword is String ? rawPassword : '';
    if (band == '6ghz') security = 'wpa3';
    if (security == 'open') {
      password = '';
    } else if (!_isValidPassword(password)) {
      return null;
    }
    return _HotspotConfig(
      ssid: rawSsid,
      password: password,
      band: band,
      standard: _normalizeStandard(json['standard']),
      security: security,
      hidden: _parseHidden(json['hidden']),
    );
  }

  String _normalizeBand(Object? raw) {
    if (raw is int) {
      return switch (raw) {
        1 => 'a',
        2 => '6ghz',
        _ => 'bg',
      };
    }
    if (raw is String) {
      final value = raw.trim().toLowerCase().replaceAll(' ', '');
      if (value == 'a' ||
          value == 'a5' ||
          value == '5' ||
          value == '5g' ||
          value == '5ghz') {
        return 'a';
      }
      if (value == '6ghz' ||
          value == '6' ||
          value == '6g' ||
          value == '6e' ||
          value == 'a6') {
        return '6ghz';
      }
      if (value == 'bg' ||
          value == 'bg24' ||
          value == '2.4' ||
          value == '2.4ghz' ||
          value == '24' ||
          value == '2g') {
        return 'bg';
      }
    }
    return 'bg';
  }

  String _normalizeSecurity(Object? raw) {
    if (raw is String) {
      final value = raw.trim().toLowerCase().replaceAll(' ', '');
      if (value == 'open' || value == 'none' || value == 'nopassword') {
        return 'open';
      }
      if (value == 'wpa3' || value == 'sae') return 'wpa3';
      if (value == 'wpa2' || value == 'wpa-psk' || value == 'psk') {
        return 'wpa2';
      }
    }
    return 'wpa2';
  }

  String _normalizeStandard(Object? raw) {
    if (raw is int) {
      return raw == 5 || raw == 6 || raw == 7 ? '$raw' : '7';
    }
    if (raw is String) {
      final value = raw.trim().toLowerCase().replaceAll(' ', '');
      if (value == '5' ||
          value == 'wifi5' ||
          value == 'wi-fi5' ||
          value == 'ac') {
        return '5';
      }
      if (value == '6' ||
          value == 'wifi6' ||
          value == 'wi-fi6' ||
          value == 'ax') {
        return '6';
      }
      if (value == '7' ||
          value == 'wifi7' ||
          value == 'wi-fi7' ||
          value == 'be') {
        return '7';
      }
    }
    return '7';
  }

  bool _parseHidden(Object? raw) {
    if (raw is bool) return raw;
    if (raw is num) return raw != 0;
    if (raw is String) {
      final value = raw.trim().toLowerCase();
      return value == '1' ||
          value == 'true' ||
          value == 'yes' ||
          value == 'hidden';
    }
    return false;
  }

  bool _isValidSsid(String value) {
    if (value.trim().isEmpty || utf8.encode(value).length > 32) return false;
    for (final unit in value.codeUnits) {
      if (unit == 0 || unit < 0x20 || unit == 0x7f) return false;
    }
    // The helper builds hostapd.conf, where these would need escaping.
    if (value.contains('"') || value.contains('\\')) return false;
    return true;
  }

  bool _isValidPassword(String value) {
    if (value.length < 8 || value.length > 63) return false;
    if (value.trim().length < 8) return false;
    for (final unit in value.codeUnits) {
      if (unit < 0x20 || unit > 0x7e || unit == 0x7c) return false;
    }
    return true;
  }

  String _defaultSsid() {
    try {
      final hostname = Platform.localHostname.trim();
      if (_isValidSsid(hostname)) return hostname;
    } on Object {
      // Fall through to the profile name.
    }
    return _hotspotProfileName;
  }

  String _randomPassword() {
    const alphabet = 'abcdefghjkmnpqrstuvwxyzABCDEFGHJKMNPQRSTUVWXYZ23456789';
    var random = Random();
    try {
      random = Random.secure();
    } on Object {
      // Fall back to the time-seeded generator above.
    }
    return List<String>.generate(
      10,
      (_) => alphabet[random.nextInt(alphabet.length)],
    ).join();
  }

  @override
  Widget build(BuildContext context) {
    if (!_live) {
      return _frozen ?? const SizedBox.shrink();
    }
    final l10n = context.l10n;
    final subtitle = _failed
        ? l10n.commonError
        : _busy
        ? l10n.commonLoading
        : !_active
        ? l10n.commonOff
        : (_ssid ?? l10n.commonOn);
    return _frozen = QuickTile(
      icon: Icons.wifi_tethering_rounded,
      title: 'Hotspot',
      subtitle: subtitle,
      active: _active,
      enabled: !_busy,
      busy: _busy,
      wide: true,
      onTap: _toggle,
      onLongPress: () {
        ref.read(hapticsServiceProvider).heavyClick();
        openDenialSettingsPage(ref, 'hotspot');
      },
    );
  }
}

class _HotspotConfig {
  const _HotspotConfig({
    required this.ssid,
    required this.password,
    required this.band,
    required this.standard,
    required this.security,
    required this.hidden,
  });

  final String ssid;
  final String password;
  final String band;
  final String standard;
  final String security;
  final bool hidden;

  Map<String, Object> toJson() => <String, Object>{
    'ssid': ssid,
    'password': password,
    'band': band,
    'standard': standard,
    'security': security,
    'hidden': hidden,
  };
}
