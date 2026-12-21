// 静止画（JPEG / PNG / WebP）の長辺を指定サイズ以下に自動リサイズする純 Dart モジュール。
//
// アニメーション画像（APNG / アニメーション WebP）、GIF、未変換 HEIC、
// 非画像データはデコードせずそのまま返す。

import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import 'warning_logger.dart';

/// リサイズ後の長辺の既定最大サイズ（ピクセル）。
const int kDefaultMaxImageDimension = 2048;

/// JPEG / WebP 再エンコード時の既定品質（1..100）。
const int kDefaultResizeJpegQuality = 85;

/// フルデコード前にスキップする既定の最大ピクセル数（OOM 防止）。
const int kDefaultMaxResizePixels = 100000000;

/// 画像リサイズの結果。
class ResizeResult {
  const ResizeResult(
    this.bytes, {
    required this.resized,
    this.width,
    this.height,
  });

  /// リサイズ後のバイト列（リサイズしない場合は元のバイト列）。
  final Uint8List bytes;

  /// 実際にリサイズ・再エンコードした場合 `true`。
  final bool resized;

  /// 正立後の表示幅（不明な場合は `null`）。
  ///
  /// EXIF Orientation 5..8 の画像では保存時の幅と高さが入れ替わった値になる。
  /// リサイズしなかった場合も取得できる範囲で正立後の寸法を返す。
  final int? width;

  /// 正立後の表示高さ（不明な場合は `null`）。
  ///
  /// EXIF Orientation 5..8 の画像では保存時の幅と高さが入れ替わった値になる。
  /// リサイズしなかった場合も取得できる範囲で正立後の寸法を返す。
  final int? height;
}

/// アップロード用画像前処理（リサイズ・WebP 変換）の結果。
class UploadImageResult {
  const UploadImageResult(
    this.bytes, {
    required this.resized,
    required this.convertedToWebp,
    this.width,
    this.height,
  });

  /// 処理後のバイト列（処理しない場合は元のバイト列）。
  final Uint8List bytes;

  /// 実際にリサイズした場合 `true`。
  final bool resized;

  /// JPEG / PNG を WebP に変換した場合 `true`。
  final bool convertedToWebp;

  /// 正立後の表示幅（不明な場合は `null`）。
  ///
  /// EXIF Orientation 5..8 の画像では保存時の幅と高さが入れ替わった値になる。
  /// `maxDimension == null && convertJpegAndPngToWebp == false` の即時返却時は
  /// `null` になる。
  final int? width;

  /// 正立後の表示高さ（不明な場合は `null`）。
  ///
  /// EXIF Orientation 5..8 の画像では保存時の幅と高さが入れ替わった値になる。
  /// `maxDimension == null && convertJpegAndPngToWebp == false` の即時返却時は
  /// `null` になる。
  final int? height;
}

enum _ImageKind { jpeg, png, webp }

class _PreparedImage {
  const _PreparedImage(
    this.bytes, {
    required this.resized,
    required this.convertedToWebp,
    this.width,
    this.height,
  });

  final Uint8List bytes;
  final bool resized;
  final bool convertedToWebp;
  final int? width;
  final int? height;

  ResizeResult toResizeResult() =>
      ResizeResult(bytes, resized: resized, width: width, height: height);

  UploadImageResult toUploadResult() => UploadImageResult(
    bytes,
    resized: resized,
    convertedToWebp: convertedToWebp,
    width: width,
    height: height,
  );
}

enum _InspectionStatus {
  unsupported,
  corrupt,
  missingDimensions,
  unchanged,
  maxPixelsExceeded,
  process,
}

class _ImageInspection {
  const _ImageInspection._({
    required this.status,
    this.kind,
    this.needsResize = false,
    this.needsWebpConvert = false,
    this.rawWidth,
    this.rawHeight,
    this.displayWidth,
    this.displayHeight,
  });

  factory _ImageInspection.unsupported() =>
      const _ImageInspection._(status: _InspectionStatus.unsupported);

  factory _ImageInspection.corrupt() =>
      const _ImageInspection._(status: _InspectionStatus.corrupt);

  factory _ImageInspection.missingDimensions() =>
      const _ImageInspection._(status: _InspectionStatus.missingDimensions);

  factory _ImageInspection.unchanged({
    required int width,
    required int height,
  }) => _ImageInspection._(
    status: _InspectionStatus.unchanged,
    displayWidth: width,
    displayHeight: height,
  );

  factory _ImageInspection.maxPixelsExceeded({
    required int width,
    required int height,
  }) => _ImageInspection._(
    status: _InspectionStatus.maxPixelsExceeded,
    rawWidth: width,
    rawHeight: height,
  );

  factory _ImageInspection.process({
    required _ImageKind kind,
    required bool needsResize,
    required bool needsWebpConvert,
  }) => _ImageInspection._(
    status: _InspectionStatus.process,
    kind: kind,
    needsResize: needsResize,
    needsWebpConvert: needsWebpConvert,
  );

  final _InspectionStatus status;
  final _ImageKind? kind;
  final bool needsResize;
  final bool needsWebpConvert;
  final int? rawWidth;
  final int? rawHeight;
  final int? displayWidth;
  final int? displayHeight;
}

class _PrepareWarnings {
  const _PrepareWarnings({
    required this.corrupt,
    required this.missingDimensions,
    required this.maxPixelsExceeded,
    required this.processingFailed,
    required this.analysisFailed,
  });

  final String corrupt;
  final String missingDimensions;
  final String Function(int width, int height, int maxPixels) maxPixelsExceeded;
  final String processingFailed;
  final String analysisFailed;
}

String _resizeMaxPixelsWarning(int width, int height, int maxPixels) =>
    '画像のピクセル数 (${width}x$height) が上限 $maxPixels を'
    '超えるためリサイズをスキップしました';

const _resizeWarnings = _PrepareWarnings(
  corrupt: '画像データが破損しているためリサイズをスキップしました',
  missingDimensions: '画像サイズを取得できないためリサイズをスキップしました',
  maxPixelsExceeded: _resizeMaxPixelsWarning,
  processingFailed: '画像のリサイズに失敗したため元の画像を返します',
  analysisFailed: '画像の解析に失敗したため元の画像を返します',
);

_PrepareWarnings _uploadWarningsFor({
  required bool resize,
  required bool convert,
}) {
  final operations = switch ((resize, convert)) {
    (true, true) => 'WebP 変換・リサイズ',
    (true, false) => 'リサイズ',
    (false, true) => 'WebP 変換',
    (false, false) => '画像処理',
  };
  final leadingSpace = convert ? ' ' : '';
  return _PrepareWarnings(
    corrupt: '画像データが破損しているため$leadingSpace$operationsをスキップしました',
    missingDimensions: '画像サイズを取得できないため$leadingSpace$operationsをスキップしました',
    maxPixelsExceeded: (width, height, maxPixels) =>
        '画像のピクセル数 (${width}x$height) が上限 $maxPixels を'
        '超えるため$leadingSpace$operationsをスキップしました',
    processingFailed: '画像の$leadingSpace$operationsに失敗したため元の画像を返します',
    analysisFailed: '画像の解析に失敗したため元の画像を返します',
  );
}

/// 同期版の自動リサイズ。
///
/// 長辺が [maxDimension] を超える JPEG / PNG / WebP のみアスペクト比を維持して
/// 縮小し、入力形式を維持して再エンコードする。EXIF Orientation はピクセルへ
/// 反映して正立化し、[ResizeResult.width] / [ResizeResult.height] は正立後の
/// 表示寸法を返す（リサイズしない場合も Orientation 5..8 では幅と高さを
/// 入れ替える）。
///
/// 再エンコード時は EXIF / GPS / XMP / IPTC / コメントに加え、PNG の
/// tEXt / iTXt などのテキストメタデータや WebP の EXIF / XMP チャンクも
/// 引き継がない。ICC プロファイルは保持する。
///
/// [quality] は 1..100 に clamp される。`maxDimension <= 0` または
/// `maxPixels <= 0` の場合は [ArgumentError] を投げる。
///
/// 対象外・アニメーション・破損データ・サイズ取得不能・リサイズ不要な場合は
/// 元のバイト列を返す。同期版はこれらを黙ってフォールバックする。
/// `maxPixels` 超過はリサイズが必要な場合のみ判定し、超過時は元のバイト列を
/// `resized: false` で返す。
ResizeResult resizeImageIfExceedsSync(
  Uint8List bytes, {
  int maxDimension = kDefaultMaxImageDimension,
  int quality = kDefaultResizeJpegQuality,
  int maxPixels = kDefaultMaxResizePixels,
}) {
  _validateMaxDimension(maxDimension);
  _validateMaxPixels(maxPixels);
  return _prepareImageSyncCore(
    bytes,
    maxDimension: maxDimension,
    convertJpegAndPngToWebp: false,
    quality: quality,
    maxPixels: maxPixels,
  ).toResizeResult();
}

/// 別 isolate でリサイズを実行する非同期版。
///
/// 対象外・アニメーション・リサイズ不要な場合は isolate を起動せず即座に返す。
/// [ResizeResult.width] / [ResizeResult.height] は正立後の表示寸法を返す。
///
/// [quality] は 1..100 に clamp される。`maxDimension <= 0` または
/// `maxPixels <= 0` の場合は [ArgumentError] を投げる。
///
/// 破損データ・サイズ取得不能・リサイズが必要な場合の `maxPixels` 超過・
/// リサイズ失敗・前処理の想定外例外では元のバイト列を `resized: false` で
/// 返し、[onWarning] に通知する。リサイズ不要な小画像は `maxPixels` の判定より
/// 先にそのまま返すため警告しない。
Future<ResizeResult> resizeImageIfExceeds(
  Uint8List bytes, {
  int maxDimension = kDefaultMaxImageDimension,
  int quality = kDefaultResizeJpegQuality,
  int maxPixels = kDefaultMaxResizePixels,
  ImageToolsWarningLogger? onWarning,
}) async {
  _validateMaxDimension(maxDimension);
  _validateMaxPixels(maxPixels);
  return (await _prepareImageAsyncCore(
    bytes,
    maxDimension: maxDimension,
    convertJpegAndPngToWebp: false,
    quality: quality,
    maxPixels: maxPixels,
    warnings: _resizeWarnings,
    onWarning: onWarning,
  )).toResizeResult();
}

/// 同期版のアップロード用画像前処理。
///
/// 静止画の JPEG / PNG / WebP を 1 パスで正立化・メタデータ除去・縮小し、
/// 必要に応じて JPEG / PNG を WebP に変換する。[convertJpegAndPngToWebp] が
/// `true` の場合、JPEG は非可逆 WebP、PNG は可逆（透過保持）WebP に変換する。
/// サイズ逆転ガードはなく、対象形式なら常に WebP を出力する。
///
/// [maxDimension] が `null` の場合は縮小しない。[maxDimension] が `null` かつ
/// [convertJpegAndPngToWebp] が `false` の場合は何もせず即座に元のバイト列を
/// 返す。[maxDimension] が非 `null` で 0 以下、または [maxPixels] が 0 以下の
/// 場合は [ArgumentError] を投げる。
///
/// 正立化・メタデータ除去・縮小・WebP 変換は処理対象になった場合にのみ
/// 実行される。変換不要・リサイズ不要で元のバイト列を返す場合は元のメタデータ
/// が残る（ただし [UploadImageResult.width] / [UploadImageResult.height] は
/// 正立後の表示寸法を返す）。[maxDimension] が `null` かつ
/// [convertJpegAndPngToWebp] が `false` の即時返却時は幅・高さを取得せず
/// `width` / `height` は `null` になる。
///
/// 対象外・アニメーション・破損データ・サイズ取得不能・`maxPixels` 超過・
/// 変換不要な場合は元のバイト列を返す。同期版は警告しない。
UploadImageResult prepareImageForUploadSync(
  Uint8List bytes, {
  int? maxDimension = kDefaultMaxImageDimension,
  bool convertJpegAndPngToWebp = false,
  int quality = kDefaultResizeJpegQuality,
  int maxPixels = kDefaultMaxResizePixels,
}) {
  _validateOptionalMaxDimension(maxDimension);
  _validateMaxPixels(maxPixels);
  if (maxDimension == null && !convertJpegAndPngToWebp) {
    return UploadImageResult(bytes, resized: false, convertedToWebp: false);
  }
  return _prepareImageSyncCore(
    bytes,
    maxDimension: maxDimension,
    convertJpegAndPngToWebp: convertJpegAndPngToWebp,
    quality: quality,
    maxPixels: maxPixels,
  ).toUploadResult();
}

/// 別 isolate でアップロード用画像前処理を実行する非同期版。
///
/// 引数検証と [prepareImageForUploadSync] と同じ判定はメイン isolate で行い、
/// フルデコード・変換が必要な場合のみ isolate を起動する。破損データ・サイズ
/// 取得不能・`maxPixels` 超過・変換失敗・前処理の想定外例外時は元のバイト列を
/// 返し、[onWarning] に通知する。警告文言は指定したリサイズ・WebP 変換の
/// 有無に応じた内容になる。
///
/// 正立化・メタデータ除去・縮小・WebP 変換は処理対象になった場合にのみ
/// 実行され、変換不要・リサイズ不要で元のバイト列を返す場合は元のメタデータが
/// 残る（`width` / `height` は正立後の表示寸法を返す）。
/// [maxDimension] が `null` かつ [convertJpegAndPngToWebp] が `false` の
/// 即時返却時は `width` / `height` は `null` になる。
Future<UploadImageResult> prepareImageForUpload(
  Uint8List bytes, {
  int? maxDimension = kDefaultMaxImageDimension,
  bool convertJpegAndPngToWebp = false,
  int quality = kDefaultResizeJpegQuality,
  int maxPixels = kDefaultMaxResizePixels,
  ImageToolsWarningLogger? onWarning,
}) async {
  _validateOptionalMaxDimension(maxDimension);
  _validateMaxPixels(maxPixels);
  if (maxDimension == null && !convertJpegAndPngToWebp) {
    return UploadImageResult(bytes, resized: false, convertedToWebp: false);
  }
  return (await _prepareImageAsyncCore(
    bytes,
    maxDimension: maxDimension,
    convertJpegAndPngToWebp: convertJpegAndPngToWebp,
    quality: quality,
    maxPixels: maxPixels,
    warnings: _uploadWarningsFor(
      resize: maxDimension != null,
      convert: convertJpegAndPngToWebp,
    ),
    onWarning: onWarning,
  )).toUploadResult();
}

void _validateOptionalMaxDimension(int? maxDimension) {
  if (maxDimension != null) _validateMaxDimension(maxDimension);
}

void _validateMaxDimension(int maxDimension) {
  if (maxDimension <= 0) {
    throw ArgumentError.value(
      maxDimension,
      'maxDimension',
      'must be greater than 0',
    );
  }
}

void _validateMaxPixels(int maxPixels) {
  if (maxPixels <= 0) {
    throw ArgumentError.value(maxPixels, 'maxPixels', 'must be greater than 0');
  }
}

_ImageInspection _inspectImage(
  Uint8List bytes, {
  required int? maxDimension,
  required bool convertJpegAndPngToWebp,
  required int maxPixels,
}) {
  final kind = _detectKind(bytes);
  if (kind == null) return _ImageInspection.unsupported();
  if (!_isComplete(bytes, kind)) return _ImageInspection.corrupt();
  if (_isAnimated(bytes, kind)) return _ImageInspection.unsupported();

  final dims = _readDimensions(bytes, kind);
  if (dims == null) return _ImageInspection.missingDimensions();

  final orientation = _readOrientation(bytes, kind);
  final swap = orientation != null && orientation >= 5 && orientation <= 8;
  final displayWidth = swap ? dims.height : dims.width;
  final displayHeight = swap ? dims.width : dims.height;

  final needsResize =
      maxDimension != null &&
      math.max(displayWidth, displayHeight) > maxDimension;
  final needsWebpConvert =
      convertJpegAndPngToWebp &&
      (kind == _ImageKind.jpeg || kind == _ImageKind.png);
  if (!needsResize && !needsWebpConvert) {
    return _ImageInspection.unchanged(
      width: displayWidth,
      height: displayHeight,
    );
  }
  if (_exceedsMaxPixels(dims.width, dims.height, maxPixels)) {
    return _ImageInspection.maxPixelsExceeded(
      width: dims.width,
      height: dims.height,
    );
  }
  return _ImageInspection.process(
    kind: kind,
    needsResize: needsResize,
    needsWebpConvert: needsWebpConvert,
  );
}

_PreparedImage _prepareImageSyncCore(
  Uint8List bytes, {
  required int? maxDimension,
  required bool convertJpegAndPngToWebp,
  required int quality,
  required int maxPixels,
}) {
  try {
    final inspection = _inspectImage(
      bytes,
      maxDimension: maxDimension,
      convertJpegAndPngToWebp: convertJpegAndPngToWebp,
      maxPixels: maxPixels,
    );
    switch (inspection.status) {
      case _InspectionStatus.unsupported:
      case _InspectionStatus.corrupt:
      case _InspectionStatus.missingDimensions:
      case _InspectionStatus.maxPixelsExceeded:
        return _PreparedImage(bytes, resized: false, convertedToWebp: false);
      case _InspectionStatus.unchanged:
        return _PreparedImage(
          bytes,
          resized: false,
          convertedToWebp: false,
          width: inspection.displayWidth,
          height: inspection.displayHeight,
        );
      case _InspectionStatus.process:
        try {
          return _processImage(
            bytes,
            kind: inspection.kind!,
            maxDimension: maxDimension,
            needsResize: inspection.needsResize,
            needsWebpConvert: inspection.needsWebpConvert,
            quality: quality,
            maxPixels: maxPixels,
          );
        } on Object {
          return _PreparedImage(bytes, resized: false, convertedToWebp: false);
        }
    }
  } on Object {
    return _PreparedImage(bytes, resized: false, convertedToWebp: false);
  }
}

Future<_PreparedImage> _prepareImageAsyncCore(
  Uint8List bytes, {
  required int? maxDimension,
  required bool convertJpegAndPngToWebp,
  required int quality,
  required int maxPixels,
  required _PrepareWarnings warnings,
  required ImageToolsWarningLogger? onWarning,
}) async {
  try {
    final inspection = _inspectImage(
      bytes,
      maxDimension: maxDimension,
      convertJpegAndPngToWebp: convertJpegAndPngToWebp,
      maxPixels: maxPixels,
    );
    switch (inspection.status) {
      case _InspectionStatus.unsupported:
        return _PreparedImage(bytes, resized: false, convertedToWebp: false);
      case _InspectionStatus.corrupt:
        onWarning?.call(warnings.corrupt);
        return _PreparedImage(bytes, resized: false, convertedToWebp: false);
      case _InspectionStatus.missingDimensions:
        onWarning?.call(warnings.missingDimensions);
        return _PreparedImage(bytes, resized: false, convertedToWebp: false);
      case _InspectionStatus.maxPixelsExceeded:
        onWarning?.call(
          warnings.maxPixelsExceeded(
            inspection.rawWidth!,
            inspection.rawHeight!,
            maxPixels,
          ),
        );
        return _PreparedImage(bytes, resized: false, convertedToWebp: false);
      case _InspectionStatus.unchanged:
        return _PreparedImage(
          bytes,
          resized: false,
          convertedToWebp: false,
          width: inspection.displayWidth,
          height: inspection.displayHeight,
        );
      case _InspectionStatus.process:
        try {
          return await Isolate.run(
            () => _processImage(
              bytes,
              kind: inspection.kind!,
              maxDimension: maxDimension,
              needsResize: inspection.needsResize,
              needsWebpConvert: inspection.needsWebpConvert,
              quality: quality,
              maxPixels: maxPixels,
            ),
          );
        } on Object catch (error, stackTrace) {
          onWarning?.call(warnings.processingFailed, error, stackTrace);
          return _PreparedImage(bytes, resized: false, convertedToWebp: false);
        }
    }
  } on Object catch (error, stackTrace) {
    onWarning?.call(warnings.analysisFailed, error, stackTrace);
    return _PreparedImage(bytes, resized: false, convertedToWebp: false);
  }
}

_ImageKind? _detectKind(Uint8List bytes) {
  if (bytes.isEmpty) return null;
  if (_hasPrefix(bytes, const [0xFF, 0xD8, 0xFF])) return _ImageKind.jpeg;
  if (_hasPrefix(bytes, const [
    0x89,
    0x50,
    0x4E,
    0x47,
    0x0D,
    0x0A,
    0x1A,
    0x0A,
  ])) {
    return _ImageKind.png;
  }
  if (bytes.length >= 12 &&
      bytes[0] == 0x52 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x46 &&
      bytes[8] == 0x57 &&
      bytes[9] == 0x45 &&
      bytes[10] == 0x42 &&
      bytes[11] == 0x50) {
    return _ImageKind.webp;
  }
  return null;
}

bool _hasPrefix(Uint8List bytes, List<int> prefix) {
  if (bytes.length < prefix.length) return false;
  for (var i = 0; i < prefix.length; i++) {
    if (bytes[i] != prefix[i]) return false;
  }
  return true;
}

bool _isComplete(Uint8List bytes, _ImageKind kind) => switch (kind) {
  _ImageKind.jpeg => _isCompleteJpeg(bytes),
  _ImageKind.png => _isCompletePng(bytes),
  _ImageKind.webp => _isCompleteWebp(bytes),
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
    final segmentLength = _readU16BE(bytes, pos);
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
  var pos = 8;
  while (pos + 12 <= bytes.length) {
    final length = _readU32BE(bytes, pos);
    if (length > bytes.length - pos - 12) return false;
    final type = _ascii(bytes, pos + 4, pos + 8);
    if (type == 'IEND') return true;
    pos += 12 + length;
  }
  return false;
}

bool _isCompleteWebp(Uint8List bytes) {
  if (bytes.length < 12) return false;
  final riffSize = _readU32LE(bytes, 4);
  if (riffSize < 4 || riffSize > bytes.length - 8) return false;
  final end = 8 + riffSize;
  var pos = 12;
  while (pos < end) {
    if (pos + 8 > end) return false;
    final fourcc = _ascii(bytes, pos, pos + 4);
    if (fourcc == null) return false;
    final size = _readU32LE(bytes, pos + 4);
    final next = pos + 8 + size + (size & 1);
    if (size > end - pos - 8 || next > end) return false;
    pos = next;
  }
  return pos == end;
}

bool _isAnimated(Uint8List bytes, _ImageKind kind) => switch (kind) {
  _ImageKind.png => _isAnimatedPng(bytes),
  _ImageKind.webp => _isAnimatedWebp(bytes),
  _ImageKind.jpeg => false,
};

bool _isAnimatedPng(Uint8List bytes) {
  var pos = 8;
  while (pos + 12 <= bytes.length) {
    final length = _readU32BE(bytes, pos);
    if (length > bytes.length - pos - 12) return false;
    final type = _ascii(bytes, pos + 4, pos + 8);
    if (type == 'acTL') return true;
    if (type == 'IEND') return false;
    pos += 12 + length;
  }
  return false;
}

bool _isAnimatedWebp(Uint8List bytes) {
  if (bytes.length < 12) return false;
  final riffSize = _readU32LE(bytes, 4);
  final end = riffSize <= bytes.length - 8 ? 8 + riffSize : bytes.length;
  var pos = 12;
  while (pos + 8 <= end) {
    final fourcc = _ascii(bytes, pos, pos + 4);
    if (fourcc == null) return false;
    final size = _readU32LE(bytes, pos + 4);
    final dataStart = pos + 8;
    if (size > end - dataStart) return false;
    if (fourcc == 'ANIM') return true;
    if (fourcc == 'VP8X' && size >= 1 && (bytes[dataStart] & 0x02) != 0) {
      return true;
    }
    final next = dataStart + size + (size & 1);
    if (next <= pos) return false;
    pos = next;
  }
  return false;
}

bool _exceedsMaxPixels(int width, int height, int maxPixels) =>
    height > 0 && width > maxPixels ~/ height;

({int width, int height})? _readDimensions(Uint8List bytes, _ImageKind kind) {
  try {
    // ヘッダ読取時はデコーダ側のピクセル上限を無効化し、呼び出し側の
    // maxPixels 判定より先にデフォルト上限で失敗しないようにする。
    final img.DecodeInfo? info = switch (kind) {
      _ImageKind.jpeg => img.JpegDecoder(maxPixels: 0).startDecode(bytes),
      _ImageKind.png => img.PngDecoder(maxPixels: 0).startDecode(bytes),
      _ImageKind.webp => (img.WebPDecoder()..maxPixels = 0).startDecode(bytes),
    };
    if (info == null) return null;
    final width = info.width;
    final height = info.height;
    if (width <= 0 || height <= 0) return null;
    return (width: width, height: height);
  } on Object {
    return null;
  }
}

img.Image? _decodeImage(Uint8List bytes, _ImageKind kind, int maxPixels) {
  switch (kind) {
    case _ImageKind.jpeg:
      return img.JpegDecoder(maxPixels: maxPixels).decode(bytes);
    case _ImageKind.png:
      return img.PngDecoder(maxPixels: maxPixels).decode(bytes);
    case _ImageKind.webp:
      return (img.WebPDecoder()..maxPixels = maxPixels).decode(bytes);
  }
}

int? _readOrientation(Uint8List bytes, _ImageKind kind) {
  try {
    final orientation = switch (kind) {
      _ImageKind.jpeg => _readJpegOrientation(bytes),
      _ImageKind.png => _readPngOrientation(bytes),
      _ImageKind.webp => _readWebpOrientation(bytes),
    };
    if (orientation == null || orientation < 1 || orientation > 8) return null;
    return orientation;
  } on Object {
    return null;
  }
}

int? _readJpegOrientation(Uint8List bytes) {
  final exif = img.decodeJpgExif(bytes);
  return exif?.imageIfd.orientation;
}

int? _readPngOrientation(Uint8List bytes) {
  if (bytes.length < 8) return null;
  var pos = 8;
  int? orientation;
  while (pos + 12 <= bytes.length) {
    final length = _readU32BE(bytes, pos);
    if (length > bytes.length - pos - 12) return orientation;
    final type = _ascii(bytes, pos + 4, pos + 8);
    final dataStart = pos + 8;
    final dataEnd = dataStart + length;
    if (type == 'eXIf') {
      final payload = Uint8List.sublistView(bytes, dataStart, dataEnd);
      final found = _readOrientationFromExifPayload(payload);
      if (found != null) orientation ??= found;
    }
    pos = dataEnd + 4;
    if (type == 'IEND') break;
  }
  return orientation;
}

int? _readWebpOrientation(Uint8List bytes) {
  if (bytes.length < 12) return null;
  final riffSize = _readU32LE(bytes, 4);
  if (riffSize < 4 || riffSize > bytes.length - 8) return null;
  final end = 8 + riffSize;
  var pos = 12;
  int? orientation;
  while (pos + 8 <= end) {
    final fourcc = _ascii(bytes, pos, pos + 4);
    if (fourcc == null) return orientation;
    final size = _readU32LE(bytes, pos + 4);
    final dataStart = pos + 8;
    if (size > end - dataStart) return orientation;
    final dataEnd = dataStart + size;
    if (fourcc == 'EXIF') {
      final payload = Uint8List.sublistView(bytes, dataStart, dataEnd);
      final found = _readOrientationFromExifPayload(payload);
      if (found != null) orientation ??= found;
    }
    final next = dataEnd + (size & 1);
    if (next <= pos) return orientation;
    pos = next;
  }
  return orientation;
}

const _exifPrefix = [0x45, 0x78, 0x69, 0x66, 0x00, 0x00];

int? _readOrientationFromExifPayload(Uint8List payload) {
  if (_hasPrefix(payload, _exifPrefix)) {
    if (payload.length <= _exifPrefix.length) return null;
    return _readOrientationFromTiff(
      Uint8List.sublistView(payload, _exifPrefix.length),
    );
  }
  return _readOrientationFromTiff(payload);
}

/// TIFF ヘッダから IFD0 の Orientation タグを境界チェック付きで読み取る。
int? _readOrientationFromTiff(Uint8List data) {
  if (data.length < 8) return null;
  final bool bigEndian;
  if (data[0] == 0x4D && data[1] == 0x4D) {
    bigEndian = true;
  } else if (data[0] == 0x49 && data[1] == 0x49) {
    bigEndian = false;
  } else {
    return null;
  }
  int u16(int o) => bigEndian ? _readU16BE(data, o) : _readU16LE(data, o);
  int u32(int o) => bigEndian ? _readU32BE(data, o) : _readU32LE(data, o);

  if (u16(2) != 42) return null;
  final ifdOffset = u32(4);
  if (ifdOffset > data.length - 2) return null;
  final count = u16(ifdOffset);
  var entryOffset = ifdOffset + 2;
  for (var i = 0; i < count; i++) {
    if (entryOffset + 12 > data.length) return null;
    final tag = u16(entryOffset);
    if (tag == 0x0112) {
      final type = u16(entryOffset + 2);
      final valueCount = u32(entryOffset + 4);
      if (type != 3 || valueCount < 1) return null;
      return u16(entryOffset + 8);
    }
    entryOffset += 12;
  }
  return null;
}

img.Image _orientDecodedImage(
  img.Image decoded,
  Uint8List bytes,
  _ImageKind kind,
) {
  // JPEG デコーダはデコード時に Orientation をピクセルへ反映済みなので
  // 二重に回転しない。PNG デコーダは eXIf を読まないためヘッダから取得して
  // 設定し、WebP はデコーダが設定した Orientation を利用する。
  if (kind == _ImageKind.png) {
    final orientation = _readOrientation(bytes, kind);
    if (orientation != null && orientation >= 2 && orientation <= 8) {
      decoded.exif.imageIfd.orientation = orientation;
    }
  } else if (kind == _ImageKind.webp) {
    if (decoded.exif.imageIfd.orientation == null) {
      final orientation = _readOrientation(bytes, kind);
      if (orientation != null && orientation >= 2 && orientation <= 8) {
        decoded.exif.imageIfd.orientation = orientation;
      }
    }
  }
  final decodedOrientation = decoded.exif.imageIfd.orientation;
  final needsBake =
      kind != _ImageKind.jpeg &&
      decodedOrientation != null &&
      decodedOrientation >= 2 &&
      decodedOrientation <= 8;
  return needsBake ? img.bakeOrientation(decoded) : decoded;
}

_PreparedImage _processImage(
  Uint8List bytes, {
  required _ImageKind kind,
  required int? maxDimension,
  required bool needsResize,
  required bool needsWebpConvert,
  required int quality,
  required int maxPixels,
}) {
  final decoded = _decodeImage(bytes, kind, maxPixels);
  if (decoded == null) {
    throw StateError('画像をデコードできませんでした');
  }

  final oriented = _orientDecodedImage(decoded, bytes, kind);
  final width = oriented.width;
  final height = oriented.height;
  if (width <= 0 || height <= 0) {
    throw StateError('画像のサイズが不正です');
  }
  final shouldResize =
      needsResize &&
      maxDimension != null &&
      math.max(width, height) > maxDimension;
  if (!shouldResize && !needsWebpConvert) {
    return _PreparedImage(
      bytes,
      resized: false,
      convertedToWebp: false,
      width: width,
      height: height,
    );
  }

  // 再エンコード時に元の EXIF / GPS / PNG テキストなどのメタデータを
  // 持ち越さない。
  oriented.exif = img.ExifData();
  oriented.textData = null;

  img.Image target = oriented;
  if (shouldResize) {
    final dimension = maxDimension;
    final int targetWidth;
    final int targetHeight;
    if (width >= height) {
      targetWidth = dimension;
      targetHeight = math.max(1, (height * dimension / width).round());
    } else {
      targetHeight = dimension;
      targetWidth = math.max(1, (width * dimension / height).round());
    }
    target = img.copyResize(
      oriented,
      width: targetWidth,
      height: targetHeight,
      interpolation: img.Interpolation.average,
    );
    target.exif = img.ExifData();
    target.textData = null;
  }

  final clampedQuality = quality.clamp(1, 100);
  final Uint8List encoded;
  if (needsWebpConvert && kind == _ImageKind.jpeg) {
    encoded = img.encodeWebP(target, lossless: false, quality: clampedQuality);
  } else if (needsWebpConvert && kind == _ImageKind.png) {
    encoded = img.encodeWebP(target, lossless: true);
  } else {
    switch (kind) {
      case _ImageKind.jpeg:
        encoded = img.encodeJpg(target, quality: clampedQuality);
      case _ImageKind.png:
        encoded = img.encodePng(target);
      case _ImageKind.webp:
        encoded = img.encodeWebP(
          target,
          lossless: false,
          quality: clampedQuality,
        );
    }
  }
  return _PreparedImage(
    encoded,
    resized: shouldResize,
    convertedToWebp: needsWebpConvert,
    width: target.width,
    height: target.height,
  );
}

int _readU16BE(Uint8List b, int o) => (b[o] << 8) | b[o + 1];

int _readU16LE(Uint8List b, int o) => b[o] | (b[o + 1] << 8);

int _readU32BE(Uint8List b, int o) =>
    ((b[o] << 24) | (b[o + 1] << 16) | (b[o + 2] << 8) | b[o + 3]) & 0xFFFFFFFF;

int _readU32LE(Uint8List b, int o) =>
    (b[o] | (b[o + 1] << 8) | (b[o + 2] << 16) | (b[o + 3] << 24)) & 0xFFFFFFFF;

String? _ascii(Uint8List bytes, int start, int end) {
  if (start < 0 || end > bytes.length || start > end) return null;
  final codes = <int>[];
  for (var i = start; i < end; i++) {
    final value = bytes[i];
    if (value < 0x20 || value > 0x7E) return null;
    codes.add(value);
  }
  return String.fromCharCodes(codes);
}
