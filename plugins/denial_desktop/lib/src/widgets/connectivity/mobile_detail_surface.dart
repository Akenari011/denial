import 'dart:async';

import 'package:material_ui/material_ui.dart'
    show CircularProgressIndicator, Icons;
import 'package:flutter/services.dart' show SystemMouseCursors;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:denial_flutter_sdk/localization.dart';
import 'package:denial_flutter_sdk/motion.dart';
import 'package:denial_flutter_sdk/shell_theme.dart';
import 'package:denial_flutter_sdk/system_services.dart';
import 'package:denial_flutter_sdk/tokens.dart';

import '../../desktop/settings_application.dart';
import '../shade/shade_reference_geometry.dart';
import '../shade/status_glyphs.dart';
import 'mobile_connection_dialog.dart';

/// Mobile data detail sheet opened from the quick settings tile's details
/// button or long press, matching Wi-Fi and Bluetooth detail surfaces.
///
/// Single tap on the tile still toggles mobile data; SIM slot selection lives
/// here so the tile itself keeps its standard layout and subtitle width.
class MobileDetailSurface extends ConsumerStatefulWidget {
  const MobileDetailSurface({required this.onClose, super.key});

  final VoidCallback onClose;

  @override
  ConsumerState<MobileDetailSurface> createState() =>
      _MobileDetailSurfaceState();
}

class _MobileDetailSurfaceState extends ConsumerState<MobileDetailSurface> {
  bool _powerBusy = false;
  int? _switchingSlot;
  bool _failed = false;

  bool get _mutating => _powerBusy || _switchingSlot != null;

  Future<void> _togglePower(MobileNetworkSnapshot snapshot) async {
    if (_mutating || !snapshot.canToggle) return;
    setState(() {
      _powerBusy = true;
      _failed = false;
    });
    try {
      await ref
          .read(mobileNetworkServiceProvider)
          .setEnabled(!snapshot.enabled);
    } on Object {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _powerBusy = false);
    }
  }

  Future<void> _selectSlot(MobileSimState sim, int? activeSlot) async {
    if (_mutating || sim.slot == activeSlot) return;
    setState(() {
      _switchingSlot = sim.slot;
      _failed = false;
    });
    try {
      final ok = await ref
          .read(mobileNetworkServiceProvider)
          .setSimSlot(sim.slot);
      if (!ok && mounted) setState(() => _failed = true);
    } on Object {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _switchingSlot = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final snapshot =
        ref.watch(mobileNetworkProvider).value ?? const MobileNetworkSnapshot();
    final l10n = context.l10n;
    final activeSim = snapshot.activeSimState;
    final activeSlot = activeSim?.slot ?? snapshot.activeSimSlot;

    final sims = [...snapshot.simStates]
      ..sort((a, b) => a.slot.compareTo(b.slot));
    final dualSim = sims.length >= 2;

    final cards = <Widget>[];
    for (final sim in sims) {
      final selected = dualSim && sim.slot == activeSlot;
      final canSelect =
          dualSim &&
          !selected &&
          !_mutating &&
          snapshot.modemPath != null;
      cards.add(
        _SimStatusCard(
          sim: sim,
          radioPowered: snapshot.radioPowered,
          managerAvailable: snapshot.managerAvailable,
          locked: snapshot.locked,
          showSelection: dualSim,
          selected: selected,
          switching: _switchingSlot == sim.slot,
          onTap: canSelect
              ? () => unawaited(_selectSlot(sim, activeSlot))
              : null,
        ),
      );
    }

    final Widget results;
    if (sims.isEmpty) {
      // Single-SIM backends without SimStates still get status and operator.
      results = SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.only(top: 14),
          child: _SimStatusCard(
            sim: MobileSimState(
              slot: activeSlot ?? 1,
              state: snapshot.registered
                  ? 'registered'
                  : snapshot.radioPowered
                  ? 'searching'
                  : 'off',
              technology: snapshot.technology,
              signal: snapshot.strength,
              operatorName: snapshot.operatorName,
              roaming: false,
              attached: snapshot.connected,
            ),
            radioPowered: snapshot.radioPowered,
            managerAvailable: snapshot.managerAvailable,
            locked: snapshot.locked,
            showSelection: false,
            selected: false,
            switching: false,
            onTap: null,
          ),
        ),
      );
    } else {
      results = SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.only(top: 14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < cards.length; i++) ...[
                if (i > 0) const SizedBox(height: 12),
                cards[i],
              ],
            ],
          ),
        ),
      );
    }

    return MobileConnectionDialog(
      title: l10n.mobileData,
      powered: snapshot.enabled && snapshot.radioPowered,
      powerChanging: _powerBusy,
      onToggle: snapshot.canToggle && !_mutating
          ? () => unawaited(_togglePower(snapshot))
          : null,
      onMoreSettings: () {
        widget.onClose();
        ConnectionSettingsPage.mobile.open(ref);
      },
      notices: [
        if (_failed)
          _MobileDetailNotice(
            message: l10n.mobileChangeFailed,
            onDismiss: () => setState(() => _failed = false),
          ),
      ],
      results: results,
    );
  }
}

class _MobileDetailNotice extends StatelessWidget {
  const _MobileDetailNotice({required this.message, required this.onDismiss});

  final String message;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onDismiss,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: context.shellColors.surfaceContainerHigh,
          borderRadius: context.shellTheme.borderRadius(12),
          border: Border.all(color: context.shellColors.performanceBad),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          child: Row(
            children: [
              Icon(
                Icons.error_outline_rounded,
                size: 17,
                color: context.shellColors.performanceBad,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  message,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: ShellText.base.copyWith(
                    color: context.shellColors.performanceBad,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Icon(
                Icons.close_rounded,
                size: 16,
                color: context.shellColors.performanceBad,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One SIM row inside the mobile data dialog: slot badge and number,
/// operator, network generation, signal bars and signal percentage, with
/// an accent highlight and check badge on the active data SIM.
class _SimStatusCard extends StatelessWidget {
  const _SimStatusCard({
    required this.sim,
    required this.radioPowered,
    required this.managerAvailable,
    required this.locked,
    required this.showSelection,
    required this.selected,
    required this.switching,
    required this.onTap,
  });

  final MobileSimState sim;
  final bool radioPowered;
  final bool managerAvailable;
  final bool locked;
  final bool showSelection;
  final bool selected;
  final bool switching;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = ShellTheme.of(context);
    final colors = context.shellColors;
    final accent = theme.accentPalette;
    final l10n = context.l10n;
    final mark = cellularMarkOfSim(
      sim,
      radioPowered: radioPowered,
      managerAvailable: managerAvailable,
      locked: locked,
    );
    final generation = sim.generation;
    final operatorLabel = !radioPowered
        ? l10n.commonOff
        : sim.operatorName.isNotEmpty
        ? sim.operatorName
        : locked
        ? l10n.simLocked
        : sim.isRegistered
        ? l10n.mobileConnected
        : l10n.mobileDisconnected;
    final detailLabel = generation.isNotEmpty
        ? '$operatorLabel · $generation'
        : operatorLabel;
    final radius = theme.scaledRadius(ShadeReferenceGeometry.cardRadius);
    final tappable = onTap != null;
    final signalColor = selected ? accent.primary : colors.panelText;

    return Semantics(
      button: true,
      enabled: tappable || switching,
      selected: showSelection ? selected : null,
      label: 'SIM ${sim.slot}',
      value: detailLabel,
      child: FocusableActionDetector(
        enabled: tappable,
        mouseCursor: tappable
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: AnimatedContainer(
            duration: MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : Motion.tile,
            decoration: BoxDecoration(
              color: selected
                  ? accent.primary.withValues(alpha: 0.22)
                  : colors.panelText.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(radius),
              border: Border.all(
                color: selected ? accent.primary : colors.hairlineSoft,
                width: selected ? 1.5 : 1,
              ),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: selected
                        ? accent.primary
                        : colors.panelText.withValues(alpha: 0.12),
                    borderRadius: theme.borderRadius(12),
                  ),
                  alignment: Alignment.center,
                  child: switching
                      ? SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: selected
                                ? accent.onPrimary
                                : accent.primary,
                          ),
                        )
                      : Text(
                          '${sim.slot}',
                          maxLines: 1,
                          style: ShellText.base.copyWith(
                            color: selected
                                ? accent.onPrimary
                                : colors.panelText,
                            fontSize: 20,
                            fontWeight: FontWeight.w700,
                            height: 1,
                          ),
                        ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'SIM ${sim.slot}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ShellText.base.copyWith(
                          color: colors.panelText,
                          fontSize: 17,
                          fontWeight: FontWeight.w600,
                          height: 1.15,
                        ),
                      ),
                      const SizedBox(height: 5),
                      Text(
                        detailLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ShellText.base.copyWith(
                          color: colors.textTertiary,
                          fontSize: 13,
                          height: 1.1,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SignalGlyph(
                      mark: mark.mark,
                      level: mark.level,
                      height: 16,
                      color: signalColor,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      l10n.percentCompact(sim.signal),
                      maxLines: 1,
                      style: ShellText.base.copyWith(
                        color: colors.panelText,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        height: 1,
                      ),
                    ),
                  ],
                ),
                if (showSelection) ...[
                  const SizedBox(width: 10),
                  SizedBox.square(
                    dimension: 22,
                    child: selected
                        ? Container(
                            decoration: BoxDecoration(
                              color: accent.primary,
                              shape: BoxShape.circle,
                            ),
                            child: Icon(
                              Icons.check_rounded,
                              size: 15,
                              color: accent.onPrimary,
                            ),
                          )
                        : Icon(
                            Icons.circle_outlined,
                            size: 20,
                            color: colors.textTertiary.withValues(alpha: 0.55),
                          ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}