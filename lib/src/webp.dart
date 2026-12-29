part of 'image_tools.dart';

// ---- WebP ----

Uint8List _sanitizeWebp(Uint8List bytes) {
  final chunks = parseWebpChunks(bytes);
  int? orientation;
  var hasValidVp8x = false;
  for (final chunk in chunks) {
    if (chunk.fourcc == 'VP8X' && chunk.dataEnd - chunk.dataStart == 10) {
      hasValidVp8x = true;
    }
    if (chunk.fourcc == 'EXIF') {
      final payload = Uint8List.sublistView(
        bytes,
        chunk.dataStart,
        chunk.dataEnd,
      );
      final found = readOrientationFromExifPayload(payload);
      if (found != null) orientation ??= found;
    }
  }
  final keepExif = isRotationOrientation(orientation);
  // VP8X が無い・不正長の非標準 WebP には EXIF を付与しない。
  final writeExif = keepExif && hasValidVp8x;

  final body = BytesBuilder(copy: false)
    ..add(const [0x57, 0x45, 0x42, 0x50]); // 'WEBP'
  for (final chunk in chunks) {
    if (chunk.fourcc == 'EXIF' || chunk.fourcc == 'XMP ') continue;
    if (chunk.fourcc == 'VP8X') {
      final payload = Uint8List.fromList(
        Uint8List.sublistView(bytes, chunk.dataStart, chunk.dataEnd),
      );
      if (payload.length == 10) {
        var flags = payload[0] & ~0x04; // XMP フラグをクリア
        if (writeExif) {
          flags |= 0x08;
        } else {
          flags &= ~0x08;
        }
        payload[0] = flags;
      } else if (payload.isNotEmpty) {
        // 不正長でもメタデータが残ったと解釈されないよう EXIF/XMP フラグは落とす。
        payload[0] = payload[0] & ~0x0C;
      }
      final header = Uint8List(8);
      header.setRange(0, 4, const [0x56, 0x50, 0x38, 0x58]); // VP8X
      writeU32LE(header, 4, payload.length);
      body
        ..add(header)
        ..add(payload);
      if ((payload.length & 1) != 0) body.addByte(0);
      continue;
    }
    body.add(Uint8List.sublistView(bytes, chunk.start, chunk.end));
  }
  if (writeExif) {
    final tiff = _buildMinimalOrientationTiff(orientation!);
    final header = Uint8List(8);
    header.setRange(0, 4, const [0x45, 0x58, 0x49, 0x46]); // EXIF
    writeU32LE(header, 4, tiff.length);
    body
      ..add(header)
      ..add(tiff);
  }
  final bodyBytes = body.toBytes();
  final out = Uint8List(8 + bodyBytes.length);
  out.setRange(0, 4, const [0x52, 0x49, 0x46, 0x46]); // RIFF
  writeU32LE(out, 4, bodyBytes.length);
  out.setRange(8, out.length, bodyBytes);
  return out;
}
