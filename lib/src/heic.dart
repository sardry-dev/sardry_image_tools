part of 'image_tools.dart';

// ---- HEIC 判定・ファイル名操作 ----

/// 先頭が HEIC / HEIF のコンテナ（ISO BMFF の ftyp ブランド）かどうかを判定する。
///
/// JPEG / PNG / WebP / GIF のマジックバイトは即座に `false` とする。
/// マジックバイトで判別できない場合のみ [fileName] の拡張子にフォールバックする。
bool isHeicBytes(Uint8List bytes, {String? fileName}) {
  if (_hasPrefix(bytes, _jpegMagic) ||
      _hasPrefix(bytes, _pngMagic) ||
      _hasPrefix(bytes, const [0x47, 0x49, 0x46, 0x38]) ||
      _isWebp(bytes)) {
    return false;
  }
  final ftypResult = _isHeicFtyp(bytes);
  if (ftypResult != null) return ftypResult;
  if (fileName == null) return false;
  final lower = fileName.toLowerCase();
  return _heicExtensions.any(lower.endsWith);
}

/// ファイル名の末尾の拡張子を `.jpg` に置き換える。拡張子が無ければ付与する。
///
/// パス区切り（`/` / `\`）より後ろのベース名先頭にある連続ドットは拡張子の
/// 区切りとみなさない（例: `.hidden` -> `.hidden.jpg`、`..hidden` ->
/// `..hidden.jpg`）。
String replaceExtensionWithJpg(String fileName) =>
    _replaceExtension(fileName, 'jpg');

/// ファイル名の末尾の拡張子を `.webp` に置き換える。拡張子が無ければ付与する。
///
/// パス区切り（`/` / `\`）より後ろのベース名先頭にある連続ドットは拡張子の
/// 区切りとみなさない（例: `.hidden` -> `.hidden.webp`、`..hidden` ->
/// `..hidden.webp`）。
String replaceExtensionWithWebp(String fileName) =>
    _replaceExtension(fileName, 'webp');

String _replaceExtension(String fileName, String extension) {
  final slash = fileName.lastIndexOf(RegExp(r'[/\\]'));
  final baseStart = slash + 1;
  var firstNonDot = baseStart;
  while (firstNonDot < fileName.length && fileName[firstNonDot] == '.') {
    firstNonDot++;
  }
  final dot = fileName.lastIndexOf('.');
  if (dot < firstNonDot) return '$fileName.$extension';
  return '${fileName.substring(0, dot)}.$extension';
}
