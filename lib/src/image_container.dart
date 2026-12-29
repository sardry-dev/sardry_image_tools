// JPEG / PNG / WebP 静止画のコンテナ検査・デコード・正立化・縮小を共有する
// 内部ヘルパー。

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import 'binary_utils.dart';

/// 静止画コンテナの種類。
enum StillImageKind { jpeg, png, webp }

/// マジックバイトから静止画コンテナの種類を判定する。
StillImageKind? detectStillImageKind(Uint8List bytes) {
  if (isJpegBytes(bytes)) return StillImageKind.jpeg;
  if (isPngBytes(bytes)) return StillImageKind.png;
  if (isWebpBytes(bytes)) return StillImageKind.webp;
  return null;
}

/// 1 パスで取得した静止画コンテナの基本検査結果。
class StillImageContainerStatus {
  const StillImageContainerStatus({
    required this.isComplete,
    required this.isAnimated,
    this.orientation,
  });

  final bool isComplete;
  final bool isAnimated;
  final int? orientation;
}

/// 静止画コンテナの完結性・アニメーション有無・Orientation を最小走査で取得する。
///
/// [includeOrientation] が `false` の場合、JPEG の EXIF パースを省略する。
StillImageContainerStatus inspectStillImageContainer(
  Uint8List bytes,
  StillImageKind kind, {
  bool includeOrientation = true,
}) {
  switch (kind) {
    case StillImageKind.jpeg:
      final complete = _isCompleteJpeg(bytes);
      final orientation = complete && includeOrientation
          ? readStillImageOrientation(bytes, kind)
          : null;
      return StillImageContainerStatus(
        isComplete: complete,
        isAnimated: false,
        orientation: orientation,
      );
    case StillImageKind.png:
      try {
        final info = inspectPngContainer(bytes);
        final o = info.orientation;
        return StillImageContainerStatus(
          isComplete: info.isComplete && info.isValid,
          isAnimated: info.isAnimated,
          orientation: o != null && o >= 1 && o <= 8 ? o : null,
        );
      } on Object {
        return const StillImageContainerStatus(
          isComplete: false,
          isAnimated: false,
        );
      }
    case StillImageKind.webp:
      final info = inspectWebpContainer(bytes);
      final o = info.orientation;
      return StillImageContainerStatus(
        isComplete: info.isComplete,
        isAnimated: info.isAnimated,
        orientation: o != null && o >= 1 && o <= 8 ? o : null,
      );
  }
}

/// コンテナが終端まで完結しているかを判定する。
bool isCompleteStillImage(Uint8List bytes, StillImageKind kind) =>
    switch (kind) {
      StillImageKind.jpeg => _isCompleteJpeg(bytes),
      StillImageKind.png => _isCompletePng(bytes),
      StillImageKind.webp => inspectWebpContainer(bytes).isComplete,
    };

bool _isCompleteJpeg(Uint8List bytes) {
  if (bytes.length < 4 || bytes[0] != 0xFF || bytes[1] != 0xD8) return false;
  var pos = 2;
  var sawSos = false;
  while (pos < bytes.length) {
    if (bytes[pos] != 0xFF) return false;
    while (pos < bytes.length && bytes[pos] == 0xFF) {
      pos++;
    }
    if (pos >= bytes.length) return false;
    final marker = bytes[pos++];
    if (marker == 0x00) return false;
    if (marker == 0xD9) return sawSos;
    if (marker == 0x01 || (marker >= 0xD0 && marker <= 0xD8)) {
      continue;
    }
    if (pos + 2 > bytes.length) return false;
    final segmentLength = readU16BE(bytes, pos);
    if (segmentLength < 2 || segmentLength > bytes.length - pos) {
      return false;
    }
    pos += segmentLength;
    if (marker != 0xDA) continue;

    // SOS 後のエントロピーコードデータを走査する。FF00 のスタッフィング、
    // FFD0..FFD7 のリスタートマーカー、連続する FF のフィルバイトを
    // スキップし、次のマーカーが見つかったら外側のマーカー解析へ戻す。
    sawSos = true;
    var i = pos;
    while (true) {
      if (i >= bytes.length) return false;
      if (bytes[i] != 0xFF) {
        i++;
        continue;
      }
      var j = i + 1;
      while (j < bytes.length && bytes[j] == 0xFF) {
        j++;
      }
      if (j >= bytes.length) return false;
      final next = bytes[j];
      if (next == 0x00 || (next >= 0xD0 && next <= 0xD7)) {
        i = j + 1;
        continue;
      }
      pos = i;
      break;
    }
  }
  return false;
}

bool _isCompletePng(Uint8List bytes) {
  try {
    final info = inspectPngContainer(bytes);
    return info.isComplete && info.isValid;
  } on Object {
    return false;
  }
}

/// APNG / アニメーション WebP などのアニメーション静止画コンテナか。
bool isAnimatedStillImage(Uint8List bytes, StillImageKind kind) =>
    switch (kind) {
      StillImageKind.jpeg => false,
      StillImageKind.png => _isAnimatedPng(bytes),
      StillImageKind.webp => inspectWebpContainer(bytes).isAnimated,
    };

bool _isAnimatedPng(Uint8List bytes) {
  try {
    return inspectPngContainer(bytes).isAnimated;
  } on Object {
    return false;
  }
}

/// コンテナの EXIF Orientation (1..8) を読み取る。不正値・失敗時は `null`。
int? readStillImageOrientation(Uint8List bytes, StillImageKind kind) {
  try {
    final orientation = switch (kind) {
      StillImageKind.jpeg => img.decodeJpgExif(bytes)?.imageIfd.orientation,
      StillImageKind.png => inspectPngContainer(bytes).orientation,
      StillImageKind.webp => inspectWebpContainer(bytes).orientation,
    };
    if (orientation == null || orientation < 1 || orientation > 8) return null;
    return orientation;
  } on Object {
    return null;
  }
}

/// ヘッダのみから画像寸法を取得する。
///
/// 既定ではデコーダ側のピクセル上限を無効化して読み取る。[maxPixels] を
/// 指定した場合、デコーダの画素上限超過エラーだけは呼び出し側で
/// tooLarge 判定できるようそのまま再送出する。
({int width, int height})? readStillImageDimensions(
  Uint8List bytes,
  StillImageKind kind, {
  int maxPixels = 0,
}) {
  try {
    final info = createStillImageDecoder(kind, maxPixels).startDecode(bytes);
    if (info == null) return null;
    final width = info.width;
    final height = info.height;
    if (width <= 0 || height <= 0) return null;
    return (width: width, height: height);
  } on Object catch (error) {
    if (maxPixels > 0 && isPixelLimitError(error)) rethrow;
    return null;
  }
}

/// デコーダの画素上限超過エラーかを判定する。
bool isPixelLimitError(Object error) =>
    RegExp(r'exceed.*maximum', caseSensitive: false).hasMatch(error.toString());

/// `width * height` が [maxPixels] を超えるかをオーバーフローせず判定する。
///
/// [maxPixels] が 0 以下なら上限は無効。
bool exceedsMaxPixels(int width, int height, int maxPixels) =>
    maxPixels > 0 && height > 0 && width > maxPixels ~/ height;

/// 呼び出し側の `maxPixels` を反映したデコーダを生成する。
///
/// `maxPixels <= 0` は上限無効として 0 を渡す。
img.Decoder createStillImageDecoder(StillImageKind kind, int maxPixels) {
  final limit = maxPixels > 0 ? maxPixels : 0;
  return switch (kind) {
    StillImageKind.jpeg => img.JpegDecoder(maxPixels: limit),
    StillImageKind.png => img.PngDecoder(maxPixels: limit),
    StillImageKind.webp => img.WebPDecoder()..maxPixels = limit,
  };
}

/// 指定形式のデコーダでデコードする。
img.Image? decodeStillImage(
  Uint8List bytes,
  StillImageKind kind, {
  int maxPixels = 0,
}) => createStillImageDecoder(kind, maxPixels).decode(bytes);

/// デコード済み画像をコンテナの Orientation に従って正立化する。
///
/// JPEG デコーダはデコード時に Orientation をピクセルへ反映済みなので
/// 二重に回転しない。PNG デコーダは eXIf を読まないためヘッダから取得して
/// 設定し、WebP はデコーダが設定した Orientation が無い場合にコンテナの
/// EXIF チャンクからフォールバックする。
img.Image orientDecodedImage(
  img.Image decoded,
  Uint8List bytes,
  StillImageKind kind,
) {
  if (kind == StillImageKind.png) {
    final orientation = readStillImageOrientation(bytes, kind);
    if (isRotationOrientation(orientation)) {
      decoded.exif.imageIfd.orientation = orientation;
    }
  } else if (kind == StillImageKind.webp) {
    if (decoded.exif.imageIfd.orientation == null) {
      final orientation = readStillImageOrientation(bytes, kind);
      if (isRotationOrientation(orientation)) {
        decoded.exif.imageIfd.orientation = orientation;
      }
    }
  }
  final decodedOrientation = decoded.exif.imageIfd.orientation;
  final needsBake =
      kind != StillImageKind.jpeg && isRotationOrientation(decodedOrientation);
  return needsBake ? img.bakeOrientation(decoded) : decoded;
}

/// 長辺が [maxDimension] を超える場合のみアスペクト比を維持して縮小する。
img.Image resizeToMaxDimension(img.Image image, int maxDimension) {
  final width = image.width;
  final height = image.height;
  if (width <= 0 || height <= 0) return image;
  if (math.max(width, height) <= maxDimension) return image;
  final int targetWidth;
  final int targetHeight;
  if (width >= height) {
    targetWidth = maxDimension;
    targetHeight = math.max(1, (height * maxDimension / width).round());
  } else {
    targetHeight = maxDimension;
    targetWidth = math.max(1, (width * maxDimension / height).round());
  }
  return img.copyResize(
    image,
    width: targetWidth,
    height: targetHeight,
    interpolation: img.Interpolation.average,
  );
}
