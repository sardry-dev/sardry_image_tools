part of 'image_tools.dart';

// ---- PNG ----

Uint8List _minimalPngExifChunk(int orientation) {
  final tiff = _buildMinimalOrientationTiff(orientation);
  final chunk = Uint8List(4 + 4 + tiff.length + 4);
  writeU32BE(chunk, 0, tiff.length);
  chunk[4] = 0x65; // e
  chunk[5] = 0x58; // X
  chunk[6] = 0x49; // I
  chunk[7] = 0x66; // f
  chunk.setRange(8, 8 + tiff.length, tiff);
  final crc = _crc32(Uint8List.sublistView(chunk, 4, 8 + tiff.length));
  writeU32BE(chunk, 8 + tiff.length, crc);
  return chunk;
}

int? _scanPngOrientation(Uint8List bytes) =>
    inspectPngContainer(bytes).orientation;

Uint8List _sanitizePng(Uint8List bytes) {
  if (bytes.length < 8) return bytes;
  final orientation = _scanPngOrientation(bytes);
  final keepExif = isRotationOrientation(orientation);

  final out = BytesBuilder(copy: false)..add(pngMagic);
  var pos = 8;
  var inserted = false;
  while (pos < bytes.length) {
    final length = readU32BE(bytes, pos);
    final dataEnd = pos + 8 + length;
    final chunkEnd = dataEnd + 4;
    final type = readAscii(bytes, pos + 4, pos + 8);
    var keep = true;
    switch (type) {
      case 'eXIf':
      case 'tEXt':
      case 'zTXt':
      case 'iTXt':
      case 'tIME':
        keep = false;
      default:
        keep = true;
    }
    if (keep) {
      out.add(Uint8List.sublistView(bytes, pos, chunkEnd));
      if (type == 'IHDR' && keepExif && !inserted) {
        out.add(_minimalPngExifChunk(orientation!));
        inserted = true;
      }
    }
    pos = chunkEnd;
    if (type == 'IEND') {
      // IEND 以降の余剰データはメタデータの混入を避けるため切り捨てる。
      break;
    }
  }
  return out.toBytes();
}
