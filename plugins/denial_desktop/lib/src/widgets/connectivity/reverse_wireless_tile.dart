import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart' show Icons;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:denial_flutter_sdk/localization.dart';
import 'package:denial_flutter_sdk/system_services.dart';

import '../../desktop/settings_application.dart';
import '../shade/quick_settings_tiles.dart';
import '../shade/shade_live_scope.dart';

const String _revchgDevPath = '/dev/sc96281_wls';
const String _revchgCtlPath = '/usr/lib/bixi/bixi-revchg-ctl';
const Duration _revchgStatusTimeout = Duration(seconds: 3);
const Duration _revchgCommandTimeout = Duration(seconds: 20);

/// Control-center tile for the SC96281 reverse wireless charging coil.
///
/// Status comes from `/usr/lib/bixi/bixi-revchg-ctl status` when the helper is
/// installed, or straight from the driver's `/dev/sc96281_wls` node. Polling
/// only runs while the shade is open and live.
class ReverseWirelessTile extends ConsumerStatefulWidget {
  const ReverseWirelessTile({super.key, this.active = true});

  /// True while the tile is shown in an active shade page. When false, the
  /// tile avoids polling reverse charging state.
  final bool active;

  /// Whether the reverse charging hardware node or its helper is installed.
  static bool isAvailable() {
    try {
      return File(_revchgDevPath).existsSync() ||
          File(_revchgCtlPath).existsSync();
    } on Object {
      return false;
    }
  }

  @override
  ConsumerState<ReverseWirelessTile> createState() =>
      _ReverseWirelessTileState();
}

class _ReverseWirelessTileState extends ConsumerState<ReverseWirelessTile> {
  static const Duration _pollInterval = Duration(seconds: 2);

  Timer? _poll;
  AppLifecycleListener? _lifecycle;
  bool _live = false;
  bool _displayVisible = true;
  bool _refreshing = false;
  int _generation = 0;
  bool _busy = false;
  bool _failed = false;
  _ReverseWirelessStatus _status = _ReverseWirelessStatus.off;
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
  void didUpdateWidget(covariant ReverseWirelessTile oldWidget) {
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
      final status = await _readStatus();
      if (!mounted || !_live || _busy || generation != _generation) return;
      final changed =
          status.available != _status.available ||
          status.active != _status.active ||
          status.transfer != _status.transfer ||
          status.waiting != _status.waiting;
      if (changed) {
        setState(() {
          _status = status;
          _failed = false;
        });
      }
    } finally {
      _refreshing = false;
    }
  }

  Future<void> _toggle() async {
    if (_busy || !_status.available) return;
    _generation += 1;
    ref.read(hapticsServiceProvider).pulse();
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      final enable = !_status.active;
      final ok = await _setEnabled(enable);
      if (!mounted) return;
      if (ok) {
        setState(() {
          _status = _status.withActive(enable);
          _failed = false;
        });
      } else {
        setState(() => _failed = true);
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

  Future<bool> _setEnabled(bool enable) async {
    final ctl = File(_revchgCtlPath);
    if (await _isExecutable(ctl)) {
      return _runPrivileged(_revchgCtlPath, <String>[enable ? 'on' : 'off']);
    }
    final dev = File(_revchgDevPath);
    try {
      if (!await dev.exists()) return false;
      await dev.writeAsString(enable ? '1\n' : '0\n', flush: true);
      return true;
    } on Object {
      return false;
    }
  }

  Future<bool> _runPrivileged(String executable, List<String> arguments) async {
    try {
      final result = await Process.run(
        'pkexec',
        <String>[executable, ...arguments],
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      ).timeout(_revchgCommandTimeout);
      return result.exitCode == 0;
    } on Object {
      return false;
    }
  }

  Future<_ReverseWirelessStatus> _readStatus() async {
    final hasCtl = await _isExecutable(File(_revchgCtlPath));
    if (hasCtl) {
      final output = await _captureStatus();
      if (output != null) {
        final parsed = _parseStatus(output);
        if (parsed != null) return parsed;
      }
    }
    final dev = File(_revchgDevPath);
    try {
      if (await dev.exists()) {
        final parsed = _parseStatus(await dev.readAsString());
        if (parsed != null) return parsed;
      }
    } on Object {
      // Unreadable device node; keep the last known state below.
    }
    if (hasCtl) {
      // The helper reports available=0 without the node; if the status call
      // itself failed, still treat a missing node as unavailable.
      if (!await File(_revchgDevPath).exists()) {
        return _ReverseWirelessStatus.unavailable;
      }
      return _ReverseWirelessStatus(
        available: true,
        active: _status.active,
        transfer: _status.transfer,
        waiting: _status.waiting,
      );
    }
    return _ReverseWirelessStatus.unavailable;
  }

  Future<String?> _captureStatus() async {
    try {
      final result = await Process.run(
        _revchgCtlPath,
        const <String>['status'],
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      ).timeout(_revchgStatusTimeout);
      if (result.exitCode != 0) return null;
      final stdout = result.stdout.toString();
      return stdout.trim().isEmpty ? null : stdout;
    } on Object {
      return null;
    }
  }

  Future<bool> _isExecutable(File file) async {
    try {
      if (!await file.exists()) return false;
      final stat = await file.stat();
      return (stat.mode & 0x49) != 0;
    } on Object {
      return false;
    }
  }

  _ReverseWirelessStatus? _parseStatus(String output) {
    final fields = _parseFields(output);
    if (fields == null) return null;
    final availableFlag = fields['available'];
    if (availableFlag == '0' ||
        availableFlag == 'false' ||
        availableFlag == 'no') {
      return _ReverseWirelessStatus.unavailable;
    }
    final state = (fields['state'] ?? fields['phase'] ?? fields['status'] ?? '')
        .trim();
    final activeFlag =
        (fields['active'] ?? fields['enabled'] ?? fields['enable_tx'] ?? '')
            .trim();
    final active =
        activeFlag == '1' ||
        activeFlag == 'true' ||
        activeFlag == 'yes' ||
        activeFlag == 'on' ||
        state == 'transfer' ||
        state == 'power_transfer' ||
        state == 'wait_ping' ||
        state == 'pinging' ||
        state == 'on' ||
        state == 'active';
    return _ReverseWirelessStatus(
      available: true,
      active: active,
      transfer: state == 'transfer' || state == 'power_transfer',
      waiting: state == 'wait_ping' || state == 'pinging',
    );
  }

  /// Reads key=value lines, a single key=value status line or a JSON object.
  Map<String, String>? _parseFields(String output) {
    final trimmed = output.trim();
    if (trimmed.isEmpty) return null;
    if (trimmed.startsWith('{')) {
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is Map<String, Object?>) {
          final fields = <String, String>{};
          for (final entry in decoded.entries) {
            final value = entry.value;
            if (value != null) {
              fields[entry.key.toLowerCase()] = value.toString().toLowerCase();
            }
          }
          if (fields.isNotEmpty) return fields;
        }
      } on Object {
        // Not JSON; fall through to key=value fields.
      }
    }
    final fields = <String, String>{};
    for (final token in trimmed.split(RegExp(r'[\s,;]+'))) {
      final index = token.indexOf('=');
      if (index <= 0 || index == token.length - 1) continue;
      final key = token.substring(0, index).trim().toLowerCase();
      final value = token.substring(index + 1).trim().toLowerCase();
      if (key.isNotEmpty && value.isNotEmpty) fields[key] = value;
    }
    return fields.isEmpty ? null : fields;
  }

  @override
  Widget build(BuildContext context) {
    if (!_live) {
      return _frozen ?? const SizedBox.shrink();
    }
    final l10n = context.l10n;
    final status = _status;
    final subtitle = _failed
        ? l10n.commonError
        : _busy
        ? l10n.commonLoading
        : !status.available
        ? l10n.commonUnavailable
        : status.transfer
        ? l10n.batteryCharging
        : status.active
        ? l10n.commonOn
        : l10n.commonOff;
    return _frozen = QuickTile(
      icon: status.transfer
          ? Icons.battery_charging_full_rounded
          : Icons.bolt_rounded,
      title: 'Reverse wireless charging',
      subtitle: subtitle,
      active: status.active,
      enabled: status.available && !_busy,
      busy: _busy,
      onTap: _toggle,
      onLongPress: () {
        ref.read(hapticsServiceProvider).heavyClick();
        openDenialSettingsPage(ref, 'battery');
      },
    );
  }
}

class _ReverseWirelessStatus {
  const _ReverseWirelessStatus({
    required this.available,
    required this.active,
    required this.transfer,
    required this.waiting,
  });

  static const _ReverseWirelessStatus unavailable = _ReverseWirelessStatus(
    available: false,
    active: false,
    transfer: false,
    waiting: false,
  );

  static const _ReverseWirelessStatus off = _ReverseWirelessStatus(
    available: true,
    active: false,
    transfer: false,
    waiting: false,
  );

  final bool available;
  final bool active;
  final bool transfer;
  final bool waiting;

  _ReverseWirelessStatus withActive(bool value) => _ReverseWirelessStatus(
    available: available,
    active: value,
    transfer: value ? transfer : false,
    waiting: value ? waiting : false,
  );
}
