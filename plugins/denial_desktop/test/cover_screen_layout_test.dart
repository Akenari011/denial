import 'package:denial_desktop/src/features/mobile/cover_screen_geometry.dart';
import 'package:test/test.dart';

void main() {
  group('coverCameraEdgeForOutputTransform', () {
    test('maps all eight transform variants identically to deniald', () {
      expect(
        coverCameraEdgeForOutputTransform(CoverOutputTransform.normal),
        CoverCameraEdge.left,
      );
      expect(
        coverCameraEdgeForOutputTransform(CoverOutputTransform.flipped180),
        CoverCameraEdge.left,
      );
      expect(
        coverCameraEdgeForOutputTransform(CoverOutputTransform.rotate90),
        CoverCameraEdge.top,
      );
      expect(
        coverCameraEdgeForOutputTransform(CoverOutputTransform.flipped90),
        CoverCameraEdge.top,
      );
      expect(
        coverCameraEdgeForOutputTransform(CoverOutputTransform.rotate180),
        CoverCameraEdge.right,
      );
      expect(
        coverCameraEdgeForOutputTransform(CoverOutputTransform.flipped),
        CoverCameraEdge.right,
      );
      expect(
        coverCameraEdgeForOutputTransform(CoverOutputTransform.rotate270),
        CoverCameraEdge.bottom,
      );
      expect(
        coverCameraEdgeForOutputTransform(CoverOutputTransform.flipped270),
        CoverCameraEdge.bottom,
      );
    });
  });

  group('CoverScreenMetrics.resolve', () {
    const portraitSize = CoverSize(402, 464);
    const landscapeSize = CoverSize(464, 402);
    const emptyEnv = <String, String>{};

    test('upright closed portrait (rotate180) puts cameras on right and safe header top-right', () {
      final geo = CoverScreenMetrics.resolve(
        viewportSize: portraitSize,
        isCover: true,
        transform: CoverOutputTransform.rotate180,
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
      expect(geo.appSeamCornerRadius, greaterThan(0.0));
      expect(geo.oskInsets.right, geo.cameraStripRect.width);
      expect(geo.oskInsets.left, 0.0);
    });

    test('inverted portrait (normal) puts cameras on left and safe header bottom-left', () {
      final geo = CoverScreenMetrics.resolve(
        viewportSize: portraitSize,
        isCover: true,
        transform: CoverOutputTransform.normal,
        environment: emptyEnv,
      );
      expect(geo.active, isTrue);
      expect(geo.cameraEdge, CoverCameraEdge.left);
      expect(geo.cameraStripRect.left, 0.0);
      expect(geo.cameraSafeRect.bottom, closeTo(portraitSize.height, 1e-3));
      expect(geo.cameraLensRect.top, closeTo(0.0, 1e-3));
      expect(geo.oskInsets.left, geo.cameraStripRect.width);
      expect(geo.appContentRect.left, geo.cameraStripRect.width);
      expect(geo.appContentRect.right, portraitSize.width);
    });

    test('landscape rotate90 puts cameras on top-right and status bar stays clear on top-left', () {
      final geo = CoverScreenMetrics.resolve(
        viewportSize: landscapeSize,
        isCover: true,
        transform: CoverOutputTransform.rotate90,
        environment: emptyEnv,
      );
      expect(geo.active, isTrue);
      expect(geo.cameraEdge, CoverCameraEdge.top);
      expect(geo.isTopOrBottomCamera, isTrue);
      expect(geo.cameraSafeRect.left, closeTo(0.0, 1e-3));
      expect(geo.cameraLensRect.right, closeTo(landscapeSize.width, 1e-3));
      expect(geo.statusBarHorizontalInsets.left, 0.0);
      expect(
        geo.statusBarHorizontalInsets.right,
        closeTo(landscapeSize.width * (1.0 - coverCameraSafeSpanFraction), 1.0),
      );
      expect(geo.oskInsets.top, geo.cameraStripRect.height);
    });

    test('landscape rotate270 puts cameras on bottom and lifts OSK above bottom strip', () {
      final geo = CoverScreenMetrics.resolve(
        viewportSize: landscapeSize,
        isCover: true,
        transform: CoverOutputTransform.rotate270,
        environment: emptyEnv,
      );
      expect(geo.active, isTrue);
      expect(geo.cameraEdge, CoverCameraEdge.bottom);
      expect(geo.cameraStripRect.bottom, landscapeSize.height);
      expect(geo.cameraSafeRect.right, closeTo(landscapeSize.width, 1e-3));
      expect(geo.oskInsets.bottom, geo.cameraStripRect.height);
      expect(geo.statusBarHorizontalInsets.left, 0.0);
      expect(geo.statusBarHorizontalInsets.right, 0.0);
    });

    test('environment overrides match deniald edge/percent rules including double percent', () {
      final disabled = CoverScreenMetrics.resolve(
        viewportSize: portraitSize,
        isCover: true,
        transform: CoverOutputTransform.rotate180,
        environment: const <String, String>{
          coverCutoutEdgeEnv: 'NONE',
          coverCutoutPercentEnv: '40%',
        },
      );
      expect(disabled.active, isFalse);

      final custom = CoverScreenMetrics.resolve(
        viewportSize: portraitSize,
        isCover: true,
        transform: CoverOutputTransform.rotate180,
        environment: const <String, String>{
          coverCutoutEdgeEnv: ' Left ',
          coverCutoutPercentEnv: '25%',
        },
      );
      expect(custom.active, isTrue);
      expect(custom.cameraEdge, CoverCameraEdge.left);
      expect(custom.stripFraction, closeTo(0.25, 1e-6));

      final clamped = CoverScreenMetrics.resolve(
        viewportSize: portraitSize,
        isCover: true,
        transform: CoverOutputTransform.rotate180,
        environment: const <String, String>{
          coverCutoutEdgeEnv: 'auto',
          coverCutoutPercentEnv: '95',
        },
      );
      expect(clamped.cameraEdge, CoverCameraEdge.right);
      expect(clamped.stripFraction, closeTo(0.80, 1e-6));

      // Double trailing `%` must fall back to default 33.0% (matching deniald).
      expect(parseCoverCameraPercentOverride('25%%'), 33.0);
      expect(parseCoverCameraPercentOverride(' 25 % '), 25.0);
    });

    test('tiny percentages rounding to 0px and tiny viewports stay inactive and never overflow', () {
      for (final pct in const <String>['0.01', '0.1']) {
        final geo = CoverScreenMetrics.resolve(
          viewportSize: portraitSize,
          isCover: true,
          transform: CoverOutputTransform.rotate180,
          environment: <String, String>{coverCutoutPercentEnv: pct},
        );
        expect(geo.active, isFalse);
        expect(geo.cameraEdge, CoverCameraEdge.none);
        expect(geo.cameraStripRect, CoverRect.zero);
      }

      for (final tiny in const <CoverSize>[
        CoverSize(0.5, 0.5),
        CoverSize(1.0, 1.0),
      ]) {
        final geo = CoverScreenMetrics.resolve(
          viewportSize: tiny,
          isCover: true,
          transform: CoverOutputTransform.rotate180,
          environment: emptyEnv,
        );
        expect(geo.active, isFalse);
        expect(geo.appContentRect.right, lessThanOrEqualTo(tiny.width));
        expect(geo.appContentRect.bottom, lessThanOrEqualTo(tiny.height));
      }

      final small2x2 = CoverScreenMetrics.resolve(
        viewportSize: const CoverSize(2.0, 2.0),
        isCover: true,
        transform: CoverOutputTransform.rotate180,
        environment: emptyEnv,
      );
      expect(small2x2.active, isTrue);
      expect(small2x2.cameraStripRect.width, 1.0);
      expect(small2x2.appContentRect.left, 0.0);
      expect(small2x2.appContentRect.right, 1.0);
      expect(small2x2.appContentRect.bottom, 2.0);
    });
  });

  group('isCoverScreenViewportMetrics', () {
    test('rejects inner display and external near-square monitors', () {
      expect(
        isCoverScreenViewportMetrics(const CoverSize(408, 970), null),
        isFalse,
      );
      expect(
        isCoverScreenViewportMetrics(const CoverSize(402, 464), null),
        isTrue,
      );

      // Single external 5:4 monitor (1280x1024, aspect 1.25 < 1.35) must NOT match.
      expect(
        isCoverScreenViewportMetrics(
          const CoverSize(1280, 1024),
          const <CoverOutputDescriptor>[
            CoverOutputDescriptor(name: 'DP-1', width: 1280, height: 1024),
          ],
        ),
        isFalse,
      );

      // Multi-monitor with DSI-2 + external 1280x1024 DP-1: only DSI-2 matches.
      const multi = <CoverOutputDescriptor>[
        CoverOutputDescriptor(name: 'DSI-2', width: 402, height: 464),
        CoverOutputDescriptor(name: 'DP-1', width: 1280, height: 1024),
      ];
      expect(
        isCoverScreenViewportMetrics(const CoverSize(1280, 1024), multi),
        isFalse,
      );
      expect(
        isCoverScreenViewportMetrics(const CoverSize(402, 464), multi),
        isTrue,
      );
    });
  });

  group('cover OSK height and 4-way rects', () {
    const portraitSize = CoverSize(402, 464);
    const landscapeSize = CoverSize(464, 402);
    const emptyEnv = <String, String>{};

    test('clamps raw OSK height within cover safe height', () {
      final geo = CoverScreenMetrics.resolve(
        viewportSize: landscapeSize,
        isCover: true,
        transform: CoverOutputTransform.rotate270,
        environment: emptyEnv,
      );
      expect(
        resolveCoverEdgePanelHeight(cover: geo, rawHeight: 999.0),
        geo.appContentRect.height,
      );
      expect(
        resolveCoverEdgePanelHeight(cover: geo, rawHeight: 160.0),
        160.0,
      );
      expect(
        resolveCoverEdgePanelHeight(cover: geo, rawHeight: -10.0),
        0.0,
      );
    });

    test('places OSK and scroll strip strictly inside safe app rect in all 4 rotations', () {
      // Right camera (upright portrait)
      final rightGeo = CoverScreenMetrics.resolve(
        viewportSize: portraitSize,
        isCover: true,
        transform: CoverOutputTransform.rotate180,
        environment: emptyEnv,
      );
      final rightOsk = resolveCoverEdgePanelRect(
        cover: rightGeo,
        viewportSize: portraitSize,
        panelHeight: 180.0,
        progress: 1.0,
      );
      expect(rightOsk.left, 0.0);
      expect(rightOsk.right, rightGeo.appContentRect.right);
      expect(rightOsk.bottom, portraitSize.height);
      expect(rightOsk.height, 180.0);
      final rightStrip = resolveCoverEdgePanelScrollStripRect(
        cover: rightGeo,
        viewportSize: portraitSize,
        panelHeight: 180.0,
        stripWidth: 32.0,
      );
      expect(rightStrip.right, rightGeo.appContentRect.right);
      expect(rightStrip.bottom, rightOsk.top);

      // Left camera (inverted portrait)
      final leftGeo = CoverScreenMetrics.resolve(
        viewportSize: portraitSize,
        isCover: true,
        transform: CoverOutputTransform.normal,
        environment: emptyEnv,
      );
      final leftOsk = resolveCoverEdgePanelRect(
        cover: leftGeo,
        viewportSize: portraitSize,
        panelHeight: 180.0,
        progress: 1.0,
      );
      expect(leftOsk.left, leftGeo.cameraStripRect.width);
      expect(leftOsk.right, portraitSize.width);
      expect(leftOsk.bottom, portraitSize.height);

      // Top camera (landscape 90)
      final topGeo = CoverScreenMetrics.resolve(
        viewportSize: landscapeSize,
        isCover: true,
        transform: CoverOutputTransform.rotate90,
        environment: emptyEnv,
      );
      final topOsk = resolveCoverEdgePanelRect(
        cover: topGeo,
        viewportSize: landscapeSize,
        panelHeight: 150.0,
        progress: 1.0,
      );
      expect(topOsk.left, 0.0);
      expect(topOsk.right, landscapeSize.width);
      expect(topOsk.top, greaterThanOrEqualTo(topGeo.cameraStripRect.bottom));
      expect(topOsk.bottom, landscapeSize.height);

      // Bottom camera (landscape 270): OSK lifted strictly above bottom camera strip!
      final bottomGeo = CoverScreenMetrics.resolve(
        viewportSize: landscapeSize,
        isCover: true,
        transform: CoverOutputTransform.rotate270,
        environment: emptyEnv,
      );
      final bottomOsk = resolveCoverEdgePanelRect(
        cover: bottomGeo,
        viewportSize: landscapeSize,
        panelHeight: 150.0,
        progress: 1.0,
      );
      expect(bottomOsk.left, 0.0);
      expect(bottomOsk.right, landscapeSize.width);
      expect(bottomOsk.bottom, bottomGeo.cameraStripRect.top);
      expect(bottomOsk.top, bottomGeo.cameraStripRect.top - 150.0);
      final bottomStrip = resolveCoverEdgePanelScrollStripRect(
        cover: bottomGeo,
        viewportSize: landscapeSize,
        panelHeight: 150.0,
        stripWidth: 32.0,
      );
      expect(bottomStrip.top, 0.0);
      expect(bottomStrip.bottom, bottomOsk.top);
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
