import 'dart:io' show Platform;
import 'dart:math' as math;

import 'package:denial_desktop/src/state/reference_shell_controller.dart';
import 'package:denial_flutter_sdk/localization.dart';
import 'package:denial_flutter_sdk/models.dart';
import 'package:denial_flutter_sdk/state.dart';
import 'package:denial_flutter_sdk/system_services.dart';
import 'package:denial_flutter_sdk/tokens.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/phone_desk.dart';
import '../../widgets/shade/status_glyphs.dart';

/// Compositor connector name for the Xiaomi MIX Flip 2 (`bixi`) outer cover panel.
const String coverPanelOutputName = 'DSI-2';

/// Compositor connector name for the inner foldable panel.
const String innerPanelOutputName = 'DSI-1';

/// Default percentage of the cover panel's native width occupied by the
/// dual-camera column (`398 / 1208 ≈ 32.95%` on `bixi`, matching deniald's
/// `COVER_CAMERA_CUTOUT_PERCENT = 33.0`).
const double coverCameraStripDefaultPercent = 33.0;

/// Maximum percentage accepted via `DENIAL_COVER_CUTOUT_PCT` (matching deniald).
const double coverCameraStripMaxPercent = 80.0;

/// Fraction of the camera column's long axis above the physical lenses that
/// forms the unobstructed status/clock safe header (`664 / 1392 ≈ 47.70%` on `bixi`).
const double coverCameraSafeSpanFraction = 664.0 / 1392.0;

/// Ratio of the symmetric OEM app-seam corner radius to the cover panel's
/// short side (`50 / 1208` on `bixi`, matching FlipDuo `CoverGeometry`).
const double coverAppSeamCornerRatio = 50.0 / 1208.0;

/// Near-square aspect-ratio threshold used to distinguish `DSI-2` (~1.15) from
/// the tall inner display `DSI-1` (~2.38) when output names are unavailable.
const double coverMaxAspectRatio = 1.35;

/// Environment variable overriding the logical camera edge (shared with deniald).
const String coverCutoutEdgeEnv = 'DENIAL_COVER_CUTOUT_EDGE';

/// Environment variable overriding the camera strip percentage (shared with deniald).
const String coverCutoutPercentEnv = 'DENIAL_COVER_CUTOUT_PCT';

/// Seamless OLED pure black backing for the physical camera column.
const Color coverCameraBackdropColor = Color(0xFF000000);

/// Which logical edge of the cover screen carries the physical dual cameras.
enum CoverCameraEdge { none, left, top, right, bottom }

/// Maps `DSI-2`'s effective output transform to the logical edge carrying the
/// dual-camera column.
///
/// Mirrors `cover_cutout_edge_for_transform` in deniald's
/// `wayland_frontend/insets.rs`:
/// - Physical cameras lie on the panel's native left edge (`x_native in [0, 0.33]`,
///   lenses at native top-left `y_native in [0, 0.523]`, unobstructed safe header
///   at native bottom-left `y_native in [0.523, 1.0]`).
/// - When closed and held upright, `output_topology::cover_panel_rotation`
///   selects `DenialOutputTransform.rotate180`, mapping the camera column to the
///   logical **right** edge with the safe status header at **top-right** and the
///   lenses at **bottom-right**.
CoverCameraEdge coverCameraEdgeForTransform(DenialOutputTransform transform) =>
    switch (transform) {
      DenialOutputTransform.normal ||
      DenialOutputTransform.flipped180 => CoverCameraEdge.left,
      DenialOutputTransform.rotate90 ||
      DenialOutputTransform.flipped90 => CoverCameraEdge.top,
      DenialOutputTransform.rotate180 ||
      DenialOutputTransform.flipped => CoverCameraEdge.right,
      DenialOutputTransform.rotate270 ||
      DenialOutputTransform.flipped270 => CoverCameraEdge.bottom,
    };

/// Parses `DENIAL_COVER_CUTOUT_EDGE` using the exact same rules as deniald:
/// - `left`/`top`/`right`/`bottom`: pins the camera strip to that logical edge
/// - `none`: disables the cover cutout (`CoverCameraEdge.none`)
/// - `auto`, empty, or invalid: returns `null` (fall back to output transform)
CoverCameraEdge? parseCoverCameraEdgeOverride(String? raw) {
  if (raw == null) return null;
  return switch (raw.trim().toLowerCase()) {
    'left' => CoverCameraEdge.left,
    'top' => CoverCameraEdge.top,
    'right' => CoverCameraEdge.right,
    'bottom' => CoverCameraEdge.bottom,
    'none' => CoverCameraEdge.none,
    'auto' || '' => null,
    _ => null,
  };
}

/// Parses `DENIAL_COVER_CUTOUT_PCT` using the exact same bounds as deniald
/// (`0.0..=80.0`, default `33.0`, optional trailing `%`).
double parseCoverCameraPercentOverride(String? raw) {
  if (raw == null) return coverCameraStripDefaultPercent;
  var cleaned = raw.trim();
  if (cleaned.endsWith('%')) {
    cleaned = cleaned.substring(0, cleaned.length - 1).trim();
  }
  final parsed = double.tryParse(cleaned);
  if (parsed == null || !parsed.isFinite) {
    return coverCameraStripDefaultPercent;
  }
  return parsed.clamp(0.0, coverCameraStripMaxPercent).toDouble();
}

/// Returns true only when [size] and [layout] describe the near-square outer
/// cover panel (`DSI-2`), never the tall inner foldable display (`DSI-1`).
bool isCoverScreenViewport(Size size, DisplayLayout? layout) {
  final w = size.width;
  final h = size.height;
  if (w <= 0 || h <= 0) return false;
  final aspect = math.max(w, h) / math.min(w, h);
  if (aspect >= coverMaxAspectRatio) return false;
  if (layout != null && layout.outputs.isNotEmpty) {
    if (layout.outputs.length == 1) {
      final name = layout.outputs.first.name;
      if (name == innerPanelOutputName) return false;
      if (name == coverPanelOutputName) return true;
    }
    final matched = layout.outputs.where(
      (o) =>
          (o.logicalRect.width - w).abs() < 4.0 &&
          (o.logicalRect.height - h).abs() < 4.0,
    );
    if (matched.length == 1) {
      final name = matched.first.name;
      if (name == innerPanelOutputName) return false;
      if (name == coverPanelOutputName) return true;
    }
  }
  return true;
}

/// Resolved outer-cover geometry in logical screen coordinates.
@immutable
class CoverScreenGeometry {
  const CoverScreenGeometry({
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

  static const CoverScreenGeometry inactive = CoverScreenGeometry(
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

  final Size viewportSize;
  final CoverCameraEdge cameraEdge;
  final double stripFraction;

  /// Full pure-black band occupied by the camera column + its safe header.
  final Rect cameraStripRect;

  /// Unobstructed portion of [cameraStripRect] free of physical lenses
  /// (top-right in upright portrait, bottom-left inverted, top-left in 90 deg
  /// landscape, bottom-right in 270 deg landscape).
  final Rect cameraSafeRect;

  /// Portion of [cameraStripRect] physically occluded by the dual cameras.
  final Rect cameraLensRect;

  /// Safe application rectangle clear of the camera column.
  final Rect appContentRect;

  /// Insets reserving [cameraStripRect] along [cameraEdge].
  final EdgeInsets safeAreaInsets;

  /// Corner radius applied to the two seam corners where [appContentRect] meets
  /// [cameraStripRect].
  final double appSeamCornerRadius;

  bool get active =>
      cameraEdge != CoverCameraEdge.none &&
      viewportSize.width > 0 &&
      viewportSize.height > 0 &&
      stripFraction > 0;

  /// Portrait cover orientations where the camera column runs vertically on
  /// the left or right edge and hosts the FlipDuo-style clock + trio status.
  bool get isSideCamera =>
      active &&
      (cameraEdge == CoverCameraEdge.left ||
          cameraEdge == CoverCameraEdge.right);

  /// Landscape cover orientations where the camera band sits on top or bottom.
  bool get isTopOrBottomCamera =>
      active &&
      (cameraEdge == CoverCameraEdge.top ||
          cameraEdge == CoverCameraEdge.bottom);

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
  EdgeInsets get oskInsets {
    if (!active) return EdgeInsets.zero;
    return switch (cameraEdge) {
      CoverCameraEdge.right => EdgeInsets.only(right: cameraStripRect.width),
      CoverCameraEdge.left => EdgeInsets.only(left: cameraStripRect.width),
      CoverCameraEdge.bottom => EdgeInsets.only(bottom: cameraStripRect.height),
      CoverCameraEdge.top => EdgeInsets.only(top: cameraStripRect.height),
      CoverCameraEdge.none => EdgeInsets.zero,
    };
  }

  /// Extra horizontal insets for the top status bar in top-camera landscape so
  /// clock and status icons stay inside the unobstructed corner beside the
  /// physical lenses.
  ({double left, double right}) get statusBarHorizontalInsets {
    if (!active || cameraEdge != CoverCameraEdge.top) {
      return (left: 0.0, right: 0.0);
    }
    final lensCenterX = cameraLensRect.center.dx;
    if (lensCenterX >= viewportSize.width / 2.0) {
      final rightAvoid = (viewportSize.width - cameraLensRect.left)
          .clamp(0.0, viewportSize.width)
          .toDouble();
      return (left: 0.0, right: rightAvoid);
    }
    final leftAvoid = cameraLensRect.right
        .clamp(0.0, viewportSize.width)
        .toDouble();
    return (left: leftAvoid, right: 0.0);
  }

  /// Pure geometry resolver shared by runtime widgets and unit tests.
  static CoverScreenGeometry resolve({
    required Size viewportSize,
    required bool isCover,
    required DenialOutputTransform transform,
    Map<String, String>? environment,
  }) {
    if (!isCover || viewportSize.width <= 0 || viewportSize.height <= 0) {
      return inactive;
    }
    final env = environment ?? Platform.environment;
    final edgeOverride = parseCoverCameraEdgeOverride(env[coverCutoutEdgeEnv]);
    if (edgeOverride == CoverCameraEdge.none) {
      return inactive;
    }
    final percent = parseCoverCameraPercentOverride(
      env[coverCutoutPercentEnv],
    );
    final stripFraction = (percent / 100.0).clamp(0.0, 0.80).toDouble();
    if (stripFraction <= 0.0) {
      return inactive;
    }

    final transformEdge = coverCameraEdgeForTransform(transform);
    final edge = edgeOverride ?? transformEdge;
    final w = viewportSize.width;
    final h = viewportSize.height;

    final double stripW = (w * stripFraction).roundToDouble().clamp(
      0.0,
      math.max(0.0, w - 1.0),
    );
    final double stripH = (h * stripFraction).roundToDouble().clamp(
      0.0,
      math.max(0.0, h - 1.0),
    );

    final Rect stripRect = switch (edge) {
      CoverCameraEdge.right => Rect.fromLTRB(w - stripW, 0, w, h),
      CoverCameraEdge.left => Rect.fromLTRB(0, 0, stripW, h),
      CoverCameraEdge.top => Rect.fromLTRB(0, 0, w, stripH),
      CoverCameraEdge.bottom => Rect.fromLTRB(0, h - stripH, w, h),
      CoverCameraEdge.none => Rect.zero,
    };

    final EdgeInsets safeInsets = switch (edge) {
      CoverCameraEdge.right => EdgeInsets.only(right: stripW),
      CoverCameraEdge.left => EdgeInsets.only(left: stripW),
      CoverCameraEdge.top => EdgeInsets.only(top: stripH),
      CoverCameraEdge.bottom => EdgeInsets.only(bottom: stripH),
      CoverCameraEdge.none => EdgeInsets.zero,
    };

    final Rect appRect = Rect.fromLTRB(
      safeInsets.left,
      safeInsets.top,
      math.max(safeInsets.left + 1.0, w - safeInsets.right),
      math.max(safeInsets.top + 1.0, h - safeInsets.bottom),
    );

    // Compute exact safe vs lens sub-rectangles inside the camera strip.
    // When using the natural transform (no manual edge pin), project directly
    // through `DenialOutputTransform.nativeRectToLogical` from the physical
    // MIX Flip 2 native layout:
    //   - camera column: x in [0, stripFraction], y in [0, 1]
    //   - lenses:        x in [0, stripFraction], y in [0, 1 - safeSpan]
    //   - safe header:   x in [0, stripFraction], y in [1 - safeSpan, 1]
    final Rect safeRect;
    final Rect lensRect;
    if (edgeOverride == null || edgeOverride == transformEdge) {
      final normSafe = transform.nativeRectToLogical(
        Rect.fromLTRB(
          0.0,
          1.0 - coverCameraSafeSpanFraction,
          stripFraction,
          1.0,
        ),
      );
      final normLens = transform.nativeRectToLogical(
        Rect.fromLTRB(
          0.0,
          0.0,
          stripFraction,
          1.0 - coverCameraSafeSpanFraction,
        ),
      );
      safeRect = Rect.fromLTRB(
        normSafe.left * w,
        normSafe.top * h,
        normSafe.right * w,
        normSafe.bottom * h,
      ).intersect(stripRect);
      lensRect = Rect.fromLTRB(
        normLens.left * w,
        normLens.top * h,
        normLens.right * w,
        normLens.bottom * h,
      ).intersect(stripRect);
    } else {
      // Manual edge override fallback: follow canonical FlipDuo gravity per edge.
      final safeY = h * coverCameraSafeSpanFraction;
      final safeX = w * coverCameraSafeSpanFraction;
      switch (edge) {
        case CoverCameraEdge.right:
          safeRect = Rect.fromLTRB(stripRect.left, 0, stripRect.right, safeY);
          lensRect = Rect.fromLTRB(stripRect.left, safeY, stripRect.right, h);
        case CoverCameraEdge.left:
          lensRect = Rect.fromLTRB(
            stripRect.left,
            0,
            stripRect.right,
            h - safeY,
          );
          safeRect = Rect.fromLTRB(
            stripRect.left,
            h - safeY,
            stripRect.right,
            h,
          );
        case CoverCameraEdge.top:
          safeRect = Rect.fromLTRB(0, stripRect.top, safeX, stripRect.bottom);
          lensRect = Rect.fromLTRB(
            safeX,
            stripRect.top,
            w,
            stripRect.bottom,
          );
        case CoverCameraEdge.bottom:
          lensRect = Rect.fromLTRB(
            0,
            stripRect.top,
            w - safeX,
            stripRect.bottom,
          );
          safeRect = Rect.fromLTRB(
            w - safeX,
            stripRect.top,
            w,
            stripRect.bottom,
          );
        case CoverCameraEdge.none:
          safeRect = Rect.zero;
          lensRect = Rect.zero;
      }
    }

    final shortSide = math.min(w, h);
    final seamRadius = (shortSide * coverAppSeamCornerRatio)
        .clamp(12.0, 28.0)
        .toDouble();

    return CoverScreenGeometry(
      viewportSize: viewportSize,
      cameraEdge: edge,
      stripFraction: stripFraction,
      cameraStripRect: stripRect,
      cameraSafeRect: safeRect,
      cameraLensRect: lensRect,
      appContentRect: appRect,
      safeAreaInsets: safeInsets,
      appSeamCornerRadius: seamRadius,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is CoverScreenGeometry &&
      other.viewportSize == viewportSize &&
      other.cameraEdge == cameraEdge &&
      other.stripFraction == stripFraction &&
      other.cameraStripRect == cameraStripRect &&
      other.cameraSafeRect == cameraSafeRect &&
      other.cameraLensRect == cameraLensRect &&
      other.appContentRect == appContentRect &&
      other.safeAreaInsets == safeAreaInsets &&
      other.appSeamCornerRadius == appSeamCornerRadius;

  @override
  int get hashCode => Object.hash(
    viewportSize,
    cameraEdge,
    stripFraction,
    cameraStripRect,
    cameraSafeRect,
    cameraLensRect,
    appContentRect,
    safeAreaInsets,
    appSeamCornerRadius,
  );
}

/// Reactive helper for widgets inside the mobile shell stack.
bool isCoverScreen(BuildContext context, WidgetRef ref, {Size? viewportSize}) {
  final layout = ref.watch(sceneDisplayLayoutProvider(ShellPart.of(context)));
  return isCoverScreenViewport(
    viewportSize ?? MediaQuery.sizeOf(context),
    layout,
  );
}

/// Current compositor transform of `DSI-2`, defaulting to `rotate180` (closed
/// upright handheld on MIX Flip 2) while output metadata is still hydrating.
DenialOutputTransform coverOutputTransform(WidgetRef ref) {
  final transform = ref.watch(
    outputConfigurationProvider.select((state) {
      final outputs = state.configuration?.outputs;
      if (outputs == null) return null;
      for (final output in outputs) {
        if (output.name == coverPanelOutputName) {
          return output.transform;
        }
      }
      return null;
    }),
  );
  return transform ?? DenialOutputTransform.rotate180;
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

/// Normalizes a modem technology string into a compact radio label for the
/// FlipDuo-style trio indicator (`5GA`, `5G`, `4G`, `3G`, `2G`).
String normalizeCoverRadioLabel(String raw) {
  final value = raw.trim().toLowerCase();
  if (value.isEmpty) return '';
  if (value == '5ga' ||
      value == '5g-a' ||
      value == '5g+' ||
      value == 'nr-ca' ||
      value == 'nr_ca') {
    return '5GA';
  }
  if (value.contains('5g') || value.contains('nr')) return '5G';
  if (value.contains('4g') || value.contains('lte')) return '4G';
  if (value.contains('3g') ||
      value.contains('umts') ||
      value.contains('hspa') ||
      value.contains('wcdma')) {
    return '3G';
  }
  if (value.contains('2g') ||
      value.contains('gsm') ||
      value.contains('edge') ||
      value.contains('gprs')) {
    return '2G';
  }
  final upper = raw.trim().toUpperCase();
  return upper.length <= 4 ? upper : upper.substring(0, 4);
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
            final horizontalPad = (width * 0.08).clamp(6.0, 16.0);
            final verticalPad = (height * 0.06).clamp(8.0, 18.0);
            final trioSide = math
                .min(width - horizontalPad * 2, height * 0.42)
                .clamp(38.0, 86.0);
            final clockSize = (width * 0.30).clamp(22.0, 44.0);
            final dateSize = (width * 0.115).clamp(11.0, 16.0);

            return Padding(
              padding: EdgeInsets.symmetric(
                horizontal: horizontalPad,
                vertical: verticalPad,
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Flexible(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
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
                        SizedBox(height: (height * 0.025).clamp(3.0, 8.0)),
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
                      ],
                    ),
                  ),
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
