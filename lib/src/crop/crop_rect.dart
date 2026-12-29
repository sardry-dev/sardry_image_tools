import 'dart:math' as math;

/// The eight interactive handles of a crop selection.
enum CropHandle {
  topLeft,
  top,
  topRight,
  right,
  bottomRight,
  bottom,
  bottomLeft,
  left,
}

/// An aspect ratio constraint for a crop selection.
///
/// The ratio value is `width / height`. [CropRect.withAspectRatio] and
/// [CropRect.resize] interpret it in normalized (0..1) selection coordinates,
/// i.e. `CropRect.width / CropRect.height`. [ImageCropController] converts
/// pixel-space ratios (for example a 1:1 output pixel crop) into normalized
/// space using the image dimensions before calling into [CropRect].
/// [free] means unconstrained.
class CropAspectRatio {
  const CropAspectRatio._(this._width, this._height);

  /// Smallest accepted ratio value (`width / height`).
  static const double minValue = 1e-6;

  /// Largest accepted ratio value (`width / height`).
  static const double maxValue = 1e6;

  /// Creates a custom aspect ratio from a positive, finite [width] and
  /// [height].
  ///
  /// Throws [ArgumentError] when the resulting ratio is not finite or falls
  /// outside [minValue]..[maxValue].
  factory CropAspectRatio(double width, double height) {
    if (!width.isFinite || !height.isFinite || width <= 0 || height <= 0) {
      throw ArgumentError(
        'Aspect ratio width and height must be positive and finite '
        '(got $width x $height).',
      );
    }
    final double ratio = width / height;
    if (!ratio.isFinite || ratio < minValue || ratio > maxValue) {
      throw ArgumentError(
        'Aspect ratio $width x $height is outside the supported range '
        '($minValue..$maxValue).',
      );
    }
    return CropAspectRatio._(width, height);
  }

  /// No aspect ratio constraint.
  static const CropAspectRatio free = CropAspectRatio._(null, null);

  /// 1:1.
  static const CropAspectRatio square = CropAspectRatio._(1, 1);

  /// 4:3.
  static const CropAspectRatio ratio4x3 = CropAspectRatio._(4, 3);

  /// 16:9.
  static const CropAspectRatio ratio16x9 = CropAspectRatio._(16, 9);

  /// 3:4.
  static const CropAspectRatio ratio3x4 = CropAspectRatio._(3, 4);

  /// 9:16.
  static const CropAspectRatio ratio9x16 = CropAspectRatio._(9, 16);

  final double? _width;
  final double? _height;

  /// Whether this ratio leaves the selection unconstrained.
  bool get isFree => _width == null;

  /// The ratio as `width / height`, or `null` when [isFree].
  double? get value => isFree ? null : _width! / _height!;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! CropAspectRatio) return false;
    return value == other.value;
  }

  @override
  int get hashCode => value.hashCode;

  @override
  String toString() =>
      isFree ? 'CropAspectRatio.free' : 'CropAspectRatio($_width:$_height)';
}

/// An immutable crop rectangle in whole-image pixel coordinates.
class PixelCropRect {
  const PixelCropRect(this.left, this.top, this.width, this.height);

  final int left;
  final int top;
  final int width;
  final int height;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is PixelCropRect &&
        other.left == left &&
        other.top == top &&
        other.width == width &&
        other.height == height;
  }

  @override
  int get hashCode => Object.hash(left, top, width, height);

  @override
  String toString() =>
      'PixelCropRect(left: $left, top: $top, width: $width, height: $height)';
}

/// An immutable, normalized crop rectangle.
///
/// [left], [top], [width] and [height] are fractions of the image size in the
/// range 0..1. Invariants:
///
/// * `0 <= left`, `0 <= top`, `width > 0`, `height > 0`
/// * `left + width <= 1`, `top + height <= 1`
///
/// All mutating operations return a new, valid instance and clamp their result
/// to these invariants.
class CropRect {
  const CropRect({
    required this.left,
    required this.top,
    required this.width,
    required this.height,
  }) : assert(left >= 0 && left <= 1, 'left must be within 0..1'),
       assert(top >= 0 && top <= 1, 'top must be within 0..1'),
       assert(width > 0 && width <= 1, 'width must be within (0, 1]'),
       assert(height > 0 && height <= 1, 'height must be within (0, 1]'),
       assert(left + width <= 1, 'left + width must be <= 1'),
       assert(top + height <= 1, 'top + height must be <= 1');

  /// The whole image: `(0, 0, 1, 1)`.
  static const CropRect full = CropRect(left: 0, top: 0, width: 1, height: 1);

  /// Fallback floor for dimensions that would otherwise become non-positive.
  static const double _minDimension = 1e-9;

  final double left;
  final double top;
  final double width;
  final double height;

  /// The right edge (`left + width`).
  double get right => left + width;

  /// The bottom edge (`top + height`).
  double get bottom => top + height;

  /// Converts this normalized rect to whole-image pixel coordinates.
  ///
  /// The left/top origin and the width/height are rounded independently, then
  /// clamped to the image bounds. The result always has a width and height of
  /// at least 1 pixel, and [CropRect.full] maps to `(0, 0, W, H)`.
  ///
  /// Throws [ArgumentError] when the image dimensions are not positive.
  PixelCropRect toPixelRect(int imageWidth, int imageHeight) {
    if (imageWidth <= 0) {
      throw ArgumentError.value(imageWidth, 'imageWidth', 'must be positive');
    }
    if (imageHeight <= 0) {
      throw ArgumentError.value(imageHeight, 'imageHeight', 'must be positive');
    }

    final int pixelWidth = _clamp(
      width * imageWidth,
      1.0,
      imageWidth.toDouble(),
    ).round().clamp(1, imageWidth);
    final int pixelHeight = _clamp(
      height * imageHeight,
      1.0,
      imageHeight.toDouble(),
    ).round().clamp(1, imageHeight);
    final int pixelLeft = (left * imageWidth).round().clamp(
      0,
      imageWidth - pixelWidth,
    );
    final int pixelTop = (top * imageHeight).round().clamp(
      0,
      imageHeight - pixelHeight,
    );

    return PixelCropRect(pixelLeft, pixelTop, pixelWidth, pixelHeight);
  }

  /// Translates the rect by the normalized deltas [dx] and [dy].
  ///
  /// The size is preserved and the rect is clamped so it stays inside 0..1.
  /// Non-finite deltas are treated as zero.
  CropRect moveBy(double dx, double dy) {
    final double ddx = dx.isFinite ? dx : 0.0;
    final double ddy = dy.isFinite ? dy : 0.0;
    return _normalize(
      left: _clamp(left + ddx, 0.0, 1.0 - width),
      top: _clamp(top + ddy, 0.0, 1.0 - height),
      width: width,
      height: height,
    );
  }

  /// Resizes the rect by dragging [handle] by the normalized deltas [dx] and
  /// [dy].
  ///
  /// The opposite side or corner stays fixed. When [aspectRatio] is fixed, the
  /// ratio is preserved: corners keep the opposite corner fixed, while edge
  /// handles keep the opposite edge and the perpendicular center fixed.
  ///
  /// [minSize] is the minimum normalized width and height, clamped to
  /// `(0, 1]`. The result is always within 0..1 with positive dimensions.
  CropRect resize(
    CropHandle handle,
    double dx,
    double dy, {
    CropAspectRatio? aspectRatio,
    double minSize = 0.02,
  }) {
    final double ddx = dx.isFinite ? dx : 0.0;
    final double ddy = dy.isFinite ? dy : 0.0;
    if (ddx == 0.0 && ddy == 0.0) return this;
    final double rawMin = minSize.isFinite ? minSize : 0.02;
    final double minDim = _clamp(rawMin, _minDimension, 1.0);
    final double? ratio = aspectRatio == null || aspectRatio.isFree
        ? null
        : aspectRatio.value;
    if (ratio == null || !ratio.isFinite || ratio <= 0) {
      return _resizeFree(handle, ddx, ddy, minDim);
    }
    return _resizeWithRatio(handle, ddx, ddy, ratio, minDim);
  }

  /// Returns a rect with the given aspect [ratio].
  ///
  /// If [ratio] is [CropAspectRatio.free], returns this rect unchanged.
  /// Otherwise the center is preserved and as much of the current selection as
  /// possible is kept: if the current selection is wider than [ratio], its
  /// height is kept and the width becomes `height * ratio`; otherwise its
  /// width is kept and the height becomes `width / ratio`. The result is
  /// shrunk if needed to fit inside 0..1 and shifted to stay within bounds
  /// while keeping the center when possible.
  CropRect withAspectRatio(CropAspectRatio ratio) {
    final double? target = ratio.value;
    if (target == null || !target.isFinite || target <= 0) return this;

    final double centerX = left + width / 2.0;
    final double centerY = top + height / 2.0;
    double newWidth;
    double newHeight;
    if (width / height > target) {
      newHeight = height;
      newWidth = height * target;
    } else {
      newWidth = width;
      newHeight = width / target;
    }

    // Keep dimensions above the internal floor so the ratio survives extreme
    // (but accepted) ratio values.
    final double smallest = math.min(newWidth, newHeight);
    if (smallest > 0.0 && smallest < _minDimension) {
      final double scale = _minDimension / smallest;
      newWidth *= scale;
      newHeight *= scale;
    }

    // Shrink to fit inside the unit square while preserving the ratio.
    if (newWidth > 1.0) {
      newHeight = newHeight / newWidth;
      newWidth = 1.0;
    }
    if (newHeight > 1.0) {
      newWidth = newWidth / newHeight;
      newHeight = 1.0;
    }
    if (newWidth > 1.0) newWidth = 1.0;
    if (newHeight > 1.0) newHeight = 1.0;

    return _normalize(
      left: centerX - newWidth / 2.0,
      top: centerY - newHeight / 2.0,
      width: newWidth,
      height: newHeight,
    );
  }

  /// Returns a copy of this rect clamped to the 0..1 unit square.
  ///
  /// Valid rects are returned unchanged (equal to this instance).
  CropRect clampToUnit() {
    if (_isValid) return this;
    return _normalize(left: left, top: top, width: width, height: height);
  }

  /// Returns a copy with the given fields replaced, clamped to stay valid.
  CropRect copyWith({
    double? left,
    double? top,
    double? width,
    double? height,
  }) {
    return _normalize(
      left: left ?? this.left,
      top: top ?? this.top,
      width: width ?? this.width,
      height: height ?? this.height,
    );
  }

  bool get _isValid =>
      left.isFinite &&
      top.isFinite &&
      width.isFinite &&
      height.isFinite &&
      left >= 0.0 &&
      top >= 0.0 &&
      width > 0.0 &&
      height > 0.0 &&
      left + width <= 1.0 &&
      top + height <= 1.0;

  /// Builds a rect that is guaranteed to satisfy all invariants.
  static CropRect _normalize({
    required double left,
    required double top,
    required double width,
    required double height,
  }) {
    var l = left.isFinite ? left : 0.0;
    var t = top.isFinite ? top : 0.0;
    var w = width.isFinite && width > 0.0 ? width : _minDimension;
    var h = height.isFinite && height > 0.0 ? height : _minDimension;

    if (w > 1.0) w = 1.0;
    if (h > 1.0) h = 1.0;

    l = _clamp(l, 0.0, 1.0 - w);
    t = _clamp(t, 0.0, 1.0 - h);

    if (l + w > 1.0) {
      w = 1.0 - l;
      if (w <= 0.0) {
        l = 0.0;
        w = 1.0;
      }
    }
    if (t + h > 1.0) {
      h = 1.0 - t;
      if (h <= 0.0) {
        t = 0.0;
        h = 1.0;
      }
    }

    return CropRect(left: l, top: t, width: w, height: h);
  }

  static double _clamp(double value, double min, double max) {
    if (max < min) return min;
    return value.clamp(min, max).toDouble();
  }

  CropRect _resizeFree(CropHandle handle, double dx, double dy, double minDim) {
    final double rightEdge = left + width;
    final double bottomEdge = top + height;
    // Left/top handles are bounded by the fixed opposite edge; right/bottom
    // handles are bounded by the available space toward the unit-square edge.
    final double maxLeft = math.max(0.0, rightEdge - minDim);
    final double maxTop = math.max(0.0, bottomEdge - minDim);
    final double minRight = math.min(1.0, left + minDim);
    final double minBottom = math.min(1.0, top + minDim);

    var newLeft = left;
    var newTop = top;
    var newRight = rightEdge;
    var newBottom = bottomEdge;

    switch (handle) {
      case CropHandle.topLeft:
        newLeft = _clamp(left + dx, 0.0, maxLeft);
        newTop = _clamp(top + dy, 0.0, maxTop);
      case CropHandle.top:
        newTop = _clamp(top + dy, 0.0, maxTop);
      case CropHandle.topRight:
        newRight = _clamp(rightEdge + dx, minRight, 1.0);
        newTop = _clamp(top + dy, 0.0, maxTop);
      case CropHandle.right:
        newRight = _clamp(rightEdge + dx, minRight, 1.0);
      case CropHandle.bottomRight:
        newRight = _clamp(rightEdge + dx, minRight, 1.0);
        newBottom = _clamp(bottomEdge + dy, minBottom, 1.0);
      case CropHandle.bottom:
        newBottom = _clamp(bottomEdge + dy, minBottom, 1.0);
      case CropHandle.bottomLeft:
        newLeft = _clamp(left + dx, 0.0, maxLeft);
        newBottom = _clamp(bottomEdge + dy, minBottom, 1.0);
      case CropHandle.left:
        newLeft = _clamp(left + dx, 0.0, maxLeft);
    }

    return _normalize(
      left: newLeft,
      top: newTop,
      width: newRight - newLeft,
      height: newBottom - newTop,
    );
  }

  CropRect _resizeWithRatio(
    CropHandle handle,
    double dx,
    double dy,
    double ratio,
    double minDim,
  ) {
    switch (handle) {
      case CropHandle.topLeft:
      case CropHandle.topRight:
      case CropHandle.bottomRight:
      case CropHandle.bottomLeft:
        return _resizeCornerWithRatio(handle, dx, dy, ratio, minDim);
      case CropHandle.top:
      case CropHandle.bottom:
        return _resizeVerticalEdgeWithRatio(handle, dy, ratio, minDim);
      case CropHandle.left:
      case CropHandle.right:
        return _resizeHorizontalEdgeWithRatio(handle, dx, ratio, minDim);
    }
  }

  CropRect _resizeCornerWithRatio(
    CropHandle handle,
    double dx,
    double dy,
    double ratio,
    double minDim,
  ) {
    final bool movesLeft =
        handle == CropHandle.topLeft || handle == CropHandle.bottomLeft;
    final bool movesTop =
        handle == CropHandle.topLeft || handle == CropHandle.topRight;
    final double rightEdge = left + width;
    final double bottomEdge = top + height;
    final double anchorX = movesLeft ? rightEdge : left;
    final double anchorY = movesTop ? bottomEdge : top;
    final double movingX = movesLeft ? left : rightEdge;
    final double movingY = movesTop ? top : bottomEdge;

    final double rawWidth = movesLeft
        ? anchorX - (movingX + dx)
        : (movingX + dx) - anchorX;
    final double rawHeight = movesTop
        ? anchorY - (movingY + dy)
        : (movingY + dy) - anchorY;
    final double widthFromX = math.max(0.0, rawWidth);
    final double widthFromY = math.max(0.0, rawHeight) * ratio;
    // When both axes drag inward, follow the smaller extent so a single-axis
    // inward drag shrinks the rect; when either axis drags outward, follow the
    // larger extent so growth uses the dragged axis. The tolerance treats
    // floating-point rounding on the fixed edge as "not outward".
    const double inwardTolerance = 1e-12;
    double newWidth =
        (widthFromX <= width + inwardTolerance &&
            widthFromY <= width + inwardTolerance)
        ? math.min(widthFromX, widthFromY)
        : math.max(widthFromX, widthFromY);

    final double maxWidthByX = movesLeft ? anchorX : 1.0 - anchorX;
    final double maxHeightByY = movesTop ? anchorY : 1.0 - anchorY;
    final double maxWidth = math.min(maxWidthByX, maxHeightByY * ratio);
    if (!maxWidth.isFinite || maxWidth <= 0.0) return this;

    final double requiredMinWidth = math.max(minDim, minDim * ratio);
    final double lowerWidth = math.min(requiredMinWidth, maxWidth);
    newWidth = _clamp(newWidth, lowerWidth, maxWidth);
    double newHeight = newWidth / ratio;

    // Guard against floating point overshoot beyond the vertical bound.
    if (newHeight > maxHeightByY) {
      newHeight = maxHeightByY;
      newWidth = newHeight * ratio;
    }

    return _normalize(
      left: movesLeft ? anchorX - newWidth : anchorX,
      top: movesTop ? anchorY - newHeight : anchorY,
      width: newWidth,
      height: newHeight,
    );
  }

  CropRect _resizeVerticalEdgeWithRatio(
    CropHandle handle,
    double dy,
    double ratio,
    double minDim,
  ) {
    final bool movesTop = handle == CropHandle.top;
    final double topEdge = top;
    final double bottomEdge = top + height;
    final double anchorY = movesTop ? bottomEdge : topEdge;
    final double movingY = movesTop ? topEdge : bottomEdge;
    final double centerX = left + width / 2.0;

    final double rawHeight = movesTop
        ? anchorY - (movingY + dy)
        : (movingY + dy) - anchorY;
    double newHeight = math.max(0.0, rawHeight);

    final double maxHeightByY = movesTop ? anchorY : 1.0 - anchorY;
    final double maxHalfWidth = math.min(centerX, 1.0 - centerX);
    final double maxHeightByX = (2.0 * maxHalfWidth) / ratio;
    final double maxHeight = math.min(maxHeightByY, maxHeightByX);
    if (!maxHeight.isFinite || maxHeight <= 0.0) return this;

    final double requiredMinHeight = math.max(minDim, minDim / ratio);
    final double lowerHeight = math.min(requiredMinHeight, maxHeight);
    newHeight = _clamp(newHeight, lowerHeight, maxHeight);
    double newWidth = newHeight * ratio;

    // Guard against floating point overshoot beyond the horizontal bounds.
    final double maxWidth = 2.0 * maxHalfWidth;
    if (newWidth > maxWidth) {
      newWidth = maxWidth;
      newHeight = newWidth / ratio;
    }

    return _normalize(
      left: centerX - newWidth / 2.0,
      top: movesTop ? anchorY - newHeight : anchorY,
      width: newWidth,
      height: newHeight,
    );
  }

  CropRect _resizeHorizontalEdgeWithRatio(
    CropHandle handle,
    double dx,
    double ratio,
    double minDim,
  ) {
    final bool movesLeft = handle == CropHandle.left;
    final double leftEdge = left;
    final double rightEdge = left + width;
    final double anchorX = movesLeft ? rightEdge : leftEdge;
    final double movingX = movesLeft ? leftEdge : rightEdge;
    final double centerY = top + height / 2.0;

    final double rawWidth = movesLeft
        ? anchorX - (movingX + dx)
        : (movingX + dx) - anchorX;
    double newWidth = math.max(0.0, rawWidth);

    final double maxWidthByX = movesLeft ? anchorX : 1.0 - anchorX;
    final double maxHalfHeight = math.min(centerY, 1.0 - centerY);
    final double maxWidthByY = 2.0 * maxHalfHeight * ratio;
    final double maxWidth = math.min(maxWidthByX, maxWidthByY);
    if (!maxWidth.isFinite || maxWidth <= 0.0) return this;

    final double requiredMinWidth = math.max(minDim, minDim * ratio);
    final double lowerWidth = math.min(requiredMinWidth, maxWidth);
    newWidth = _clamp(newWidth, lowerWidth, maxWidth);
    double newHeight = newWidth / ratio;

    // Guard against floating point overshoot beyond the vertical bounds.
    final double maxHeight = 2.0 * maxHalfHeight;
    if (newHeight > maxHeight) {
      newHeight = maxHeight;
      newWidth = newHeight * ratio;
    }

    return _normalize(
      left: movesLeft ? anchorX - newWidth : anchorX,
      top: centerY - newHeight / 2.0,
      width: newWidth,
      height: newHeight,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is CropRect &&
        other.left == left &&
        other.top == top &&
        other.width == width &&
        other.height == height;
  }

  @override
  int get hashCode => Object.hash(left, top, width, height);

  @override
  String toString() =>
      'CropRect(left: $left, top: $top, width: $width, height: $height)';
}
