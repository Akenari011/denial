import 'dart:async' show unawaited;
import 'dart:math' as math;

import 'package:denial_desktop/src/state/reference_shell_controller.dart';
import 'package:denial_desktop/src/state/reference_shell_metrics.dart';
import 'package:denial_flutter_sdk/localization.dart';
import 'package:denial_flutter_sdk/models.dart';
import 'package:denial_flutter_sdk/platform.dart';
import 'package:denial_flutter_sdk/state.dart';
import 'package:denial_flutter_sdk/system_services.dart';
import 'package:denial_flutter_sdk/tokens.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/phone_desk.dart';
import '../../widgets/shade/status_glyphs.dart';
import 'cover_screen_geometry.dart';

export 'cover_screen_geometry.dart';

/// Seamless OLED pure black backing for the physical camera column.
const Color coverCameraBackdropColor = Color(0xFF000000);

CoverOutputTransform _toCoverTransform(DenialOutputTransform transform) =>
    switch (transform) {
      DenialOutputTransform.normal => CoverOutputTransform.normal,
      DenialOutputTransform.rotate90 => CoverOutputTransform.rotate90,
      DenialOutputTransform.rotate180 => CoverOutputTransform.rotate180,
      DenialOutputTransform.rotate270 => CoverOutputTransform.rotate270,
      DenialOutputTransform.flipped => CoverOutputTransform.flipped,
      DenialOutputTransform.flipped90 => CoverOutputTransform.flipped90,
      DenialOutputTransform.flipped180 => CoverOutputTransform.flipped180,
      DenialOutputTransform.flipped270 => CoverOutputTransform.flipped270,
    };

Size _toSize(CoverSize s) => Size(s.width, s.height);
Rect _toRect(CoverRect r) => Rect.fromLTRB(r.left, r.top, r.right, r.bottom);
EdgeInsets _toEdgeInsets(CoverEdgeInsets e) =>
    EdgeInsets.fromLTRB(e.left, e.top, e.right, e.bottom);

/// Maps `DSI-2`'s effective output transform to the logical edge carrying the
/// dual-camera column. Mirrors `cover_cutout_edge_for_transform` in deniald.
CoverCameraEdge coverCameraEdgeForTransform(DenialOutputTransform transform) =>
    coverCameraEdgeForOutputTransform(_toCoverTransform(transform));

/// Returns true only when [size] and [layout] describe the near-square outer
/// cover panel (`DSI-2`), never the tall inner foldable display (`DSI-1`) or
/// external near-square monitors (`DP-1`/`HDMI-A-1`).
bool isCoverScreenViewport(Size size, DisplayLayout? layout) {
  final outputs = layout?.outputs
      .map(
        (o) => CoverOutputDescriptor(
          name: o.name,
          width: o.logicalRect.width,
          height: o.logicalRect.height,
        ),
      )
      .toList(growable: false);
  return isCoverScreenViewportMetrics(
    CoverSize(size.width, size.height),
    outputs,
  );
}

/// Process-local runtime cache of the latest display layout and `DSI-2`
/// transform observed by shell widgets, so non-Riverpod coordinators such as
/// `ReferenceInputLayoutCoordinator` stay synchronized on the very first frame.
abstract final class CoverScreenRuntimeTracker {
  static DisplayLayout? latestLayout;
  static DenialOutputTransform? latestTransform;
}

/// Resolved outer-cover geometry in Flutter logical screen coordinates, backed
/// by the pure-Dart [CoverScreenMetrics] solver.
@immutable
class CoverScreenGeometry {
  const CoverScreenGeometry._({
    required this.metrics,
    required this.viewportSize,
    required this.cameraEdge,
    required this.stripFraction,
    required this.cameraStripRect,
    required this.cameraSafeRect,
    required this.cameraLensRect,
    required this.appContentRect,
    required this.safeAreaInsets,
    required this.appSeamCornerRadius,
  });

  factory CoverScreenGeometry.fromMetrics(CoverScreenMetrics metrics) {
    if (!metrics.active) return inactive;
    return CoverScreenGeometry._(
      metrics: metrics,
      viewportSize: _toSize(metrics.viewportSize),
      cameraEdge: metrics.cameraEdge,
      stripFraction: metrics.stripFraction,
      cameraStripRect: _toRect(metrics.cameraStripRect),
      cameraSafeRect: _toRect(metrics.cameraSafeRect),
      cameraLensRect: _toRect(metrics.cameraLensRect),
      appContentRect: _toRect(metrics.appContentRect),
      safeAreaInsets: _toEdgeInsets(metrics.safeAreaInsets),
      appSeamCornerRadius: metrics.appSeamCornerRadius,
    );
  }

  static const CoverScreenGeometry inactive = CoverScreenGeometry._(
    metrics: CoverScreenMetrics.inactive,
    viewportSize: Size.zero,
    cameraEdge: CoverCameraEdge.none,
    stripFraction: 0.0,
    cameraStripRect: Rect.zero,
    cameraSafeRect: Rect.zero,
    cameraLensRect: Rect.zero,
    appContentRect: Rect.zero,
    safeAreaInsets: EdgeInsets.zero,
    appSeamCornerRadius: 0.0,
  );

  final CoverScreenMetrics metrics;
  final Size viewportSize;
  final CoverCameraEdge cameraEdge;
  final double stripFraction;
  final Rect cameraStripRect;
  final Rect cameraSafeRect;
  final Rect cameraLensRect;
  final Rect appContentRect;
  final EdgeInsets safeAreaInsets;
  final double appSeamCornerRadius;

  bool get active => metrics.active;
  bool get isSideCamera => metrics.isSideCamera;
  bool get isTopOrBottomCamera => metrics.isTopOrBottomCamera;

  /// Rounded corners ONLY on the two corners bordering the pure-black camera
  /// strip; the display's physical outer corners stay untouched.
  BorderRadius get appSeamBorderRadius {
    if (!active || appSeamCornerRadius <= 0) return BorderRadius.zero;
    final r = Radius.circular(appSeamCornerRadius);
    return switch (cameraEdge) {
      CoverCameraEdge.right => BorderRadius.horizontal(right: r),
      CoverCameraEdge.left => BorderRadius.horizontal(left: r),
      CoverCameraEdge.top => BorderRadius.vertical(top: r),
      CoverCameraEdge.bottom => BorderRadius.vertical(bottom: r),
      CoverCameraEdge.none => BorderRadius.zero,
    };
  }

  /// Safe insets for the on-screen keyboard across all four cover rotations.
  EdgeInsets get oskInsets => _toEdgeInsets(metrics.oskInsets);

  /// Extra horizontal insets for the top status bar in top-camera landscape so
  /// clock and status icons stay inside the unobstructed corner beside the
  /// physical lenses.
  ({double left, double right}) get statusBarHorizontalInsets =>
      metrics.statusBarHorizontalInsets;

  /// Pure geometry resolver shared by runtime widgets and unit tests.
  static CoverScreenGeometry resolve({
    required Size viewportSize,
    required bool isCover,
    required DenialOutputTransform transform,
    Map<String, String>? environment,
  }) {
    return CoverScreenGeometry.fromMetrics(
      CoverScreenMetrics.resolve(
        viewportSize: CoverSize(viewportSize.width, viewportSize.height),
        isCover: isCover,
        transform: _toCoverTransform(transform),
        environment: environment,
      ),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is CoverScreenGeometry && other.metrics == metrics;

  @override
  int get hashCode => metrics.hashCode;
}

/// Computes the unified cover-aware OSK height shared across
/// `_EdgePanelLayerState._measure()`, `KeyboardLift`, `_EdgePanelSheet`,
/// `_EdgePanelScrollStrip`, and `ReferenceInputLayoutCoordinator`.
double coverEdgePanelHeight(
  Size viewportSize,
  CoverScreenGeometry cover, {
  required bool shortcuts,
  required OskShape shape,
}) {
  final effectiveSize = cover.active ? cover.appContentRect.size : viewportSize;
  final rawHeight = ReferenceShellMetrics.edgePanelHeight(
    effectiveSize,
    shortcuts: shortcuts,
    shape: shape,
  );
  return resolveCoverEdgePanelHeight(
    cover: cover.metrics,
    rawHeight: rawHeight,
  );
}

/// Computes the exact screen-space rectangle of the on-screen keyboard across
/// all four cover rotations (including lifting above the bottom camera band in
/// `rotate270`), matching `_EdgePanelSheet` 1:1.
Rect coverEdgePanelRect(
  Size viewportSize,
  CoverScreenGeometry cover,
  double progress, {
  required bool shortcuts,
  required OskShape shape,
}) {
  final panelHeight = coverEdgePanelHeight(
    viewportSize,
    cover,
    shortcuts: shortcuts,
    shape: shape,
  );
  return _toRect(
    resolveCoverEdgePanelRect(
      cover: cover.metrics,
      viewportSize: CoverSize(viewportSize.width, viewportSize.height),
      panelHeight: panelHeight,
      progress: progress,
    ),
  );
}

/// Computes the exact screen-space rectangle of the keyboard viewport scroll
/// strip so it remains inside the cover safe application area above the OSK.
Rect coverEdgePanelScrollStripRect(
  Size viewportSize,
  CoverScreenGeometry cover, {
  required bool shortcuts,
  required OskShape shape,
}) {
  final panelHeight = coverEdgePanelHeight(
    viewportSize,
    cover,
    shortcuts: shortcuts,
    shape: shape,
  );
  return _toRect(
    resolveCoverEdgePanelScrollStripRect(
      cover: cover.metrics,
      viewportSize: CoverSize(viewportSize.width, viewportSize.height),
      panelHeight: panelHeight,
      stripWidth: ReferenceShellMetrics.edgePanelScrollStripWidth,
    ),
  );
}

/// Tracks `DSI-2`'s live compositor transform and refreshes whenever the
/// display layout changes (lid toggle or screen rotation).
final coverOutputTransformProvider =
    NotifierProvider<CoverOutputTransformNotifier, DenialOutputTransform>(
      CoverOutputTransformNotifier.new,
    );

class CoverOutputTransformNotifier extends Notifier<DenialOutputTransform> {
  int _generation = 0;

  @override
  DenialOutputTransform build() {
    final layout = ref.watch(displayLayoutProvider);
    if (layout != null) {
      CoverScreenRuntimeTracker.latestLayout = layout;
    }
    final fromConfig = ref.watch(
      outputConfigurationProvider.select((s) {
        final outputs = s.configuration?.outputs;
        if (outputs == null) return null;
        for (final output in outputs) {
          if (output.name == coverPanelOutputName) {
            return output.transform;
          }
        }
        return null;
      }),
    );
    final initial =
        fromConfig ??
        CoverScreenRuntimeTracker.latestTransform ??
        DenialOutputTransform.rotate180;
    CoverScreenRuntimeTracker.latestTransform = initial;

    final bridge = ref.watch(denialBridgeProvider);
    final generation = ++_generation;
    ref.onDispose(() => _generation += 1);
    final hasCoverOutput =
        layout == null ||
        layout.outputs.isEmpty ||
        layout.outputs.any((o) => o.name == coverPanelOutputName);
    if (hasCoverOutput) {
      unawaited(_refreshTransform(bridge, generation));
    }
    return initial;
  }

  Future<void> _refreshTransform(
    DenialBridge bridge,
    int generation,
  ) async {
    try {
      final config = await bridge.readOutputConfiguration();
      if (generation != _generation) return;
      for (final output in config.outputs) {
        if (output.name == coverPanelOutputName) {
          CoverScreenRuntimeTracker.latestTransform = output.transform;
          if (state != output.transform) {
            state = output.transform;
          }
          return;
        }
      }
    } on Object {
      // Retain last known transform when bridge query is transiently unavailable.
    }
  }
}

/// Reactive helper for widgets inside the mobile shell stack.
bool isCoverScreen(BuildContext context, WidgetRef ref, {Size? viewportSize}) {
  final layout = ref.watch(sceneDisplayLayoutProvider(ShellPart.of(context)));
  if (layout != null) {
    CoverScreenRuntimeTracker.latestLayout = layout;
  }
  return isCoverScreenViewport(
    viewportSize ?? MediaQuery.sizeOf(context),
    layout,
  );
}

/// Current compositor transform of `DSI-2`, defaulting to `rotate180` (closed
/// upright handheld on MIX Flip 2) while output metadata is still hydrating.
DenialOutputTransform coverOutputTransform(WidgetRef ref) {
  return ref.watch(coverOutputTransformProvider);
}

/// Reactive resolved [CoverScreenGeometry] for the active viewport.
CoverScreenGeometry coverScreenGeometry(
  BuildContext context,
  WidgetRef ref, {
  Size? viewportSize,
}) {
  final size = viewportSize ?? MediaQuery.sizeOf(context);
  final onCover = isCoverScreen(context, ref, viewportSize: size);
  if (!onCover) return CoverScreenGeometry.inactive;
  return CoverScreenGeometry.resolve(
    viewportSize: size,
    isCover: true,
    transform: coverOutputTransform(ref),
  );
}

/// Non-reactive snapshot of [CoverScreenGeometry] safe for lifecycle hooks
/// (`didChangeDependencies`, gesture callbacks, `_measure()`).
CoverScreenGeometry readCoverScreenGeometry(
  BuildContext context,
  WidgetRef ref, {
  Size? viewportSize,
}) {
  final size = viewportSize ?? MediaQuery.sizeOf(context);
  final layout = ref.read(sceneDisplayLayoutProvider(ShellPart.of(context)));
  if (layout != null) {
    CoverScreenRuntimeTracker.latestLayout = layout;
  }
  if (!isCoverScreenViewport(size, layout)) {
    return CoverScreenGeometry.inactive;
  }
  final transform = ref.read(coverOutputTransformProvider);
  CoverScreenRuntimeTracker.latestTransform = transform;
  return CoverScreenGeometry.resolve(
    viewportSize: size,
    isCover: true,
    transform: transform,
  );
}

/// Immutable status snapshot fed to [CoverTrioStatusPainter] from live Denial
/// providers (battery, Wi-Fi, cellular, airplane mode).
@immutable
class CoverTrioStatusSnapshot {
  const CoverTrioStatusSnapshot({
    required this.batteryCapacity,
    required this.charging,
    required this.batteryHeld,
    required this.wifiConnected,
    required this.wifiSegments,
    required this.simPresent,
    required this.cellularInService,
    required this.airplaneMode,
    required this.cellularBars,
    required this.cellularLabel,
  });

  final int? batteryCapacity;
  final bool charging;
  final bool batteryHeld;
  final bool wifiConnected;

  /// Lit Wi-Fi fan segments in `0..3`.
  final int wifiSegments;
  final bool simPresent;
  final bool cellularInService;
  final bool airplaneMode;

  /// Lit cellular signal dots in `0..4`.
  final int cellularBars;

  /// Compact cellular generation (`5GA`, `5G`, `4G`, `3G`, `2G`, or empty).
  final String cellularLabel;

  bool get showWifi => wifiConnected;

  bool get showNoServiceCross =>
      simPresent && (airplaneMode || !cellularInService);

  bool litCellDot(int index) =>
      simPresent &&
      cellularInService &&
      !airplaneMode &&
      cellularBars > index;

  String get centreText {
    if (showWifi) return '';
    if (simPresent &&
        cellularInService &&
        !airplaneMode &&
        cellularLabel.isNotEmpty) {
      return cellularLabel;
    }
    return '–';
  }

  Color batteryAccent(Color normalInk) {
    if (charging) return ShellTelemetryColors.chargingVooc;
    if (batteryHeld) return ShellTelemetryColors.held;
    final cap = batteryCapacity;
    if (cap != null && cap <= 15) return ShellTelemetryColors.danger;
    return normalInk;
  }

  @override
  bool operator ==(Object other) =>
      other is CoverTrioStatusSnapshot &&
      other.batteryCapacity == batteryCapacity &&
      other.charging == charging &&
      other.batteryHeld == batteryHeld &&
      other.wifiConnected == wifiConnected &&
      other.wifiSegments == wifiSegments &&
      other.simPresent == simPresent &&
      other.cellularInService == cellularInService &&
      other.airplaneMode == airplaneMode &&
      other.cellularBars == cellularBars &&
      other.cellularLabel == cellularLabel;

  @override
  int get hashCode => Object.hash(
    batteryCapacity,
    charging,
    batteryHeld,
    wifiConnected,
    wifiSegments,
    simPresent,
    cellularInService,
    airplaneMode,
    cellularBars,
    cellularLabel,
  );
}

/// 120-unit optical grid 3-in-1 status cluster modeled on FlipDuo's
/// `TrioPainter`:
/// - Outer 240 deg battery progress arc with a dynamically sized top notch
///   housing the live battery percentage and charging bolt
/// - Centre 3-segment Wi-Fi fan (when connected) or cellular generation label
///   (`5GA` / `5G` / `4G` / `3G` / `2G`)
/// - Bottom 4-dot cellular signal arc (or no-service cross)
class CoverTrioStatusPainter extends CustomPainter {
  const CoverTrioStatusPainter({
    required this.snapshot,
    this.ink = const Color(0xFFFFFFFF),
  });

  final CoverTrioStatusSnapshot snapshot;
  final Color ink;

  static const double _grid = 120.0;
  static const Rect _ringRect = Rect.fromLTRB(10, 8, 110, 108);
  static const List<double> _dotX = <double>[34, 51, 69, 86];
  static const List<double> _dotY = <double>[102, 109, 109, 102];

  static double _degToRad(double deg) => deg * math.pi / 180.0;

  static double _topHalfGapDegrees(double readoutWidth) {
    if (readoutWidth <= 0) return 0.0;
    final ratio = ((readoutWidth / 2.0 + 8.0) / 50.0).clamp(0.0, 0.96);
    return math.asin(ratio) * 180.0 / math.pi;
  }

  static Path _wifiBandPath(double inner, double outer) {
    const cx = 60.0;
    const cy = 72.0;
    final start = _degToRad(228.0);
    final sweep = _degToRad(84.0);
    final path = Path()
      ..arcTo(
        Rect.fromCircle(center: const Offset(cx, cy), radius: outer),
        start,
        sweep,
        true,
      );
    if (inner <= 0.0) {
      path.lineTo(cx, cy);
    } else {
      path.arcTo(
        Rect.fromCircle(center: const Offset(cx, cy), radius: inner),
        start + sweep,
        -sweep,
        false,
      );
    }
    return path..close();
  }

  static final List<Path> _wifiBands = <Path>[
    _wifiBandPath(0.0, 11.0),
    _wifiBandPath(14.0, 21.0),
    _wifiBandPath(26.0, 33.0),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final side = math.min(size.width, size.height);
    if (side <= 0) return;

    canvas.save();
    canvas.translate((size.width - side) / 2.0, (size.height - side) / 2.0);
    canvas.scale(side / _grid);

    final batteryColor = snapshot.batteryAccent(ink);
    final batteryText = snapshot.batteryCapacity == null
        ? '–'
        : snapshot.batteryCapacity!.clamp(0, 100).toString();
    final boltWidth = snapshot.charging ? 16.0 : 0.0;

    // Measure top battery readout so the ring gap opens cleanly around it.
    var fontSize = 31.0;
    TextPainter makeBatteryPainter(double sizePx) => TextPainter(
      text: TextSpan(
        text: batteryText,
        style: ShellText.base.copyWith(
          color: batteryColor,
          fontSize: sizePx,
          height: 1.0,
          fontWeight: FontWeight.w700,
          fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
        ),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();

    var batteryTp = makeBatteryPainter(fontSize);
    final maxNumberWidth = 78.0 - boltWidth;
    if (batteryTp.width > maxNumberWidth && batteryTp.width > 0) {
      fontSize *= maxNumberWidth / batteryTp.width;
      batteryTp = makeBatteryPainter(fontSize);
    }

    final readoutWidth = batteryTp.width + boltWidth;
    final halfGapDeg = _topHalfGapDegrees(readoutWidth);
    final segmentDeg = math.max(10.0, 120.0 - halfGapDeg);
    const strokeWidth = 7.5;

    final trackPaint = Paint()
      ..color = ink.withValues(alpha: 0.22)
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round;

    // Left and right halves of the 240 deg open battery ring.
    canvas.drawArc(
      _ringRect,
      _degToRad(150.0),
      _degToRad(segmentDeg),
      false,
      trackPaint,
    );
    canvas.drawArc(
      _ringRect,
      _degToRad(270.0 + halfGapDeg),
      _degToRad(segmentDeg),
      false,
      trackPaint,
    );

    final cap = (snapshot.batteryCapacity ?? 0).clamp(0, 100);
    if (cap > 0) {
      final totalSweepDeg = segmentDeg * 2.0 * (cap / 100.0);
      final progressPaint = Paint()
        ..color = batteryColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth
        ..strokeCap = StrokeCap.round;
      canvas.drawArc(
        _ringRect,
        _degToRad(150.0),
        _degToRad(math.min(segmentDeg, totalSweepDeg)),
        false,
        progressPaint,
      );
      if (totalSweepDeg > segmentDeg) {
        canvas.drawArc(
          _ringRect,
          _degToRad(270.0 + halfGapDeg),
          _degToRad(totalSweepDeg - segmentDeg),
          false,
          progressPaint,
        );
      }
    }

    // Draw charging bolt + percentage centered in the top ring gap.
    var cursorX = 60.0 - readoutWidth / 2.0;
    if (snapshot.charging) {
      final boltPath = Path()
        ..moveTo(cursorX + 8.5, 1.0)
        ..lineTo(cursorX + 0.5, 13.0)
        ..lineTo(cursorX + 6.0, 13.0)
        ..lineTo(cursorX + 3.0, 23.0)
        ..lineTo(cursorX + 14.0, 8.5)
        ..lineTo(cursorX + 7.5, 8.5)
        ..close();
      canvas.drawPath(
        boltPath,
        Paint()..color = ShellTelemetryColors.chargingVooc,
      );
      cursorX += boltWidth;
    }
    batteryTp.paint(
      canvas,
      Offset(cursorX, (12.0 - batteryTp.height / 2.0).clamp(0.0, 14.0)),
    );

    // Centre: 3-band Wi-Fi fan when connected, else cellular generation label.
    if (snapshot.showWifi) {
      for (var i = 0; i < 3; i++) {
        final lit = snapshot.wifiSegments > i;
        canvas.drawPath(
          _wifiBands[i],
          Paint()..color = ink.withValues(alpha: lit ? 1.0 : 0.36),
        );
      }
    } else {
      final label = snapshot.centreText;
      final muted = label == '–';
      final labelColor = ink.withValues(alpha: muted ? 0.38 : 1.0);
      final baseStyle = ShellText.base.copyWith(
        color: labelColor,
        fontSize: label == '5GA' ? 26.0 : 27.0,
        height: 1.0,
        fontWeight: FontWeight.w700,
        fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
      );
      final InlineSpan span = label == '5GA'
          ? TextSpan(
              children: <InlineSpan>[
                TextSpan(text: '5G', style: baseStyle),
                TextSpan(
                  text: 'A',
                  style: baseStyle.copyWith(fontSize: 16.5),
                ),
              ],
            )
          : TextSpan(text: label, style: baseStyle);
      final netTp = TextPainter(
        text: span,
        textDirection: TextDirection.ltr,
        maxLines: 1,
      )..layout();
      netTp.paint(
        canvas,
        Offset(60.0 - netTp.width / 2.0, 58.0 - netTp.height / 2.0),
      );
    }

    // Bottom 4-dot cellular signal arc.
    for (var i = 0; i < 4; i++) {
      final lit = snapshot.litCellDot(i);
      canvas.drawCircle(
        Offset(_dotX[i], _dotY[i]),
        4.8,
        Paint()..color = ink.withValues(alpha: lit ? 1.0 : 0.22),
      );
    }

    if (snapshot.showNoServiceCross) {
      final crossPaint = Paint()
        ..color = ink.withValues(alpha: 0.82)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3.8
        ..strokeCap = StrokeCap.round;
      canvas
        ..drawLine(const Offset(56, 89), const Offset(64, 97), crossPaint)
        ..drawLine(const Offset(64, 89), const Offset(56, 97), crossPaint);
    }

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant CoverTrioStatusPainter oldDelegate) =>
      oldDelegate.snapshot != snapshot || oldDelegate.ink != ink;
}

/// Pure-black, frameless FlipDuo-style dual-line clock + 3-in-1 status cluster
/// rendered inside the outer cover's unobstructed camera-column safe area.
class CoverCameraStatusHeader extends ConsumerWidget {
  const CoverCameraStatusHeader({super.key});

  static const Color _primaryInk = Color(0xFFFFFFFF);
  static const Color _secondaryInk = Color(0xB8FFFFFF);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final now = ref.watch(clockProvider).value ?? DateTime.now();
    final battery = ref.watch(batteryProvider);
    final wifi = ref.watch(
      networkConnectivityProvider.select((state) {
        final connected = state.snapshot.connectedNetwork;
        return (
          connected: connected != null,
          segments: connected == null
              ? 0
              : WifiGlyph.levelOf(connected.strength),
        );
      }),
    );
    final mobile = ref.watch(
      mobileNetworkProvider.select((discovery) {
        final last = discovery.value ?? const MobileNetworkSnapshot();
        final snapshot = discovery.isLoading || discovery.hasError
            ? last.unavailable()
            : last;
        final mark = cellularMarkOf(snapshot);
        final activeSim = snapshot.activeSimState;
        final rawTech =
            activeSim != null && activeSim.generation.isNotEmpty
            ? activeSim.generation
            : snapshot.technology;
        return (
          simPresent: snapshot.simPresence == MobileSimPresence.present,
          inService:
              snapshot.simPresence == MobileSimPresence.present &&
              snapshot.radioPowered &&
              snapshot.registered &&
              !snapshot.locked,
          radioOffline: snapshot.modemPath != null && !snapshot.radioPowered,
          bars: mark.mark == CellularMark.bars ? mark.level : 0,
          label: normalizeCoverRadioLabel(rawTech),
        );
      }),
    );
    final airplaneMode =
        ref.watch(airplaneModeProvider.select((state) => state.enabled)) ||
        mobile.radioOffline;

    final trio = CoverTrioStatusSnapshot(
      batteryCapacity: battery.capacity,
      charging: battery.charging,
      batteryHeld: battery.held,
      wifiConnected: wifi.connected,
      wifiSegments: wifi.segments,
      simPresent: mobile.simPresent,
      cellularInService: mobile.inService,
      airplaneMode: airplaneMode,
      cellularBars: mobile.bars,
      cellularLabel: mobile.label,
    );

    final hour = now.hour.toString().padLeft(2, '0');
    final minute = now.minute.toString().padLeft(2, '0');
    final timeText = '$hour:$minute';
    final weekday = localizedShortWeekday(context.l10n, now.weekday);
    final dateLine = '${now.month}/${now.day} $weekday';

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => ref.read(referenceShellProvider.notifier).openQuickSettings(),
      child: ColoredBox(
        color: coverCameraBackdropColor,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth;
            final height = constraints.maxHeight;
            if (!width.isFinite ||
                !height.isFinite ||
                width <= 0.0 ||
                height <= 0.0) {
              return const SizedBox.shrink();
            }
            final horizontalPad = (width * 0.08).clamp(2.0, 16.0);
            final verticalPad = (height * 0.06).clamp(2.0, 18.0);
            final innerW = math.max(0.0, width - horizontalPad * 2);
            final innerH = math.max(0.0, height - verticalPad * 2);
            if (innerW <= 0.0 || innerH <= 0.0) {
              return const SizedBox.shrink();
            }
            final rawTrioSide = math.min(innerW, innerH * 0.42);
            final showTrio = rawTrioSide >= 24.0 && innerH >= 52.0;
            final trioSide = showTrio
                ? rawTrioSide.clamp(24.0, 86.0).toDouble()
                : 0.0;
            final clockSize = (width * 0.30).clamp(12.0, 44.0);
            final dateSize = (width * 0.115).clamp(9.0, 16.0);

            return Padding(
              padding: EdgeInsets.symmetric(
                horizontal: horizontalPad,
                vertical: verticalPad,
              ),
              child: SizedBox(
                width: innerW,
                height: innerH,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.center,
                  child: SizedBox(
                    width: innerW,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            timeText,
                            maxLines: 1,
                            softWrap: false,
                            style: ShellText.statusClock.copyWith(
                              color: _primaryInk,
                              fontSize: clockSize,
                              height: 1.0,
                              fontWeight: FontWeight.w700,
                              letterSpacing: -0.6,
                              fontFeatures: const <FontFeature>[
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ),
                        SizedBox(height: (innerH * 0.025).clamp(2.0, 8.0)),
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            dateLine,
                            maxLines: 1,
                            softWrap: false,
                            style: ShellText.base.copyWith(
                              color: _secondaryInk,
                              fontSize: dateSize,
                              height: 1.05,
                              fontWeight: FontWeight.w500,
                              letterSpacing: 0.1,
                            ),
                          ),
                        ),
                        if (showTrio) ...[
                          SizedBox(height: (innerH * 0.06).clamp(4.0, 14.0)),
                          SizedBox(
                            width: trioSide,
                            height: trioSide,
                            child: RepaintBoundary(
                              child: CustomPaint(
                                painter: CoverTrioStatusPainter(
                                  snapshot: trio,
                                  ink: _primaryInk,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

/// Mobile scene overlay that keeps the cover screen's physical dual-camera
/// band pure OLED black and mounts [CoverCameraStatusHeader] inside the
/// unobstructed camera-column safe area while the control shade is closed.
class CoverCameraOverlayLayer extends ConsumerWidget {
  const CoverCameraOverlayLayer({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cover = coverScreenGeometry(context, ref);
    if (!cover.active) return const SizedBox.shrink();

    final suppressed = ref.watch(
      referenceShellProvider.select(
        (state) => state.quickSettingsEngaged || state.lockLayerVisible,
      ),
    );
    if (suppressed) return const SizedBox.shrink();

    return Stack(
      fit: StackFit.expand,
      children: [
        Positioned.fromRect(
          rect: cover.cameraStripRect,
          child: const IgnorePointer(
            child: ColoredBox(color: coverCameraBackdropColor),
          ),
        ),
        if (cover.isSideCamera &&
            cover.cameraSafeRect.width > 16 &&
            cover.cameraSafeRect.height > 16)
          Positioned.fromRect(
            rect: cover.cameraSafeRect,
            child: const CoverCameraStatusHeader(),
          ),
      ],
    );
  }
}
