// 画像添付時に EXIF / XMP / IPTC / コメント等のメタデータをロスレスで除去する純 Dart モジュール。
//
// 回転情報（EXIF Orientation の 2..8）だけは最小限の EXIF として残し、
// 色再現用の ICC プロファイルやアニメーション用チャンクは保持する。
// TIFF は IFD をホワイトリストで再構成し、SVG は package:xml で XML を解析して
// メタデータ要素・属性・コメントを除去する（埋め込み Data URI も再帰処理）。
// Widgets / Material / dart:io には依存しない。

import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:xml/xml.dart';
import 'package:xml/xml_events.dart';

part 'bytes.dart';
part 'exif.dart';
part 'heic.dart';
part 'jpeg.dart';
part 'png.dart';
part 'svg.dart';
part 'tiff.dart';
part 'webp.dart';

/// メタデータ除去の結果。
class SanitizeResult {
  const SanitizeResult(this.bytes, {required this.failed});

  /// 除去後のバイト列（失敗時は元のバイト列）。
  final Uint8List bytes;

  /// 対応画像の解析または isolate 実行に失敗し、メタデータを除去できなかった場合 `true`。
  final bool failed;
}

/// 同期版のメタデータ除去。対応外のデータはそのまま返す。
///
/// JPEG / PNG / WebP / TIFF / SVG の解析に失敗した場合は元のバイト列を返し、
/// [SanitizeResult.failed] を `true` にする。
SanitizeResult stripImageMetadataKeepingOrientationWithResult(
  Uint8List bytes,
) => _stripImageMetadataWithDepth(bytes, 0);

SanitizeResult _stripImageMetadataWithDepth(Uint8List bytes, int depth) {
  try {
    if (_hasPrefix(bytes, _jpegMagic)) {
      return SanitizeResult(_sanitizeJpeg(bytes), failed: false);
    }
    if (_hasPrefix(bytes, _pngMagic)) {
      return SanitizeResult(_sanitizePng(bytes), failed: false);
    }
    if (_isWebp(bytes)) {
      return SanitizeResult(_sanitizeWebp(bytes), failed: false);
    }
    if (_isTiff(bytes)) {
      return SanitizeResult(_sanitizeTiff(bytes), failed: false);
    }
    if (_isSvg(bytes)) {
      if (depth > _maxSvgEmbeddedDepth) {
        throw const FormatException('SVG recursion depth exceeded');
      }
      return SanitizeResult(_sanitizeSvg(bytes, depth), failed: false);
    }
    return SanitizeResult(bytes, failed: false);
  } on Object {
    return SanitizeResult(bytes, failed: true);
  }
}

/// 同期版のメタデータ除去。対応外・破損データは元のバイト列をそのまま返す。
Uint8List stripImageMetadataKeepingOrientation(Uint8List bytes) =>
    stripImageMetadataKeepingOrientationWithResult(bytes).bytes;

/// 別 isolate でメタデータ除去を実行し、失敗情報付きで返す非同期ラッパー。
Future<SanitizeResult> sanitizeImageMetadataWithResult(Uint8List bytes) async {
  if (!_isSupportedImage(bytes)) {
    return SanitizeResult(bytes, failed: false);
  }
  try {
    return await Isolate.run(
      () => stripImageMetadataKeepingOrientationWithResult(bytes),
    );
  } on Object {
    return SanitizeResult(bytes, failed: true);
  }
}

/// 別 isolate でメタデータ除去を実行する非同期ラッパー。
Future<Uint8List> sanitizeImageMetadata(Uint8List bytes) async =>
    (await sanitizeImageMetadataWithResult(bytes)).bytes;

bool _isSupportedImage(Uint8List bytes) =>
    _hasPrefix(bytes, _jpegMagic) ||
    _hasPrefix(bytes, _pngMagic) ||
    _isWebp(bytes) ||
    _isTiff(bytes) ||
    _isSvg(bytes);
