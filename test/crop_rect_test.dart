import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:sardry_image_tools/sardry_image_tools.dart';

const double _eps = 1e-9;
void _expectValid(CropRect r, {double tolerance = 1e-12}) {
  final values = <double>[r.left, r.top, r.width, r.height];
  expect(values.every((v) => v.isFinite), isTrue, reason: '$r');
  expect(r.left, greaterThanOrEqualTo(0.0), reason: '$r');
  expect(r.top, greaterThanOrEqualTo(0.0), reason: '$r');
  expect(r.width, greaterThan(0.0), reason: '$r');
  expect(r.height, greaterThan(0.0), reason: '$r');
  expect(r.width, lessThanOrEqualTo(1.0), reason: '$r');
  expect(r.height, lessThanOrEqualTo(1.0), reason: '$r');
  expect(r.left + r.width, lessThanOrEqualTo(1.0 + tolerance), reason: '$r');
  expect(r.top + r.height, lessThanOrEqualTo(1.0 + tolerance), reason: '$r');
}

void _expectRectClose(
  CropRect actual,
  CropRect expected, {
  double tolerance = _eps,
}) {
  expect(actual.left, closeTo(expected.left, tolerance));
  expect(actual.top, closeTo(expected.top, tolerance));
  expect(actual.width, closeTo(expected.width, tolerance));
  expect(actual.height, closeTo(expected.height, tolerance));
}

bool _movesLeft(CropHandle h) =>
    h == CropHandle.topLeft ||
    h == CropHandle.left ||
    h == CropHandle.bottomLeft;
bool _movesRight(CropHandle h) =>
    h == CropHandle.topRight ||
    h == CropHandle.right ||
    h == CropHandle.bottomRight;
bool _movesTop(CropHandle h) =>
    h == CropHandle.topLeft || h == CropHandle.top || h == CropHandle.topRight;
bool _movesBottom(CropHandle h) =>
    h == CropHandle.bottomLeft ||
    h == CropHandle.bottom ||
    h == CropHandle.bottomRight;
void _expectAnchors(
  CropRect result,
  CropRect start,
  CropHandle handle, {
  required bool fixedRatio,
}) {
  if (_movesLeft(handle)) expect(result.right, closeTo(start.right, 1e-9));
  if (_movesRight(handle)) expect(result.left, closeTo(start.left, 1e-9));
  if (_movesTop(handle)) expect(result.bottom, closeTo(start.bottom, 1e-9));
  if (_movesBottom(handle)) expect(result.top, closeTo(start.top, 1e-9));
  if (!fixedRatio) return;
  if (handle == CropHandle.left || handle == CropHandle.right) {
    expect(
      result.top + result.height / 2,
      closeTo(start.top + start.height / 2, 1e-9),
    );
  } else if (handle == CropHandle.top || handle == CropHandle.bottom) {
    expect(
      result.left + result.width / 2,
      closeTo(start.left + start.width / 2, 1e-9),
    );
  }
}

const List<CropAspectRatio> _presetRatios = <CropAspectRatio>[
  CropAspectRatio.square,
  CropAspectRatio.ratio4x3,
  CropAspectRatio.ratio16x9,
  CropAspectRatio.ratio3x4,
  CropAspectRatio.ratio9x16,
];
void main() {
  group('CropAspectRatio', () {
    test('presets and custom validation', () {
      expect(CropAspectRatio.free.isFree, isTrue);
      expect(CropAspectRatio.free.value, isNull);
      expect(CropAspectRatio.square.value, 1.0);
      expect(CropAspectRatio.ratio4x3.value, closeTo(4 / 3, 1e-15));
      expect(CropAspectRatio.ratio16x9.value, closeTo(16 / 9, 1e-15));
      expect(CropAspectRatio.ratio3x4.value, closeTo(3 / 4, 1e-15));
      expect(CropAspectRatio.ratio9x16.value, closeTo(9 / 16, 1e-15));
      final CropAspectRatio custom = CropAspectRatio(2.5, 1.5);
      expect(custom.isFree, isFalse);
      expect(custom.value, closeTo(2.5 / 1.5, 1e-15));
      for (final (double w, double h) in <(double, double)>[
        (0, 1),
        (1, 0),
        (-1, 2),
        (double.nan, 1),
        (double.infinity, 1),
        (1e308, 1),
        (CropAspectRatio.maxValue * 2, 1),
        (CropAspectRatio.minValue / 2, 1),
      ]) {
        expect(() => CropAspectRatio(w, h), throwsArgumentError);
      }
    });
  });
  group('CropRect basics', () {
    test('full constant and toPixelRect', () {
      _expectValid(CropRect.full);
      expect(
        CropRect.full.toPixelRect(40, 30),
        const PixelCropRect(0, 0, 40, 30),
      );
      expect(CropRect.full.toPixelRect(1, 1), const PixelCropRect(0, 0, 1, 1));
      expect(
        const CropRect(
          left: 0.1,
          top: 0.2,
          width: 0.5,
          height: 0.5,
        ).toPixelRect(40, 30),
        const PixelCropRect(4, 6, 20, 15),
      );
      expect(
        const CropRect(
          left: 0.0125,
          top: 0.0125,
          width: 0.9875,
          height: 0.9875,
        ).toPixelRect(40, 30),
        const PixelCropRect(0, 0, 40, 30),
      );
      expect(() => CropRect.full.toPixelRect(0, 10), throwsArgumentError);
    });
    test('copyWith, clampToUnit, and moveBy', () {
      const CropRect a = CropRect(left: 0.1, top: 0.2, width: 0.3, height: 0.4);
      final CropRect copied = a.copyWith(left: 0.5, height: 0.5);
      expect(
        <double>[copied.left, copied.top, copied.width, copied.height],
        <double>[0.5, 0.2, 0.3, 0.5],
      );
      _expectValid(copied);
      expect(a.clampToUnit(), same(a));
      const CropRect base = CropRect(
        left: 0.2,
        top: 0.3,
        width: 0.5,
        height: 0.4,
      );
      _expectRectClose(
        base.moveBy(0.1, -0.1),
        const CropRect(left: 0.3, top: 0.2, width: 0.5, height: 0.4),
      );
      _expectRectClose(
        base.moveBy(-5, -5),
        const CropRect(left: 0, top: 0, width: 0.5, height: 0.4),
      );
      expect(CropRect.full.moveBy(0.2, -0.3), CropRect.full);
      expect(base.moveBy(double.nan, 0), base);
    });
  });
  group('CropRect.resize without aspect ratio', () {
    const CropRect base = CropRect(
      left: 0.2,
      top: 0.2,
      width: 0.6,
      height: 0.6,
    );
    test('all handles move their edges and keep opposite edges fixed', () {
      for (final CropHandle handle in CropHandle.values) {
        final double dx = _movesLeft(handle)
            ? 0.05
            : _movesRight(handle)
            ? -0.05
            : 0.1;
        final double dy = _movesTop(handle)
            ? 0.05
            : _movesBottom(handle)
            ? -0.05
            : 0.1;
        final CropRect result = base.resize(handle, dx, dy);
        _expectValid(result);
        final double left = _movesLeft(handle) ? base.left + dx : base.left;
        final double right = _movesRight(handle) ? base.right + dx : base.right;
        final double top = _movesTop(handle) ? base.top + dy : base.top;
        final double bottom = _movesBottom(handle)
            ? base.bottom + dy
            : base.bottom;
        _expectRectClose(
          result,
          CropRect(
            left: left,
            top: top,
            width: right - left,
            height: bottom - top,
          ),
        );
      }
      expect(base.resize(CropHandle.left, double.nan, 0), base);
    });
    test('minSize applies to every handle and clamps small rects', () {
      for (final CropHandle handle in CropHandle.values) {
        final double dx = _movesLeft(handle)
            ? 5
            : _movesRight(handle)
            ? -5
            : 0;
        final double dy = _movesTop(handle)
            ? 5
            : _movesBottom(handle)
            ? -5
            : 0;
        final CropRect result = base.resize(handle, dx, dy, minSize: 0.1);
        _expectValid(result);
        expect(
          result.width,
          closeTo(_movesLeft(handle) || _movesRight(handle) ? 0.1 : 0.6, _eps),
        );
        expect(
          result.height,
          closeTo(_movesTop(handle) || _movesBottom(handle) ? 0.1 : 0.6, _eps),
        );
      }
      _expectRectClose(
        base.resize(CropHandle.right, 5, 0, minSize: 5),
        const CropRect(left: 0.2, top: 0.2, width: 0.8, height: 0.6),
      );
    });
    test('randomized resize keeps invariants and fixed edges', () {
      final math.Random random = math.Random(42);
      for (var i = 0; i < 300; i++) {
        final double width = 0.2 + random.nextDouble() * 0.6;
        final double height = 0.2 + random.nextDouble() * 0.6;
        final CropRect start = CropRect(
          left: random.nextDouble() * (1.0 - width),
          top: random.nextDouble() * (1.0 - height),
          width: width,
          height: height,
        );
        final CropHandle handle =
            CropHandle.values[random.nextInt(CropHandle.values.length)];
        const double minSize = 0.05;
        final CropRect result = start.resize(
          handle,
          random.nextDouble() * 2.0 - 1.0,
          random.nextDouble() * 2.0 - 1.0,
          minSize: minSize,
        );
        _expectValid(result);
        expect(result.width, greaterThanOrEqualTo(minSize - 1e-9));
        expect(result.height, greaterThanOrEqualTo(minSize - 1e-9));
        _expectAnchors(result, start, handle, fixedRatio: false);
      }
    });
  });
  group('CropRect.resize with aspect ratio', () {
    const CropRect base = CropRect(
      left: 0.2,
      top: 0.2,
      width: 0.4,
      height: 0.4,
    );
    test('corners grow, shrink, clamp, and respect minSize', () {
      final CropRect grown = base.resize(
        CropHandle.topLeft,
        -0.1,
        -0.1,
        aspectRatio: CropAspectRatio.square,
      );
      _expectRectClose(
        grown,
        const CropRect(left: 0.1, top: 0.1, width: 0.5, height: 0.5),
      );
      _expectValid(grown);
      const CropRect rect = CropRect(
        left: 0.2,
        top: 0.2,
        width: 0.4,
        height: 0.3,
      );
      final CropRect xOnly = rect.resize(
        CropHandle.bottomRight,
        -0.05,
        0,
        aspectRatio: CropAspectRatio.ratio4x3,
      );
      expect(xOnly.width, closeTo(0.35, 1e-9));
      expect(xOnly.height, closeTo(0.35 * 3 / 4, 1e-9));
      _expectValid(xOnly);
      final CropRect clamped = base.resize(
        CropHandle.topLeft,
        -0.1,
        -0.1,
        aspectRatio: CropAspectRatio.ratio16x9,
      );
      _expectRectClose(
        clamped,
        const CropRect(left: 0.0, top: 0.2625, width: 0.6, height: 0.3375),
      );
      _expectValid(clamped);
      for (final CropHandle handle in <CropHandle>[
        CropHandle.topLeft,
        CropHandle.topRight,
        CropHandle.bottomRight,
        CropHandle.bottomLeft,
      ]) {
        final CropRect shrunk = base.resize(
          handle,
          _movesLeft(handle) ? 5 : -5,
          _movesTop(handle) ? 5 : -5,
          aspectRatio: CropAspectRatio.square,
          minSize: 0.1,
        );
        _expectValid(shrunk);
        expect(shrunk.width, closeTo(0.1, _eps));
        expect(shrunk.height, closeTo(0.1, _eps));
        _expectAnchors(shrunk, base, handle, fixedRatio: true);
      }
    });
    test('edge handles keep opposite edge, center, and minSize', () {
      final cases = <(CropHandle, double, double, CropAspectRatio)>[
        (CropHandle.right, 0.1, 0, CropAspectRatio.square),
        (CropHandle.left, -0.1, 0, CropAspectRatio.square),
        (CropHandle.bottom, 0, 0.1, CropAspectRatio.square),
        (CropHandle.top, 0, -0.1, CropAspectRatio.square),
        (CropHandle.right, 0.05, 0, CropAspectRatio.ratio16x9),
        (CropHandle.top, -0.05, 0.05, CropAspectRatio.ratio9x16),
      ];
      for (final (handle, dx, dy, ratio) in cases) {
        final CropRect result = base.resize(handle, dx, dy, aspectRatio: ratio);
        _expectValid(result);
        expect(result.width / result.height, closeTo(ratio.value!, 1e-9));
        _expectAnchors(result, base, handle, fixedRatio: true);
      }
      final CropRect wide = base.resize(
        CropHandle.right,
        -5,
        0,
        aspectRatio: CropAspectRatio.ratio16x9,
        minSize: 0.1,
      );
      expect(wide.height, closeTo(0.1, _eps));
      expect(wide.width, closeTo(0.1 * 16 / 9, _eps));
      final CropRect tall = base.resize(
        CropHandle.right,
        -5,
        0,
        aspectRatio: CropAspectRatio.ratio9x16,
        minSize: 0.1,
      );
      expect(tall.width, closeTo(0.1, _eps));
    });
    test('randomized ratio resize keeps invariants, ratio, and anchors', () {
      final math.Random random = math.Random(7);
      for (var i = 0; i < 400; i++) {
        final double width = 0.2 + random.nextDouble() * 0.6;
        final double height = 0.2 + random.nextDouble() * 0.6;
        final CropRect start = CropRect(
          left: random.nextDouble() * (1.0 - width),
          top: random.nextDouble() * (1.0 - height),
          width: width,
          height: height,
        );
        final CropHandle handle =
            CropHandle.values[random.nextInt(CropHandle.values.length)];
        final CropAspectRatio ratio =
            _presetRatios[random.nextInt(_presetRatios.length)];
        const double minSize = 0.04;
        final CropRect result = start.resize(
          handle,
          random.nextDouble() * 2.0 - 1.0,
          random.nextDouble() * 2.0 - 1.0,
          aspectRatio: ratio,
          minSize: minSize,
        );
        _expectValid(result);
        expect(result.width / result.height, closeTo(ratio.value!, 1e-9));
        expect(result.width, greaterThanOrEqualTo(minSize - 1e-9));
        expect(result.height, greaterThanOrEqualTo(minSize - 1e-9));
        _expectAnchors(result, start, handle, fixedRatio: true);
      }
    });
  });
  group('CropRect.withAspectRatio', () {
    test('free returns the same rect and fixed ratios keep center', () {
      const CropRect rect = CropRect(
        left: 0.1,
        top: 0.1,
        width: 0.2,
        height: 0.7,
      );
      expect(rect.withAspectRatio(CropAspectRatio.free), same(rect));
      final CropRect square = const CropRect(
        left: 0.1,
        top: 0.2,
        width: 0.8,
        height: 0.4,
      ).withAspectRatio(CropAspectRatio.square);
      _expectRectClose(
        square,
        const CropRect(left: 0.3, top: 0.2, width: 0.4, height: 0.4),
      );
      expect(square.left + square.width / 2, closeTo(0.5, _eps));
      final CropRect wide = const CropRect(
        left: 0.1,
        top: 0.1,
        width: 0.4,
        height: 0.6,
      ).withAspectRatio(CropAspectRatio.ratio16x9);
      expect(wide.width, closeTo(0.4, _eps));
      expect(wide.height, closeTo(0.4 * 9 / 16, _eps));
    });
    test('full rect presets stay centered and in bounds', () {
      for (final CropAspectRatio ratio in _presetRatios) {
        final CropRect fitted = CropRect.full.withAspectRatio(ratio);
        _expectValid(fitted);
        expect(fitted.width / fitted.height, closeTo(ratio.value!, 1e-9));
        expect(fitted.left + fitted.width / 2, closeTo(0.5, _eps));
        expect(fitted.top + fitted.height / 2, closeTo(0.5, _eps));
      }
      _expectRectClose(
        CropRect.full.withAspectRatio(CropAspectRatio.ratio16x9),
        const CropRect(left: 0.0, top: 0.21875, width: 1.0, height: 0.5625),
      );
    });
    test('extreme ratios stay valid', () {
      final CropAspectRatio wide = CropAspectRatio(CropAspectRatio.maxValue, 1);
      final CropRect tiny = const CropRect(
        left: 0.25,
        top: 0.25,
        width: 1e-6,
        height: 1e-6,
      ).withAspectRatio(wide);
      _expectValid(tiny);
      expect(tiny.width / tiny.height, closeTo(wide.value!, 1e-3));
    });
  });
}
