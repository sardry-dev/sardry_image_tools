import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import '../binary_utils.dart';
import '../image_container.dart';
import 'crop_rect.dart';

enum ImageCropFormat { jpeg, png, webp }

enum ImageCropErrorCode {
  unsupportedFormat,
  decodeFailed,
  tooLarge,
  invalidRect,
  encodeFailed,
}

class ImageCropException implements Exception {
  const ImageCropException(this.code, this.message);
  final ImageCropErrorCode code;
  final String message;
  @override
  String toString() => 'ImageCropException(${code.name}): $message';
}

class ImageCropPreview {
  const ImageCropPreview({
    required this.previewBytes,
    required this.imageWidth,
    required this.imageHeight,
    required this.mimeType,
  });
  final Uint8List previewBytes;
  final int imageWidth;
  final int imageHeight;
  final String mimeType;
  @override
  String toString() =>
      'ImageCropPreview(imageWidth: $imageWidth, imageHeight: $imageHeight, '
      'mimeType: $mimeType, previewBytes: ${previewBytes.length} bytes)';
}

class CroppedImage {
  const CroppedImage({
    required this.bytes,
    required this.mimeType,
    required this.format,
    required this.width,
    required this.height,
    required this.isOriginal,
  });
  final Uint8List bytes;
  final String mimeType;
  final ImageCropFormat format;
  final int width;
  final int height;
  final bool isOriginal;
  @override
  String toString() =>
      'CroppedImage(format: ${format.name}, mimeType: $mimeType, '
      'width: $width, height: $height, isOriginal: $isOriginal, '
      'bytes: ${bytes.length} bytes)';
}

const int kDefaultMaxImagePixels = 100000000;

/// Default longest side of the preview image in pixels.
const int kDefaultMaxPreviewDimension = 2048;

/// Default quality (1..100) used for previews and JPEG/WebP output.
const int kDefaultJpegQuality = 85;
Never _fail(ImageCropErrorCode code, String message) =>
    throw ImageCropException(code, message);
String _mimeForKind(StillImageKind kind) => switch (kind) {
  StillImageKind.jpeg => 'image/jpeg',
  StillImageKind.png => 'image/png',
  StillImageKind.webp => 'image/webp',
};

ImageCropFormat _formatForKind(StillImageKind kind) => switch (kind) {
  StillImageKind.jpeg => ImageCropFormat.jpeg,
  StillImageKind.png => ImageCropFormat.png,
  StillImageKind.webp => ImageCropFormat.webp,
};

/// Returns whether [bytes] is a croppable still JPEG, PNG, or WebP image.
/// Animated WebP, APNG, and malformed containers are rejected.
bool isCroppableImage(Uint8List bytes) {
  final kind = detectStillImageKind(bytes);
  if (kind == null) return false;
  final status = inspectStillImageContainer(
    bytes,
    kind,
    includeOrientation: false,
  );
  return status.isComplete && !status.isAnimated;
}

/// Prepares an image for display in a crop editor.
///
/// Upright images within [maxDimension] are returned unchanged without
/// decoding or spawning an isolate; otherwise decode, orientation baking,
/// downscaling, metadata clearing, and input-format re-encoding run in an
/// isolate. [maxPixels] <= 0 disables the pixel limit.
Future<ImageCropPreview> prepareImageForCrop(
  Uint8List bytes, {
  int maxDimension = kDefaultMaxPreviewDimension,
  int quality = kDefaultJpegQuality,
  int maxPixels = kDefaultMaxImagePixels,
}) async {
  if (maxDimension < 1) {
    throw ArgumentError.value(maxDimension, 'maxDimension', 'must be >= 1');
  }
  final header = _probeStillImage(bytes, maxPixels);
  final needsRotation = isRotationOrientation(header.orientation);
  final needsResize = math.max(header.width, header.height) > maxDimension;
  if (!needsRotation && !needsResize) {
    return ImageCropPreview(
      previewBytes: bytes,
      imageWidth: header.width,
      imageHeight: header.height,
      mimeType: _mimeForKind(header.kind),
    );
  }
  return Isolate.run(
    () => _prepareImageForCropSlow(
      bytes,
      header.kind,
      maxDimension,
      quality,
      maxPixels,
    ),
  );
}

ImageCropPreview _prepareImageForCropSlow(
  Uint8List bytes,
  StillImageKind kind,
  int maxDimension,
  int quality,
  int maxPixels,
) {
  final oriented = _decodeForCrop(bytes, kind, maxPixels);
  final imageWidth = oriented.width;
  final imageHeight = oriented.height;
  final img.Image resized;
  try {
    resized = resizeToMaxDimension(oriented, maxDimension);
  } catch (error) {
    _fail(
      ImageCropErrorCode.decodeFailed,
      'Failed to resize image for preview: $error',
    );
  }
  resized.exif = img.ExifData();
  resized.textData = null;
  final previewBytes = _encodeImage(resized, kind, quality, 'preview image');
  return ImageCropPreview(
    previewBytes: previewBytes,
    imageWidth: imageWidth,
    imageHeight: imageHeight,
    mimeType: _mimeForKind(kind),
  );
}

/// Crops an image to [rect] in EXIF-oriented normalized coordinates.
///
/// A full-range selection returns the original bytes with `isOriginal: true`
/// when [returnOriginalIfFull] is true; otherwise it bakes orientation and
/// removes metadata. [maxPixels] <= 0 disables the pixel limit.
Future<CroppedImage> cropImageBytes(
  Uint8List bytes, {
  required CropRect rect,
  int quality = kDefaultJpegQuality,
  int maxPixels = kDefaultMaxImagePixels,
  bool returnOriginalIfFull = true,
}) async {
  _validateCropRect(rect);
  final header = _probeStillImage(bytes, maxPixels);
  final pixelRect = rect.toPixelRect(header.width, header.height);
  final isFull =
      pixelRect.left == 0 &&
      pixelRect.top == 0 &&
      pixelRect.width == header.width &&
      pixelRect.height == header.height;
  if (isFull && returnOriginalIfFull) {
    return CroppedImage(
      bytes: bytes,
      mimeType: _mimeForKind(header.kind),
      format: _formatForKind(header.kind),
      width: header.width,
      height: header.height,
      isOriginal: true,
    );
  }
  return Isolate.run(
    () => _cropImageBytesSlow(bytes, rect, header.kind, quality, maxPixels),
  );
}

CroppedImage _cropImageBytesSlow(
  Uint8List bytes,
  CropRect rect,
  StillImageKind kind,
  int quality,
  int maxPixels,
) {
  final oriented = _decodeForCrop(bytes, kind, maxPixels);
  final pixelRect = rect.toPixelRect(oriented.width, oriented.height);
  final img.Image cropped;
  try {
    cropped = img.copyCrop(
      oriented,
      x: pixelRect.left,
      y: pixelRect.top,
      width: pixelRect.width,
      height: pixelRect.height,
    );
  } catch (error) {
    _fail(ImageCropErrorCode.decodeFailed, 'Failed to crop image: $error');
  }
  cropped.exif = img.ExifData();
  cropped.textData = null;
  final outputBytes = _encodeImage(cropped, kind, quality, 'cropped image');
  return CroppedImage(
    bytes: outputBytes,
    mimeType: _mimeForKind(kind),
    format: _formatForKind(kind),
    width: cropped.width,
    height: cropped.height,
    isOriginal: false,
  );
}

/// Validates the input and probes its oriented dimensions once.
({StillImageKind kind, int width, int height, int? orientation})
_probeStillImage(Uint8List bytes, int maxPixels) {
  if (bytes.isEmpty) {
    _fail(ImageCropErrorCode.decodeFailed, 'Image data is empty.');
  }
  final kind = detectStillImageKind(bytes);
  if (kind == null) {
    _fail(
      ImageCropErrorCode.unsupportedFormat,
      'Image data is not a JPEG, PNG, or WebP image.',
    );
  }
  final status = inspectStillImageContainer(bytes, kind);
  if (status.isAnimated) {
    _fail(
      ImageCropErrorCode.unsupportedFormat,
      'Animated images are not supported.',
    );
  }
  if (!status.isComplete) {
    _fail(ImageCropErrorCode.decodeFailed, 'Failed to decode image data.');
  }
  ({int width, int height})? dims;
  try {
    dims = readStillImageDimensions(bytes, kind, maxPixels: maxPixels);
  } catch (error) {
    if (isPixelLimitError(error)) {
      _fail(
        ImageCropErrorCode.tooLarge,
        'Image exceeds the limit of $maxPixels pixels: $error',
      );
    }
    dims = null;
  }
  if (dims == null) {
    _fail(ImageCropErrorCode.decodeFailed, 'Failed to decode image data.');
  }
  if (exceedsMaxPixels(dims.width, dims.height, maxPixels)) {
    _fail(
      ImageCropErrorCode.tooLarge,
      'Image is ${dims.width}x${dims.height}, exceeding the limit of '
      '$maxPixels pixels.',
    );
  }
  final orientation = status.orientation;
  final swap = orientation != null && orientation >= 5 && orientation <= 8;
  return (
    kind: kind,
    width: swap ? dims.height : dims.width,
    height: swap ? dims.width : dims.height,
    orientation: orientation,
  );
}

img.Image _decodeForCrop(Uint8List bytes, StillImageKind kind, int maxPixels) {
  img.Image? decoded;
  try {
    decoded = decodeStillImage(bytes, kind, maxPixels: maxPixels);
  } catch (error) {
    if (maxPixels > 0 && isPixelLimitError(error)) {
      _fail(
        ImageCropErrorCode.tooLarge,
        'Image exceeds the limit of $maxPixels pixels: $error',
      );
    }
    _fail(ImageCropErrorCode.decodeFailed, 'Failed to decode image: $error');
  }
  if (decoded == null) {
    _fail(ImageCropErrorCode.decodeFailed, 'Failed to decode image data.');
  }
  if (exceedsMaxPixels(decoded.width, decoded.height, maxPixels)) {
    _fail(
      ImageCropErrorCode.tooLarge,
      'Image is ${decoded.width}x${decoded.height}, exceeding the limit of '
      '$maxPixels pixels.',
    );
  }
  try {
    return orientDecodedImage(decoded, bytes, kind);
  } catch (error) {
    _fail(
      ImageCropErrorCode.decodeFailed,
      'Failed to apply EXIF orientation: $error',
    );
  }
}

Uint8List _encodeImage(
  img.Image image,
  StillImageKind kind,
  int quality,
  String target,
) {
  final clampedQuality = quality.clamp(1, 100).toInt();
  try {
    return switch (kind) {
      StillImageKind.jpeg => img.encodeJpg(image, quality: clampedQuality),
      StillImageKind.png => img.encodePng(image),
      StillImageKind.webp => img.encodeWebP(
        image,
        lossless: false,
        quality: clampedQuality,
        method: 2,
      ),
    };
  } catch (error) {
    _fail(ImageCropErrorCode.encodeFailed, 'Failed to encode $target: $error');
  }
}

void _validateCropRect(CropRect rect) {
  const tolerance = 1e-9;
  final l = rect.left, t = rect.top, w = rect.width, h = rect.height;
  final valid =
      <double>[l, t, w, h].every((v) => v.isFinite) &&
      l >= 0 &&
      t >= 0 &&
      w > 0 &&
      h > 0 &&
      w <= 1 + tolerance &&
      h <= 1 + tolerance &&
      l + w <= 1 + tolerance &&
      t + h <= 1 + tolerance;
  if (!valid) {
    _fail(
      ImageCropErrorCode.invalidRect,
      'Crop rect must be finite, within 0..1, and have positive width and '
      'height.',
    );
  }
}
