import 'dart:io' show Platform;
import 'dart:math' as math;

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

/// Which logical edge of the cover screen carries the physical dual cameras.
enum CoverCameraEdge { none, left, top, right, bottom }

/// Pure-Dart mirror of Wayland/deniald 8-variant output transforms.
enum CoverOutputTransform {
  normal('normal'),
  rotate90('90'),
  rotate180('180'),
  rotate270('270'),
  flipped('flipped'),
  flipped90('flipped-90'),
  flipped180('flipped-180'),
  flipped270('flipped-270');

  const CoverOutputTransform(this.wireName);

  final String wireName;

  /// Maps a point in native panel fractions `[0, 1] x [0, 1]` to logical output
  /// fractions; mirrors deniald `OutputTransform::native_to_logical`.
  ({double x, double y}) nativeToLogical(double x, double y) => switch (this) {
    normal => (x: x, y: y),
    rotate90 => (x: 1.0 - y, y: x),
    rotate180 => (x: 1.0 - x, y: 1.0 - y),
    rotate270 => (x: y, y: 1.0 - x),
    flipped => (x: 1.0 - x, y: y),
    flipped90 => (x: y, y: x),
    flipped180 => (x: x, y: 1.0 - y),
    flipped270 => (x: 1.0 - y, y: 1.0 - x),
  };

  /// Maps a rectangle in native panel fractions into logical output fractions.
  CoverRect nativeRectToLogical(CoverRect native) {
    final p0 = nativeToLogical(native.left, native.top);
    final p1 = nativeToLogical(native.right, native.bottom);
    return CoverRect.fromLTRB(
      math.min(p0.x, p1.x),
      math.min(p0.y, p1.y),
      math.max(p0.x, p1.x),
      math.max(p0.y, p1.y),
    );
  }

  static CoverOutputTransform fromWireName(String wireName) {
    for (final value in values) {
      if (value.wireName == wireName) return value;
    }
    return CoverOutputTransform.rotate180;
  }
}

/// Pure-Dart immutable 2D size.
class CoverSize {
  const CoverSize(this.width, this.height);

  static const CoverSize zero = CoverSize(0.0, 0.0);

  final double width;
  final double height;

  bool get isEmpty => width <= 0.0 || height <= 0.0;
  double get shortestSide => math.min(width.abs(), height.abs());

  @override
  bool operator ==(Object other) =>
      other is CoverSize && other.width == width && other.height == height;

  @override
  int get hashCode => Object.hash(width, height);

  @override
  String toString() => 'CoverSize($width, $height)';
}

/// Pure-Dart immutable rectangle in logical screen coordinates.
class CoverRect {
  const CoverRect.fromLTRB(this.left, this.top, this.right, this.bottom);

  const CoverRect.fromLTWH(double left, double top, double width, double height)
    : left = left,
      top = top,
      right = left + width,
      bottom = top + height;

  static const CoverRect zero = CoverRect.fromLTRB(0.0, 0.0, 0.0, 0.0);

  final double left;
  final double top;
  final double right;
  final double bottom;

  double get width => right - left;
  double get height => bottom - top;
  CoverSize get size => CoverSize(width, height);
  double get centerX => left + width / 2.0;
  double get centerY => top + height / 2.0;
  bool get isEmpty => left >= right || top >= bottom;

  CoverRect intersect(CoverRect other) {
    final l = math.max(left, other.left);
    final t = math.max(top, other.top);
    final r = math.min(right, other.right);
    final b = math.min(bottom, other.bottom);
    if (r <= l || b <= t) {
      return CoverRect.fromLTRB(l, t, math.max(l, r), math.max(t, b));
    }
    return CoverRect.fromLTRB(l, t, r, b);
  }

  @override
  bool operator ==(Object other) =>
      other is CoverRect &&
      other.left == left &&
      other.top == top &&
      other.right == right &&
      other.bottom == bottom;

  @override
  int get hashCode => Object.hash(left, top, right, bottom);

  @override
  String toString() => 'CoverRect.fromLTRB($left, $top, $right, $bottom)';
}

/// Pure-Dart immutable edge insets.
class CoverEdgeInsets {
  const CoverEdgeInsets.only({
    this.left = 0.0,
    this.top = 0.0,
    this.right = 0.0,
    this.bottom = 0.0,
  });

  static const CoverEdgeInsets zero = CoverEdgeInsets.only();

  final double left;
  final double top;
  final double right;
  final double bottom;

  @override
  bool operator ==(Object other) =>
      other is CoverEdgeInsets &&
      other.left == left &&
      other.top == top &&
      other.right == right &&
      other.bottom == bottom;

  @override
  int get hashCode => Object.hash(left, top, right, bottom);

  @override
  String toString() =>
      'CoverEdgeInsets(left: $left, top: $top, right: $right, bottom: $bottom)';
}

/// Pure-Dart descriptor of a display output used for cover-screen detection.
class CoverOutputDescriptor {
  const CoverOutputDescriptor({
    required this.name,
    required this.width,
    required this.height,
  });

  final String name;
  final double width;
  final double height;
}

/// Maps `DSI-2`'s effective output transform to the logical edge carrying the
/// dual-camera column. Mirrors `cover_cutout_edge_for_transform` in deniald's
/// `wayland_frontend/insets.rs`.
CoverCameraEdge coverCameraEdgeForOutputTransform(
  CoverOutputTransform transform,
) => switch (transform) {
  CoverOutputTransform.normal ||
  CoverOutputTransform.flipped180 => CoverCameraEdge.left,
  CoverOutputTransform.rotate90 ||
  CoverOutputTransform.flipped90 => CoverCameraEdge.top,
  CoverOutputTransform.rotate180 ||
  CoverOutputTransform.flipped => CoverCameraEdge.right,
  CoverOutputTransform.rotate270 ||
  CoverOutputTransform.flipped270 => CoverCameraEdge.bottom,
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
/// (`0.0..=80.0`, default `33.0`, single optional trailing `%`).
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

/// Returns true only when [size] and [outputs] describe the near-square outer
/// cover panel (`DSI-2`), never the tall inner foldable display (`DSI-1`) or
/// external 4:3/5:4 monitors (`DP-1`/`HDMI-A-1`).
bool isCoverScreenViewportMetrics(
  CoverSize size,
  List<CoverOutputDescriptor>? outputs,
) {
  final w = size.width;
  final h = size.height;
  if (!w.isFinite || !h.isFinite || w <= 0.0 || h <= 0.0) return false;
  final aspect = math.max(w, h) / math.min(w, h);
  if (aspect >= coverMaxAspectRatio) return false;
  if (outputs != null && outputs.isNotEmpty) {
    if (outputs.length == 1) {
      return outputs.first.name == coverPanelOutputName;
    }
    final matched = outputs
        .where(
          (o) => (o.width - w).abs() < 4.0 && (o.height - h).abs() < 4.0,
        )
        .toList(growable: false);
    if (matched.length == 1) {
      return matched.first.name == coverPanelOutputName;
    }
    if (matched.length > 1) {
      return matched.any((o) => o.name == coverPanelOutputName);
    }
    return outputs.any((o) => o.name == coverPanelOutputName);
  }
  return true;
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

/// Pure-Dart resolved outer-cover geometry in logical screen coordinates.
class CoverScreenMetrics {
  const CoverScreenMetrics({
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

  static const CoverScreenMetrics inactive = CoverScreenMetrics(
    viewportSize: CoverSize.zero,
    cameraEdge: CoverCameraEdge.none,
    stripFraction: 0.0,
    cameraStripRect: CoverRect.zero,
    cameraSafeRect: CoverRect.zero,
    cameraLensRect: CoverRect.zero,
    appContentRect: CoverRect.zero,
    safeAreaInsets: CoverEdgeInsets.zero,
    appSeamCornerRadius: 0.0,
  );

  final CoverSize viewportSize;
  final CoverCameraEdge cameraEdge;
  final double stripFraction;
  final CoverRect cameraStripRect;
  final CoverRect cameraSafeRect;
  final CoverRect cameraLensRect;
  final CoverRect appContentRect;
  final CoverEdgeInsets safeAreaInsets;
  final double appSeamCornerRadius;

  bool get active =>
      cameraEdge != CoverCameraEdge.none &&
      viewportSize.width > 0.0 &&
      viewportSize.height > 0.0 &&
      stripFraction > 0.0 &&
      cameraStripRect.width > 0.0 &&
      cameraStripRect.height > 0.0;

  bool get isSideCamera =>
      active &&
      (cameraEdge == CoverCameraEdge.left ||
          cameraEdge == CoverCameraEdge.right);

  bool get isTopOrBottomCamera =>
      active &&
      (cameraEdge == CoverCameraEdge.top ||
          cameraEdge == CoverCameraEdge.bottom);

  /// Safe insets for the on-screen keyboard across all four cover rotations.
  CoverEdgeInsets get oskInsets {
    if (!active) return CoverEdgeInsets.zero;
    return switch (cameraEdge) {
      CoverCameraEdge.right => CoverEdgeInsets.only(
        right: cameraStripRect.width,
      ),
      CoverCameraEdge.left => CoverEdgeInsets.only(left: cameraStripRect.width),
      CoverCameraEdge.bottom => CoverEdgeInsets.only(
        bottom: cameraStripRect.height,
      ),
      CoverCameraEdge.top => CoverEdgeInsets.only(top: cameraStripRect.height),
      CoverCameraEdge.none => CoverEdgeInsets.zero,
    };
  }

  /// Extra horizontal insets for the top status bar in top-camera landscape so
  /// clock and status icons stay inside the unobstructed corner beside the
  /// physical lenses.
  ({double left, double right}) get statusBarHorizontalInsets {
    if (!active || cameraEdge != CoverCameraEdge.top) {
      return (left: 0.0, right: 0.0);
    }
    final lensCenterX = cameraLensRect.centerX;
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

  /// Pure geometry resolver shared by runtime widgets and pure-Dart unit tests.
  static CoverScreenMetrics resolve({
    required CoverSize viewportSize,
    required bool isCover,
    required CoverOutputTransform transform,
    Map<String, String>? environment,
  }) {
    final w = viewportSize.width;
    final h = viewportSize.height;
    if (!isCover || !w.isFinite || !h.isFinite || w <= 0.0 || h <= 0.0) {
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

    final transformEdge = coverCameraEdgeForOutputTransform(transform);
    final edge = edgeOverride ?? transformEdge;

    final double stripW = (w * stripFraction)
        .roundToDouble()
        .clamp(0.0, math.max(0.0, w - 1.0))
        .toDouble();
    final double stripH = (h * stripFraction)
        .roundToDouble()
        .clamp(0.0, math.max(0.0, h - 1.0))
        .toDouble();

    final double activeStripExtent = switch (edge) {
      CoverCameraEdge.left || CoverCameraEdge.right => stripW,
      CoverCameraEdge.top || CoverCameraEdge.bottom => stripH,
      CoverCameraEdge.none => 0.0,
    };
    if (activeStripExtent <= 0.0) {
      return inactive;
    }

    final CoverRect stripRect = switch (edge) {
      CoverCameraEdge.right => CoverRect.fromLTRB(w - stripW, 0.0, w, h),
      CoverCameraEdge.left => CoverRect.fromLTRB(0.0, 0.0, stripW, h),
      CoverCameraEdge.top => CoverRect.fromLTRB(0.0, 0.0, w, stripH),
      CoverCameraEdge.bottom => CoverRect.fromLTRB(0.0, h - stripH, w, h),
      CoverCameraEdge.none => CoverRect.zero,
    };
    if (stripRect.width <= 0.0 || stripRect.height <= 0.0) {
      return inactive;
    }

    final CoverEdgeInsets safeInsets = switch (edge) {
      CoverCameraEdge.right => CoverEdgeInsets.only(right: stripW),
      CoverCameraEdge.left => CoverEdgeInsets.only(left: stripW),
      CoverCameraEdge.top => CoverEdgeInsets.only(top: stripH),
      CoverCameraEdge.bottom => CoverEdgeInsets.only(bottom: stripH),
      CoverCameraEdge.none => CoverEdgeInsets.zero,
    };

    final double appLeft = safeInsets.left.clamp(0.0, w).toDouble();
    final double appTop = safeInsets.top.clamp(0.0, h).toDouble();
    final double appRight = (w - safeInsets.right).clamp(appLeft, w).toDouble();
    final double appBottom = (h - safeInsets.bottom)
        .clamp(appTop, h)
        .toDouble();
    final CoverRect appRect = CoverRect.fromLTRB(
      appLeft,
      appTop,
      appRight,
      appBottom,
    );

    final CoverRect safeRect;
    final CoverRect lensRect;
    if (edgeOverride == null || edgeOverride == transformEdge) {
      final normSafe = transform.nativeRectToLogical(
        CoverRect.fromLTRB(
          0.0,
          1.0 - coverCameraSafeSpanFraction,
          stripFraction,
          1.0,
        ),
      );
      final normLens = transform.nativeRectToLogical(
        CoverRect.fromLTRB(
          0.0,
          0.0,
          stripFraction,
          1.0 - coverCameraSafeSpanFraction,
        ),
      );
      safeRect = CoverRect.fromLTRB(
        normSafe.left * w,
        normSafe.top * h,
        normSafe.right * w,
        normSafe.bottom * h,
      ).intersect(stripRect);
      lensRect = CoverRect.fromLTRB(
        normLens.left * w,
        normLens.top * h,
        normLens.right * w,
        normLens.bottom * h,
      ).intersect(stripRect);
    } else {
      final safeY = h * coverCameraSafeSpanFraction;
      final safeX = w * coverCameraSafeSpanFraction;
      switch (edge) {
        case CoverCameraEdge.right:
          safeRect = CoverRect.fromLTRB(
            stripRect.left,
            0.0,
            stripRect.right,
            safeY,
          );
          lensRect = CoverRect.fromLTRB(
            stripRect.left,
            safeY,
            stripRect.right,
            h,
          );
        case CoverCameraEdge.left:
          lensRect = CoverRect.fromLTRB(
            stripRect.left,
            0.0,
            stripRect.right,
            h - safeY,
          );
          safeRect = CoverRect.fromLTRB(
            stripRect.left,
            h - safeY,
            stripRect.right,
            h,
          );
        case CoverCameraEdge.top:
          safeRect = CoverRect.fromLTRB(
            0.0,
            stripRect.top,
            safeX,
            stripRect.bottom,
          );
          lensRect = CoverRect.fromLTRB(
            safeX,
            stripRect.top,
            w,
            stripRect.bottom,
          );
        case CoverCameraEdge.bottom:
          lensRect = CoverRect.fromLTRB(
            0.0,
            stripRect.top,
            w - safeX,
            stripRect.bottom,
          );
          safeRect = CoverRect.fromLTRB(
            w - safeX,
            stripRect.top,
            w,
            stripRect.bottom,
          );
        case CoverCameraEdge.none:
          safeRect = CoverRect.zero;
          lensRect = CoverRect.zero;
      }
    }

    final shortSide = math.min(w, h);
    final seamRadius = (shortSide * coverAppSeamCornerRatio)
        .clamp(12.0, 28.0)
        .toDouble();

    return CoverScreenMetrics(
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
      other is CoverScreenMetrics &&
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

/// Clamps the OSK panel height so it never exceeds the cover screen safe
/// application area height (nor goes negative).
double resolveCoverEdgePanelHeight({
  required CoverScreenMetrics cover,
  required double rawHeight,
}) {
  if (!rawHeight.isFinite || rawHeight <= 0.0) return 0.0;
  if (!cover.active) return rawHeight;
  return rawHeight.clamp(0.0, cover.appContentRect.height).toDouble();
}

/// Resolves the on-screen keyboard rectangle in screen coordinates across all
/// four cover rotations, matching `_EdgePanelSheet` 1:1 (including lifting above
/// the bottom camera band in `rotate270` and constraining horizontal span for
/// `left`/`right` side camera columns).
CoverRect resolveCoverEdgePanelRect({
  required CoverScreenMetrics cover,
  required CoverSize viewportSize,
  required double panelHeight,
  required double progress,
}) {
  final clampedProgress = progress.isFinite
      ? progress.clamp(0.0, 1.0).toDouble()
      : 0.0;
  if (!cover.active) {
    final safeHeight = panelHeight.isFinite
        ? panelHeight.clamp(0.0, viewportSize.height).toDouble()
        : 0.0;
    final h = (safeHeight * clampedProgress)
        .clamp(0.0, viewportSize.height)
        .toDouble();
    return CoverRect.fromLTWH(
      0.0,
      viewportSize.height - h,
      viewportSize.width,
      h,
    );
  }
  final app = cover.appContentRect;
  final effectiveHeight = resolveCoverEdgePanelHeight(
    cover: cover,
    rawHeight: panelHeight,
  );
  final h = (effectiveHeight * clampedProgress)
      .clamp(0.0, app.height)
      .toDouble();
  return CoverRect.fromLTWH(app.left, app.bottom - h, app.width, h);
}

/// Resolves the OSK viewport scroll-strip rectangle in screen coordinates so
/// it stays inside the cover safe application area above the keyboard.
CoverRect resolveCoverEdgePanelScrollStripRect({
  required CoverScreenMetrics cover,
  required CoverSize viewportSize,
  required double panelHeight,
  required double stripWidth,
}) {
  if (!cover.active) {
    final w = stripWidth.clamp(0.0, viewportSize.width).toDouble();
    final safePanel = panelHeight.isFinite
        ? panelHeight.clamp(0.0, viewportSize.height).toDouble()
        : 0.0;
    final h = (viewportSize.height - safePanel)
        .clamp(0.0, viewportSize.height)
        .toDouble();
    return CoverRect.fromLTWH(viewportSize.width - w, 0.0, w, h);
  }
  final app = cover.appContentRect;
  final w = stripWidth.clamp(0.0, app.width).toDouble();
  final safePanel = resolveCoverEdgePanelHeight(
    cover: cover,
    rawHeight: panelHeight,
  );
  final h = (app.height - safePanel).clamp(0.0, app.height).toDouble();
  return CoverRect.fromLTWH(app.right - w, app.top, w, h);
}
