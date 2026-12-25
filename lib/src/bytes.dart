part of 'image_tools.dart';

// ---- 共通定数・マジック判定・バイト操作 ----

const _jpegMagic = [0xFF, 0xD8, 0xFF];
const _pngMagic = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
const _heicBrands = {
  'heic',
  'heix',
  'hevc',
  'hevx',
  'mif1',
  'msf1',
  'heim',
  'heis',
  'hevm',
  'hevs',
};
const _heicExtensions = ['.heic', '.heif', '.hif'];

bool _isWebp(Uint8List bytes) =>
    bytes.length >= 12 &&
    bytes[0] == 0x52 &&
    bytes[1] == 0x49 &&
    bytes[2] == 0x46 &&
    bytes[3] == 0x46 &&
    bytes[8] == 0x57 &&
    bytes[9] == 0x45 &&
    bytes[10] == 0x42 &&
    bytes[11] == 0x50;

/// Classic TIFF (`II`/`MM` + 42) と BigTIFF (`II`/`MM` + 43) を検知する。
bool _isTiff(Uint8List bytes) {
  if (bytes.length < 4) return false;
  if (bytes[0] == 0x49 && bytes[1] == 0x49) {
    return (bytes[2] == 0x2A && bytes[3] == 0x00) ||
        (bytes[2] == 0x2B && bytes[3] == 0x00);
  }
  if (bytes[0] == 0x4D && bytes[1] == 0x4D) {
    return (bytes[2] == 0x00 && bytes[3] == 0x2A) ||
        (bytes[2] == 0x00 && bytes[3] == 0x2B);
  }
  return false;
}

bool _hasPrefix(Uint8List bytes, List<int> prefix) {
  if (bytes.length < prefix.length) return false;
  for (var i = 0; i < prefix.length; i++) {
    if (bytes[i] != prefix[i]) return false;
  }
  return true;
}

bool _startsWith(Uint8List bytes, List<int> prefix) =>
    _hasPrefix(bytes, prefix);

bool? _isHeicFtyp(Uint8List bytes) {
  if (bytes.length < 12) return null;
  if (bytes[4] != 0x66 ||
      bytes[5] != 0x74 ||
      bytes[6] != 0x79 ||
      bytes[7] != 0x70) {
    return null;
  }
  final boxSize = _readU32BE(bytes, 0);
  if (boxSize != 0 && boxSize < 16) return null;
  final end = boxSize == 0 || boxSize > bytes.length ? bytes.length : boxSize;
  final major = _ascii(bytes, 8, 12);
  if (major == null) return null;
  if (_heicBrands.contains(major)) return true;
  for (var offset = 16; offset + 4 <= end; offset += 4) {
    final brand = _ascii(bytes, offset, offset + 4);
    if (brand != null && _heicBrands.contains(brand)) return true;
  }
  return false;
}

String? _ascii(Uint8List bytes, int start, int end) {
  if (start < 0 || end > bytes.length || start > end) return null;
  final codes = <int>[];
  for (var i = start; i < end; i++) {
    if (bytes[i] < 0x20 || bytes[i] > 0x7E) return null;
    codes.add(bytes[i]);
  }
  return String.fromCharCodes(codes);
}

int _readU16BE(Uint8List b, int o) => (b[o] << 8) | b[o + 1];

int _readU32BE(Uint8List b, int o) =>
    ((b[o] << 24) | (b[o + 1] << 16) | (b[o + 2] << 8) | b[o + 3]) & 0xFFFFFFFF;

int _readU32LE(Uint8List b, int o) =>
    (b[o] | (b[o + 1] << 8) | (b[o + 2] << 16) | (b[o + 3] << 24)) & 0xFFFFFFFF;

int _readU16LE(Uint8List b, int o) => b[o] | (b[o + 1] << 8);

void _writeU16BE(Uint8List b, int o, int v) {
  b[o] = (v >> 8) & 0xFF;
  b[o + 1] = v & 0xFF;
}

void _writeU16LE(Uint8List b, int o, int v) {
  b[o] = v & 0xFF;
  b[o + 1] = (v >> 8) & 0xFF;
}

void _writeU32BE(Uint8List b, int o, int v) {
  b[o] = (v >> 24) & 0xFF;
  b[o + 1] = (v >> 16) & 0xFF;
  b[o + 2] = (v >> 8) & 0xFF;
  b[o + 3] = v & 0xFF;
}

void _writeU32LE(Uint8List b, int o, int v) {
  b[o] = v & 0xFF;
  b[o + 1] = (v >> 8) & 0xFF;
  b[o + 2] = (v >> 16) & 0xFF;
  b[o + 3] = (v >> 24) & 0xFF;
}

int _crc32(List<int> data) {
  var crc = 0xFFFFFFFF;
  for (final byte in data) {
    crc ^= byte & 0xFF;
    for (var i = 0; i < 8; i++) {
      if ((crc & 1) != 0) {
        crc = (crc >> 1) ^ 0xEDB88320;
      } else {
        crc >>= 1;
      }
    }
  }
  return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}

bool _isRotationOrientation(int? orientation) =>
    orientation != null && orientation >= 2 && orientation <= 8;
