part of 'image_tools.dart';

// ---- EXIF (TIFF) ----

/// 26 バイト固定の最小 EXIF（Big-Endian、IFD0 に Orientation のみ）。
Uint8List _buildMinimalOrientationTiff(int orientation) {
  final out = Uint8List(26);
  out[0] = 0x4D; // 'M'
  out[1] = 0x4D; // 'M'
  out[2] = 0x00;
  out[3] = 0x2A;
  out[4] = 0x00;
  out[5] = 0x00;
  out[6] = 0x00;
  out[7] = 0x08;
  out[8] = 0x00;
  out[9] = 0x01; // IFD0 のエントリ数 = 1
  out[10] = 0x01; // tag 0x0112 (Orientation)
  out[11] = 0x12;
  out[12] = 0x00;
  out[13] = 0x03; // type SHORT
  out[14] = 0x00;
  out[15] = 0x00;
  out[16] = 0x00;
  out[17] = 0x01; // count = 1
  out[18] = 0x00;
  out[19] = orientation & 0xFF;
  return out;
}
