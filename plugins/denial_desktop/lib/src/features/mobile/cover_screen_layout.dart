import 'dart:math' as math;

import 'package:denial_flutter_sdk/models.dart';
import 'package:denial_flutter_sdk/state.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/phone_desk.dart';

/// Compositor connector name for the outer clamshell cover panel.
const String coverPanelOutputName = 'DSI-2';

/// Compositor connector name for the inner foldable panel.
const String innerPanelOutputName = 'DSI-1';

/// Fraction of the cover panel axis occupied by the dual-camera cutout strip
/// (matches `COVER_CAMERA_CUTOUT_PERCENT = 34.0` in deniald).
const double coverCameraStripFraction = 0.34;

/// Fraction of the top edge occupied by the two camera lenses when the cover
/// screen is rotated 90 degrees so the cameras sit at top-right.
const double coverTopCameraRightFraction = 0.52;

/// Near-square aspect-ratio threshold used to identify the cover panel when
/// output names are unavailable (DSI-2 ~1392x1208 = 1.15; DSI-1 ~1224x2912 = 2.38).
const double coverMaxAspectRatio = 1.35;

/// Which logical edge of the cover screen carries the physical dual cameras.
enum CoverCameraEdge { none, left, top, right, bottom }

/// Maps the cover panel's output transform to the logical edge where the
/// physical dual cameras sit (matching `cover_cutout_edge_for_transform` in
/// deniald's `wayland_frontend/insets.rs`).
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

/// Returns true only when [size] and [layout] describe the near-square outer
/// cover screen (`DSI-2`), never the tall inner screen (`DSI-1`).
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

/// Reactive helper for widgets inside the mobile shell stack.
bool isCoverScreen(BuildContext context, WidgetRef ref) {
  final layout = ref.watch(sceneDisplayLayoutProvider(ShellPart.of(context)));
  return isCoverScreenViewport(MediaQuery.sizeOf(context), layout);
}

/// Which logical edge of the cover screen currently holds the dual cameras,
/// or [CoverCameraEdge.none] when not on the cover screen.
CoverCameraEdge coverCameraEdge(BuildContext context, WidgetRef ref) {
  if (!isCoverScreen(context, ref)) {
    return CoverCameraEdge.none;
  }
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
  return transform == null
      ? CoverCameraEdge.right
      : coverCameraEdgeForTransform(transform);
}

/// Extra horizontal insets for the collapsed status bar on the cover screen
/// so clock and status icons always stay clear of the physical dual cameras
/// in every rotation.
({double left, double right}) coverStatusBarInsets(
  BuildContext context,
  WidgetRef ref,
  Size size,
) {
  return switch (coverCameraEdge(context, ref)) {
    CoverCameraEdge.right => (left: 0.0, right: size.width * coverCameraStripFraction),
    CoverCameraEdge.left => (left: size.width * coverCameraStripFraction, right: 0.0),
    CoverCameraEdge.top => (left: 0.0, right: size.width * coverTopCameraRightFraction),
    CoverCameraEdge.bottom || CoverCameraEdge.none => (left: 0.0, right: 0.0),
  };
}

/// Safe insets for the on-screen keyboard on the cover screen across all four
/// rotations.
EdgeInsets coverOskCutoutInsets(
  BuildContext context,
  WidgetRef ref,
  Size size,
) {
  return switch (coverCameraEdge(context, ref)) {
    CoverCameraEdge.right => EdgeInsets.only(right: size.width * coverCameraStripFraction),
    CoverCameraEdge.left => EdgeInsets.only(left: size.width * coverCameraStripFraction),
    CoverCameraEdge.bottom => EdgeInsets.only(bottom: size.height * coverCameraStripFraction),
    CoverCameraEdge.top || CoverCameraEdge.none => EdgeInsets.zero,
  };
}
