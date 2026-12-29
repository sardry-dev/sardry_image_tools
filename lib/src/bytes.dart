part of 'image_tools.dart';

// ---- HEIC 判定用の定数・補助 ----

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

bool? _isHeicFtyp(Uint8List bytes) {
  if (bytes.length < 12) return null;
  if (bytes[4] != 0x66 ||
      bytes[5] != 0x74 ||
      bytes[6] != 0x79 ||
      bytes[7] != 0x70) {
    return null;
  }
  final boxSize = readU32BE(bytes, 0);
  if (boxSize != 0 && boxSize < 16) return null;
  final end = boxSize == 0 || boxSize > bytes.length ? bytes.length : boxSize;
  final major = readAscii(bytes, 8, 12);
  if (major == null) return null;
  if (_heicBrands.contains(major)) return true;
  for (var offset = 16; offset + 4 <= end; offset += 4) {
    final brand = readAscii(bytes, offset, offset + 4);
    if (brand != null && _heicBrands.contains(brand)) return true;
  }
  return false;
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
