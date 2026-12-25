import 'package:material_ui/material_ui.dart' show Icons;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:denial_flutter_sdk/localization.dart';
import 'package:denial_flutter_sdk/shell_theme.dart';
import 'package:denial_flutter_sdk/system_services.dart';

import '../../desktop/settings_application.dart';
import '../shade/quick_settings_tiles.dart';
import '../shade/shade_live_scope.dart';

class MobileDataTile extends ConsumerStatefulWidget {
  const MobileDataTile({super.key, this.active = true});

  /// True while the tile is shown in an active shade page. When false, the
  /// tile avoids subscribing to live modem state.
  final bool active;

  @override
  ConsumerState<MobileDataTile> createState() => _MobileDataTileState();
}

class _MobileDataTileState extends ConsumerState<MobileDataTile> {
  bool _busy = false;
  bool _switchingSim = false;
  bool _failed = false;
  Widget? _frozen;

  String _dualSimSubtitle(
    MobileSimState activeSim,
    MobileNetworkSnapshot state,
    AppLocalizations l10n,
  ) {
    if (!state.connected) {
      return 'SIM ${activeSim.slot} · ${l10n.mobileDisconnected}';
    }
    final parts = <String>[
      'SIM ${activeSim.slot}',
      if (activeSim.generation.isNotEmpty) activeSim.generation,
      if (activeSim.operatorName.isNotEmpty) activeSim.operatorName,
    ];
    return parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.active || !ShadeLiveScope.of(context)) {
      return _frozen ?? const SizedBox.shrink();
    }
    final state =
        ref.watch(mobileNetworkProvider).value ?? const MobileNetworkSnapshot();
    final l10n = context.l10n;
    final activeSim = state.isDualSim ? state.activeSimState : null;
    final otherSim = state.isDualSim ? state.otherSimState : null;
    final tileActive = state.enabled && state.radioPowered;
    final busy = _busy || _switchingSim;
    final subtitle = _failed
        ? l10n.mobileChangeFailed
        : state.modemPath == null
        ? l10n.mobileUnavailable
        : !state.radioPowered
        ? l10n.commonOff
        : state.locked
        ? l10n.simLocked
        : !state.enabled
        ? l10n.commonOff
        : activeSim != null
        ? _dualSimSubtitle(activeSim, state, l10n)
        : state.connected
        ? (state.operatorName.isEmpty
              ? l10n.mobileConnected
              : state.operatorName)
        : l10n.mobileDisconnected;
    final trailing = otherSim != null && state.radioPowered && state.modemPath != null
        ? _SimSwitchChip(
            targetSlot: otherSim.slot,
            active: tileActive,
            busy: busy,
            onPressed: () async {
              if (busy) return;
              setState(() {
                _switchingSim = true;
                _failed = false;
              });
              try {
                final ok = await ref
                    .read(mobileNetworkServiceProvider)
                    .setSimSlot(otherSim.slot);
                if (!ok && mounted) setState(() => _failed = true);
              } on Object {
                if (mounted) setState(() => _failed = true);
              } finally {
                if (mounted) setState(() => _switchingSim = false);
              }
            },
          )
        : null;
    return _frozen = QuickTile(
      icon: Icons.network_cell_rounded,
      title: l10n.mobileData,
      subtitle: subtitle,
      active: tileActive,
      enabled: state.canToggle && !busy,
      busy: busy,
      wide: true,
      trailing: trailing,
      onLongPress: () => ConnectionSettingsPage.mobile.open(ref),
      onTap: () async {
        setState(() {
          _busy = true;
          _failed = false;
        });
        try {
          await ref
              .read(mobileNetworkServiceProvider)
              .setEnabled(!state.enabled);
        } on Object {
          if (mounted) setState(() => _failed = true);
        } finally {
          if (mounted) setState(() => _busy = false);
        }
      },
    );
  }
}

class _SimSwitchChip extends StatelessWidget {
  const _SimSwitchChip({
    required this.targetSlot,
    required this.active,
    required this.busy,
    required this.onPressed,
  });

  final int targetSlot;
  final bool active;
  final bool busy;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final fg = active ? const Color(0xFFFFFFFF) : context.shellColors.textPrimary;
    return Semantics(
      button: true,
      enabled: !busy,
      label: 'SIM $targetSlot',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: busy ? null : onPressed,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: fg.withValues(alpha: 0.16),
            borderRadius: context.shellTheme.borderRadius(999),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.swap_horiz_rounded, size: 13, color: fg),
                const SizedBox(width: 2),
                Text(
                  'SIM $targetSlot',
                  maxLines: 1,
                  softWrap: false,
                  style: TextStyle(
                    color: fg,
                    fontSize: 11,
                    height: 1,
                    fontWeight: FontWeight.w600,
                    decoration: TextDecoration.none,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
