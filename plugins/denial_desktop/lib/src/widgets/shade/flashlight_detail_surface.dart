import 'dart:math' as math;

import 'package:material_ui/material_ui.dart' show Icons;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:denial_flutter_sdk/shell_theme.dart';
import 'package:denial_flutter_sdk/state.dart';

import 'liquid_range_bar.dart';
import 'shade_reference_geometry.dart';

/// Floating vertical torch brightness slider shown when long-pressing the
/// flashlight quick tile. Tapping outside the slider dismisses the popup.
class FlashlightDetailSurface extends ConsumerWidget {
  const FlashlightDetailSurface({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final flashlight = ref.watch(flashlightProvider);
    final controller = ref.read(flashlightProvider.notifier);
    final sliderValue = flashlight.available
        ? (flashlight.on ? flashlight.level : 0.0)
        : null;

    return ShadeReferenceViewport(
      child: SafeArea(
        minimum: const EdgeInsets.all(24),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final maxHeight = constraints.maxHeight.isFinite
                ? constraints.maxHeight
                : 280.0;
            final maxWidth = constraints.maxWidth.isFinite
                ? constraints.maxWidth
                : 112.0;
            final sliderHeight = math.min(
              maxHeight,
              math.min(280.0, math.max(120.0, maxHeight - 48.0)),
            );
            final sliderWidth = math.min(112.0, maxWidth);
            return Center(
              child: SizedBox(
                width: sliderWidth,
                height: sliderHeight,
                child: LiquidRangeBar(
                  icon: Icons.flashlight_on_rounded,
                  iconScale: 1.35,
                  value: sliderValue,
                  trackColor: context.shellColors.brightnessTrack,
                  onChanged: controller.setLevel,
                  onChangeEnd: controller.commitLevel,
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
