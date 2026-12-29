// 純 Dart / dart:typed_data のみで実装するバイナリ・コンテナ共通ヘルパー。
// package:image には依存しない。

import 'dart:typed_data';

/// JPEG のマジックバイト。
const List<int> jpegMagic = <int>[0xFF, 0xD8, 0xFF];

/// PNG のシグネチャ。
const List<int> pngMagic = <int>[
  0x89,
  0x50,
  0x4E,
  0x47,
  0x0D,
  0x0A,
  0x1A,
  0x0A,
];

int readU16BE(Uint8List b, int o) => (b[o] << 8) | b[o + 1];

int readU16LE(Uint8List b, int o) => b[o] | (b[o + 1] << 8);

int readU32BE(Uint8List b, int o) =>
    ((b[o] << 24) | (b[o + 1] << 16) | (b[o + 2] << 8) | b[o + 3]) & 0xFFFFFFFF;

int readU32LE(Uint8List b, int o) =>
    (b[o] | (b[o + 1] << 8) | (b[o + 2] << 16) | (b[o + 3] << 24)) & 0xFFFFFFFF;

void writeU16BE(Uint8List b, int o, int v) {
  b[o] = (v >> 8) & 0xFF;
  b[o + 1] = v & 0xFF;
}

void writeU16LE(Uint8List b, int o, int v) {
  b[o] = v & 0xFF;
  b[o + 1] = (v >> 8) & 0xFF;
}

void writeU32BE(Uint8List b, int o, int v) {
  b[o] = (v >> 24) & 0xFF;
  b[o + 1] = (v >> 16) & 0xFF;
  b[o + 2] = (v >> 8) & 0xFF;
  b[o + 3] = v & 0xFF;
}

void writeU32LE(Uint8List b, int o, int v) {
  b[o] = v & 0xFF;
  b[o + 1] = (v >> 8) & 0xFF;
  b[o + 2] = (v >> 16) & 0xFF;
  b[o + 3] = (v >> 24) & 0xFF;
}

String? readAscii(Uint8List bytes, int start, int end) {
  if (start < 0 || end > bytes.length || start > end) return null;
  final codes = <int>[];
  for (var i = start; i < end; i++) {
    final value = bytes[i];
    if (value < 0x20 || value > 0x7E) return null;
    codes.add(value);
  }
  return String.fromCharCodes(codes);
}

bool hasPrefix(Uint8List bytes, List<int> prefix) {
  if (bytes.length < prefix.length) return false;
  for (var i = 0; i < prefix.length; i++) {
    if (bytes[i] != prefix[i]) return false;
  }
  return true;
}

bool isJpegBytes(Uint8List bytes) => hasPrefix(bytes, jpegMagic);

bool isPngBytes(Uint8List bytes) => hasPrefix(bytes, pngMagic);

bool isWebpBytes(Uint8List bytes) =>
    bytes.length >= 12 &&
    bytes[0] == 0x52 &&
    bytes[1] == 0x49 &&
    bytes[2] == 0x46 &&
    bytes[3] == 0x46 &&
    bytes[8] == 0x57 &&
    bytes[9] == 0x45 &&
    bytes[10] == 0x42 &&
    bytes[11] == 0x50;

/// TIFF ヘッダから IFD0 の Orientation タグを安全に読み取る。
///
/// Big-Endian (`MM`) / Little-Endian (`II`) の両対応。境界外や不正値は `null`。
int? readOrientationFromTiff(Uint8List data) {
  if (data.length < 8) return null;
  final bool bigEndian;
  if (data[0] == 0x4D && data[1] == 0x4D) {
    bigEndian = true;
  } else if (data[0] == 0x49 && data[1] == 0x49) {
    bigEndian = false;
  } else {
    return null;
  }
  int u16(int o) => bigEndian ? readU16BE(data, o) : readU16LE(data, o);
  int u32(int o) => bigEndian ? readU32BE(data, o) : readU32LE(data, o);

  if (u16(2) != 42) return null;
  final ifdOffset = u32(4);
  if (ifdOffset + 2 > data.length) return null;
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

/// `Exif\0\0` プレフィックスの有無を許容して TIFF 部分から Orientation を読む。
int? readOrientationFromExifPayload(Uint8List payload) {
  const exifPrefix = <int>[0x45, 0x78, 0x69, 0x66, 0x00, 0x00];
  if (hasPrefix(payload, exifPrefix)) {
    if (payload.length <= exifPrefix.length) return null;
    return readOrientationFromTiff(
      Uint8List.sublistView(payload, exifPrefix.length),
    );
  }
  return readOrientationFromTiff(payload);
}

bool isRotationOrientation(int? orientation) =>
    orientation != null && orientation >= 2 && orientation <= 8;

/// 1 パスで取得した PNG コンテナの検査結果。
class PngContainerInfo {
  const PngContainerInfo({
    required this.isComplete,
    required this.isValid,
    required this.isAnimated,
    this.orientation,
  });

  /// IEND までチャンク長が整合しているか。
  final bool isComplete;

  /// 全チャンクのタイプが ASCII として妥当か。
  final bool isValid;

  /// IEND より前に `acTL` があるか。
  final bool isAnimated;

  /// 最初に見つかった有効な eXIf の Orientation。
  final int? orientation;
}

/// PNG コンテナを 1 周走査して完結性・アニメーション・Orientation を取得する。
///
/// 構造が途中で切れている・チャンク長が不正・IEND が無い場合は
/// [FormatException] を投げる。
PngContainerInfo inspectPngContainer(Uint8List bytes) {
  var pos = 8;
  int? orientation;
  var sawIend = false;
  var animated = false;
  var valid = true;
  while (pos < bytes.length) {
    if (pos + 12 > bytes.length) {
      throw const FormatException('truncated PNG chunk');
    }
    final length = readU32BE(bytes, pos);
    if (length > bytes.length - pos - 12) {
      throw const FormatException('invalid PNG chunk length');
    }
    final type = readAscii(bytes, pos + 4, pos + 8);
    if (type == null) valid = false;
    final dataStart = pos + 8;
    final dataEnd = dataStart + length;
    if (type == 'eXIf' && orientation == null) {
      orientation = readOrientationFromExifPayload(
        Uint8List.sublistView(bytes, dataStart, dataEnd),
      );
    } else if (type == 'acTL') {
      animated = true;
    }
    pos = dataEnd + 4; // CRC
    if (type == 'IEND') {
      sawIend = true;
      break;
    }
  }
  if (!sawIend) throw const FormatException('missing PNG IEND');
  return PngContainerInfo(
    isComplete: true,
    isValid: valid,
    isAnimated: animated,
    orientation: orientation,
  );
}

/// WebP の 1 チャンク。
class WebpChunk {
  const WebpChunk(
    this.fourcc,
    this.start,
    this.end,
    this.dataStart,
    this.dataEnd,
  );

  final String fourcc;
  final int start;
  final int end;
  final int dataStart;
  final int dataEnd;
}

/// WebP コンテナのチャンク一覧を検証付きで返す。
List<WebpChunk> parseWebpChunks(Uint8List bytes) {
  if (bytes.length < 12) throw const FormatException('truncated WebP');
  final riffSize = readU32LE(bytes, 4);
  if (riffSize < 4 || riffSize > bytes.length - 8) {
    throw const FormatException('invalid RIFF size');
  }
  final end = 8 + riffSize;
  final chunks = <WebpChunk>[];
  var pos = 12;
  while (pos < end) {
    if (pos + 8 > end) throw const FormatException('truncated WebP chunk');
    final fourcc = readAscii(bytes, pos, pos + 4);
    if (fourcc == null) throw const FormatException('invalid WebP chunk');
    final size = readU32LE(bytes, pos + 4);
    final dataStart = pos + 8;
    final dataEnd = dataStart + size;
    final paddedEnd = dataEnd + (size & 1);
    if (dataEnd > end || paddedEnd > end) {
      throw const FormatException('invalid WebP chunk size');
    }
    chunks.add(WebpChunk(fourcc, pos, paddedEnd, dataStart, dataEnd));
    pos = paddedEnd;
  }
  if (pos != end) throw const FormatException('invalid WebP layout');
  return chunks;
}

/// 1 パスで取得した WebP コンテナの検査結果。
class WebpContainerInfo {
  const WebpContainerInfo({
    required this.isComplete,
    required this.isAnimated,
    this.orientation,
    this.hasValidVp8x = false,
  });

  /// RIFF サイズと全チャンクが整合し、末尾まで到達しているか。
  final bool isComplete;

  /// `ANIM` チャンクまたは VP8X のアニメーションフラグがあるか。
  final bool isAnimated;

  /// 最初に見つかった有効な EXIF チャンクの Orientation。
  final int? orientation;

  /// ペイロード長 10 の VP8X チャンクがあるか。
  final bool hasValidVp8x;
}

const WebpContainerInfo _incompleteWebp = WebpContainerInfo(
  isComplete: false,
  isAnimated: false,
);

/// WebP コンテナを 1 周走査して完結性・アニメーション・Orientation を取得する。
WebpContainerInfo inspectWebpContainer(Uint8List bytes) {
  if (bytes.length < 12) return _incompleteWebp;
  final riffSize = readU32LE(bytes, 4);
  if (riffSize < 4 || riffSize > bytes.length - 8) return _incompleteWebp;
  final end = 8 + riffSize;
  var pos = 12;
  int? orientation;
  var animated = false;
  var hasValidVp8x = false;
  while (pos < end) {
    if (pos + 8 > end) return _incompleteWebp;
    final fourcc = readAscii(bytes, pos, pos + 4);
    if (fourcc == null) return _incompleteWebp;
    final size = readU32LE(bytes, pos + 4);
    final dataStart = pos + 8;
    final dataEnd = dataStart + size;
    final paddedEnd = dataEnd + (size & 1);
    if (dataEnd > end || paddedEnd > end) return _incompleteWebp;
    if (fourcc == 'VP8X') {
      if (size == 10) hasValidVp8x = true;
      if (size >= 1 && (bytes[dataStart] & 0x02) != 0) animated = true;
    } else if (fourcc == 'ANIM') {
      animated = true;
    } else if (fourcc == 'EXIF' && orientation == null) {
      orientation = readOrientationFromExifPayload(
        Uint8List.sublistView(bytes, dataStart, dataEnd),
      );
    }
    pos = paddedEnd;
  }
  if (pos != end) return _incompleteWebp;
  return WebpContainerInfo(
    isComplete: true,
    isAnimated: animated,
    orientation: orientation,
    hasValidVp8x: hasValidVp8x,
  );
}
