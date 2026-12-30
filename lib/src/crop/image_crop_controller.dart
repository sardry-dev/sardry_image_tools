import 'package:flutter/foundation.dart';

import 'crop_rect.dart';

/// Holds the crop selection for the crop editor UI.
///
/// The controller knows the oriented image dimensions, the current [rect],
/// the active [aspectRatio], and the minimum selection [minSize]. It has no
/// widget or text dependencies.
///
/// [aspectRatio] is interpreted in output pixel space: [CropAspectRatio.square]
/// produces square output pixels even when the image is not square. The
/// controller converts it to normalized selection space using [imageWidth]
/// and [imageHeight] before calling [CropRect] geometry methods.
///
/// Throws [ArgumentError] when [imageWidth] or [imageHeight] is not positive.
class ImageCropController extends ChangeNotifier {
  ImageCropController({
    required this.imageWidth,
    required this.imageHeight,
    CropRect? initialRect,
    CropAspectRatio aspectRatio = CropAspectRatio.free,
    double minSize = 0.02,
  }) : _aspectRatio = aspectRatio,
       _minSize = _sanitizeMinSize(minSize) {
    if (imageWidth <= 0) {
      throw ArgumentError.value(imageWidth, 'imageWidth', 'must be positive');
    }
    if (imageHeight <= 0) {
      throw ArgumentError.value(imageHeight, 'imageHeight', 'must be positive');
    }
    final CropRect base = (initialRect ?? CropRect.full).clampToUnit();
    _rect = aspectRatio.isFree
        ? base
        : base.withAspectRatio(_normalizedRatioFor(aspectRatio));
  }

  /// Width of the oriented image in pixels.
  final int imageWidth;

  /// Height of the oriented image in pixels.
  final int imageHeight;

  CropRect _rect = CropRect.full;
  CropAspectRatio _aspectRatio;
  final double _minSize;

  /// The current normalized crop selection.
  CropRect get rect => _rect;

  /// The active aspect ratio constraint in output pixel space.
  CropAspectRatio get aspectRatio => _aspectRatio;

  /// The minimum normalized width and height used while resizing.
  double get minSize => _minSize;

  /// The current selection in whole-image pixel coordinates.
  PixelCropRect get pixelRect => _rect.toPixelRect(imageWidth, imageHeight);

  /// Output width of the current selection in pixels.
  int get outputWidth => pixelRect.width;

  /// Output height of the current selection in pixels.
  int get outputHeight => pixelRect.height;

  /// Whether the selection covers the whole image in pixel terms.
  bool get isFullSelection {
    final PixelCropRect pixels = pixelRect;
    return pixels.left == 0 &&
        pixels.top == 0 &&
        pixels.width == imageWidth &&
        pixels.height == imageHeight;
  }

  /// Updates the aspect ratio constraint.
  ///
  /// [ratio] is in output pixel space. Setting [CropAspectRatio.free] only
  /// updates [aspectRatio]. Setting a fixed ratio also applies
  /// [CropRect.withAspectRatio] (using the normalized ratio) to the current
  /// selection. Listeners are notified when the ratio or the rect changed.
  void setAspectRatio(CropAspectRatio ratio) {
    final CropRect next = ratio.isFree
        ? _rect
        : _rect.withAspectRatio(_normalizedRatioFor(ratio));
    final bool changed = ratio != _aspectRatio || next != _rect;
    _aspectRatio = ratio;
    _rect = next;
    if (changed) notifyListeners();
  }

  /// Resets the selection to the full image.
  ///
  /// When a fixed aspect ratio is active, the full selection is fitted to that
  /// ratio while keeping its center.
  void reset() {
    final CropRect next = _aspectRatio.isFree
        ? CropRect.full
        : CropRect.full.withAspectRatio(_normalizedRatioFor(_aspectRatio));
    if (next == _rect) return;
    _rect = next;
    notifyListeners();
  }

  /// Moves the selection by the normalized deltas [dx] and [dy].
  void moveBy(double dx, double dy) {
    final CropRect next = _rect.moveBy(dx, dy);
    if (next == _rect) return;
    _rect = next;
    notifyListeners();
  }

  /// Resizes the selection by dragging [handle] by the normalized deltas
  /// [dx] and [dy], using the active [aspectRatio] and [minSize].
  void resize(CropHandle handle, double dx, double dy) {
    final CropRect next = _rect.resize(
      handle,
      dx,
      dy,
      aspectRatio: _aspectRatio.isFree
          ? null
          : _normalizedRatioFor(_aspectRatio),
      minSize: _minSize,
    );
    if (next == _rect) return;
    _rect = next;
    notifyListeners();
  }

  CropAspectRatio _normalizedRatioFor(CropAspectRatio ratio) {
    final double? value = ratio.value;
    if (value == null) return CropAspectRatio.free;
    final double normalized = value * imageHeight / imageWidth;
    if (!normalized.isFinite || normalized <= 0) {
      return CropAspectRatio.free;
    }
    final double clamped = normalized
        .clamp(CropAspectRatio.minValue, CropAspectRatio.maxValue)
        .toDouble();
    return CropAspectRatio(clamped, 1);
  }

  static double _sanitizeMinSize(double minSize) {
    if (!minSize.isFinite) return 0.02;
    return minSize.clamp(0.0, 1.0).toDouble();
  }
}
