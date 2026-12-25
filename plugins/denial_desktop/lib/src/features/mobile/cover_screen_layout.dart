import 'dart:math' as math;
import 'dart:ui' show FontFeature;

import 'package:denial_flutter_sdk/models.dart';
import 'package:denial_flutter_sdk/state.dart';
import 'package:denial_flutter_sdk/tokens.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/phone_desk.dart';
import '../../state/reference_shell_controller.dart';
import '../../widgets/shade/shade_live_scope.dart';
import '../../widgets/shade/status_glyphs.dart';

/// Compositor connector name for the outer clamshell cover panel.
const String coverPanelOutputName = 'DSI-2';

/// Compositor connector name for the inner foldable panel.
const String innerPanelOutputName = 'DSI-1';

/// Fraction of the cover panel width occupied by the dual-camera cutout strip
/// on the right edge (matches `COVER_CAMERA_CUTOUT_PERCENT = 34.0` in deniald).
const double coverCameraStripFraction = 0.34;

/// Near-square aspect-ratio threshold used to identify the cover panel when
/// output names are unavailable (DSI-2 ~1392x1208 = 1.15; DSI-1 ~1224x2912 = 2.38).
const double coverMaxAspectRatio = 1.35;

/// Width in logical pixels of the cover panel's right-side camera cutout strip.
double coverCameraStripWidth(Size size) =>
    size.width * coverCameraStripFraction;

/// Safe insets that keep shell controls clear of the cover camera strip.
EdgeInsets coverCameraCutoutInsets(Size size) =>
    EdgeInsets.only(right: coverCameraStripWidth(size));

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

/// FlipDuo-style clock, battery, and compact signal cluster seated in the
/// upper safe area of the cover screen's right 34% camera strip.
///
/// Only renders on the outer cover screen (`DSI-2`) while the Quick Settings
/// shade is closed. Tapping it opens the Quick Settings / notification shade.
class CoverCameraZoneStatus extends ConsumerWidget {
  const CoverCameraZoneStatus({super.key});

  static const Color _cardBackground = Color(0x99141418);
  static const Color _cardBorder = Color(0x2EFFFFFF);
  static const Color _foreground = Color(0xFFFFFFFF);
  static const Color _subtleForeground = Color(0xB8FFFFFF);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!isCoverScreen(context, ref)) {
      return const SizedBox.shrink();
    }
    final shadeOpen = ref.watch(
      referenceShellProvider.select(
        (state) => state.quickSettingsVisible || state.quickSettingsDragActive,
      ),
    );
    if (shadeOpen || !ShadeLiveScope.of(context)) {
      return const SizedBox.shrink();
    }
    final size = MediaQuery.sizeOf(context);
    final topPadding = MediaQuery.paddingOf(context).top;
    final stripWidth = coverCameraStripWidth(size);
    final horizontalPad = math.min(12.0, stripWidth * 0.08);
    final now = ref.watch(clockProvider).value ?? DateTime.now();
    final battery = ref.watch(batteryProvider);
    final hourText = now.hour.toString().padLeft(2, '0');
    final minuteText = now.minute.toString().padLeft(2, '0');
    final batteryText = battery.capacity == null
        ? '--'
        : '${battery.capacity}%';

    return Positioned(
      top: math.max(topPadding + 8.0, 12.0),
      right: 0,
      width: stripWidth,
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: horizontalPad),
        child: Semantics(
          button: true,
          label: '$hourText:$minuteText, battery $batteryText',
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () =>
                ref.read(referenceShellProvider.notifier).openQuickSettings(),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: _cardBackground,
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: _cardBorder, width: 1),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 10,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Text(
                      hourText,
                      maxLines: 1,
                      style: ShellText.statusClock.copyWith(
                        color: _foreground,
                        fontSize: 32,
                        height: 0.94,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.5,
                        fontFeatures: const <FontFeature>[
                          FontFeature.tabularFigures(),
                        ],
                      ),
                    ),
                    Text(
                      minuteText,
                      maxLines: 1,
                      style: ShellText.statusClock.copyWith(
                        color: _subtleForeground,
                        fontSize: 32,
                        height: 0.94,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.5,
                        fontFeatures: const <FontFeature>[
                          FontFeature.tabularFigures(),
                        ],
                      ),
                    ),
                    const SizedBox(height: 8),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          BatteryIconMark(
                            status: battery,
                            scale: 0.85,
                            color: _foreground,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            batteryText,
                            maxLines: 1,
                            style: ShellText.base.copyWith(
                              color: _foreground,
                              fontSize: 12,
                              height: 1.0,
                              fontWeight: FontWeight.w600,
                              fontFeatures: const <FontFeature>[
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 6),
                    const FittedBox(
                      fit: BoxFit.scaleDown,
                      child: MobileConnectivityMarks(
                        color: _foreground,
                        scale: 0.78,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
