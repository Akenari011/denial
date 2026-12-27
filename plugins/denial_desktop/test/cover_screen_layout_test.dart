import 'package:denial_desktop/src/features/mobile/cover_screen_layout.dart';
import 'package:denial_flutter_sdk/models.dart';
import 'package:flutter/widgets.dart';
import 'package:test/test.dart';

void main() {
  group('coverCameraEdgeForTransform', () {
    test('maps all 8 transform variants identically to deniald insets.rs', () {
      expect(
        coverCameraEdgeForTransform(DenialOutputTransform.normal),
        CoverCameraEdge.left,
      );
      expect(
        coverCameraEdgeForTransform(DenialOutputTransform.flipped180),
        CoverCameraEdge.left,
      );
      expect(
        coverCameraEdgeForTransform(DenialOutputTransform.rotate90),
        CoverCameraEdge.top,
      );
      expect(
        coverCameraEdgeForTransform(DenialOutputTransform.flipped90),
        CoverCameraEdge.top,
      );
      expect(
        coverCameraEdgeForTransform(DenialOutputTransform.rotate180),
        CoverCameraEdge.right,
      );
      expect(
        coverCameraEdgeForTransform(DenialOutputTransform.flipped),
        CoverCameraEdge.right,
      );
      expect(
        coverCameraEdgeForTransform(DenialOutputTransform.rotate270),
        CoverCameraEdge.bottom,
      );
      expect(
        coverCameraEdgeForTransform(DenialOutputTransform.flipped270),
        CoverCameraEdge.bottom,
      );
    });
  });

  group('CoverScreenGeometry.resolve', () {
    const portraitSize = Size(402.0, 464.0);
    const landscapeSize = Size(464.0, 402.0);
    const emptyEnv = <String, String>{};

    test('upright portrait (rotate180) puts cameras on right and safe header top-right', () {
      final geo = CoverScreenGeometry.resolve(
        viewportSize: portraitSize,
        isCover: true,
        transform: DenialOutputTransform.rotate180,
        environment: emptyEnv,
      );
      expect(geo.active, isTrue);
      expect(geo.cameraEdge, CoverCameraEdge.right);
      expect(geo.isSideCamera, isTrue);
      expect(geo.stripFraction, closeTo(0.33, 1e-6));
      expect(geo.cameraStripRect.right, portraitSize.width);
      expect(geo.cameraSafeRect.top, closeTo(0.0, 1e-3));
      expect(
        geo.cameraSafeRect.height,
        closeTo(portraitSize.height * coverCameraSafeSpanFraction, 1.0),
      );
      expect(geo.cameraLensRect.bottom, closeTo(portraitSize.height, 1e-3));
      expect(geo.appSeamBorderRadius.topRight.x, greaterThan(0));
      expect(geo.appSeamBorderRadius.bottomRight.x, greaterThan(0));
      expect(geo.appSeamBorderRadius.topLeft, Radius.zero);
      expect(geo.appSeamBorderRadius.bottomLeft, Radius.zero);
      expect(geo.oskInsets.right, geo.cameraStripRect.width);
      expect(geo.oskInsets.left, 0.0);
    });

    test('inverted portrait (normal) puts cameras on left and safe header bottom-left', () {
      final geo = CoverScreenGeometry.resolve(
        viewportSize: portraitSize,
        isCover: true,
        transform: DenialOutputTransform.normal,
        environment: emptyEnv,
      );
      expect(geo.cameraEdge, CoverCameraEdge.left);
      expect(geo.cameraStripRect.left, 0.0);
      expect(geo.cameraSafeRect.bottom, closeTo(portraitSize.height, 1e-3));
      expect(geo.cameraLensRect.top, closeTo(0.0, 1e-3));
      expect(geo.appSeamBorderRadius.topLeft.x, greaterThan(0));
      expect(geo.appSeamBorderRadius.bottomLeft.x, greaterThan(0));
      expect(geo.appSeamBorderRadius.topRight, Radius.zero);
      expect(geo.oskInsets.left, geo.cameraStripRect.width);
    });

    test('landscape rotate90 puts cameras on top-right and status bar stays clear on top-left', () {
      final geo = CoverScreenGeometry.resolve(
        viewportSize: landscapeSize,
        isCover: true,
        transform: DenialOutputTransform.rotate90,
        environment: emptyEnv,
      );
      expect(geo.cameraEdge, CoverCameraEdge.top);
      expect(geo.isTopOrBottomCamera, isTrue);
      expect(geo.cameraSafeRect.left, closeTo(0.0, 1e-3));
      expect(geo.cameraLensRect.right, closeTo(landscapeSize.width, 1e-3));
      expect(geo.statusBarHorizontalInsets.left, 0.0);
      expect(
        geo.statusBarHorizontalInsets.right,
        closeTo(landscapeSize.width * (1.0 - coverCameraSafeSpanFraction), 1.0),
      );
      expect(geo.appSeamBorderRadius.topLeft.x, greaterThan(0));
      expect(geo.appSeamBorderRadius.topRight.x, greaterThan(0));
      expect(geo.appSeamBorderRadius.bottomLeft, Radius.zero);
      expect(geo.oskInsets.top, geo.cameraStripRect.height);
    });

    test('landscape rotate270 puts cameras on bottom and lifts OSK above bottom strip', () {
      final geo = CoverScreenGeometry.resolve(
        viewportSize: landscapeSize,
        isCover: true,
        transform: DenialOutputTransform.rotate270,
        environment: emptyEnv,
      );
      expect(geo.cameraEdge, CoverCameraEdge.bottom);
      expect(geo.cameraStripRect.bottom, landscapeSize.height);
      expect(geo.cameraSafeRect.right, closeTo(landscapeSize.width, 1e-3));
      expect(geo.appSeamBorderRadius.bottomLeft.x, greaterThan(0));
      expect(geo.appSeamBorderRadius.bottomRight.x, greaterThan(0));
      expect(geo.appSeamBorderRadius.topLeft, Radius.zero);
      expect(geo.oskInsets.bottom, geo.cameraStripRect.height);
      expect(geo.statusBarHorizontalInsets.left, 0.0);
      expect(geo.statusBarHorizontalInsets.right, 0.0);
    });

    test('environment overrides match deniald edge/percent rules', () {
      final disabled = CoverScreenGeometry.resolve(
        viewportSize: portraitSize,
        isCover: true,
        transform: DenialOutputTransform.rotate180,
        environment: const <String, String>{
          coverCutoutEdgeEnv: 'NONE',
          coverCutoutPercentEnv: '40%',
        },
      );
      expect(disabled.active, isFalse);

      final custom = CoverScreenGeometry.resolve(
        viewportSize: portraitSize,
        isCover: true,
        transform: DenialOutputTransform.rotate180,
        environment: const <String, String>{
          coverCutoutEdgeEnv: ' Left ',
          coverCutoutPercentEnv: '25%',
        },
      );
      expect(custom.active, isTrue);
      expect(custom.cameraEdge, CoverCameraEdge.left);
      expect(custom.stripFraction, closeTo(0.25, 1e-6));

      final clamped = CoverScreenGeometry.resolve(
        viewportSize: portraitSize,
        isCover: true,
        transform: DenialOutputTransform.rotate180,
        environment: const <String, String>{
          coverCutoutEdgeEnv: 'auto',
          coverCutoutPercentEnv: '95',
        },
      );
      expect(clamped.cameraEdge, CoverCameraEdge.right);
      expect(clamped.stripFraction, closeTo(0.80, 1e-6));
    });

    test('non-cover viewport is always inactive', () {
      expect(isCoverScreenViewport(const Size(408, 970), null), isFalse);
      expect(isCoverScreenViewport(const Size(402, 464), null), isTrue);
      final geo = CoverScreenGeometry.resolve(
        viewportSize: const Size(408, 970),
        isCover: false,
        transform: DenialOutputTransform.rotate180,
        environment: emptyEnv,
      );
      expect(geo.active, isFalse);
    });
  });

  test('normalizeCoverRadioLabel maps 5GA/5G/4G/3G/2G cleanly', () {
    expect(normalizeCoverRadioLabel('5ga'), '5GA');
    expect(normalizeCoverRadioLabel('5G-A'), '5GA');
    expect(normalizeCoverRadioLabel('nr'), '5G');
    expect(normalizeCoverRadioLabel('lte'), '4G');
    expect(normalizeCoverRadioLabel('hspa+'), '3G');
    expect(normalizeCoverRadioLabel('gsm'), '2G');
    expect(normalizeCoverRadioLabel(''), '');
  });
}
