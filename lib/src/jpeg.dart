part of 'image_tools.dart';

// ---- JPEG ----

const _jfifApp0Prefix = [0x4A, 0x46, 0x49, 0x46, 0x00];

bool _isStandaloneJpegMarker(int marker) =>
    marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7) || marker == 0xD8;

/// JPEG のセグメントを走査して Orientation を取得し、構造の妥当性も確認する。
int? _scanJpegOrientation(Uint8List bytes) {
  var pos = 2;
  int? orientation;
  var reachedEnd = false;
  while (pos < bytes.length) {
    if (bytes[pos] != 0xFF) throw const FormatException('invalid JPEG marker');
    while (pos < bytes.length && bytes[pos] == 0xFF) {
      pos++;
    }
    if (pos >= bytes.length) throw const FormatException('truncated JPEG');
    final marker = bytes[pos++];
    if (marker == 0x00) throw const FormatException('invalid JPEG marker');
    if (marker == 0xD9) {
      reachedEnd = true;
      break;
    }
    if (marker == 0xDA) {
      reachedEnd = true;
      break;
    }
    if (_isStandaloneJpegMarker(marker)) continue;
    if (pos + 2 > bytes.length) throw const FormatException('truncated JPEG');
    final segmentLength = readU16BE(bytes, pos);
    if (segmentLength < 2 || pos + segmentLength > bytes.length) {
      throw const FormatException('invalid JPEG segment length');
    }
    final payloadStart = pos + 2;
    final payloadEnd = pos + segmentLength;
    if (marker == 0xE1) {
      final payload = Uint8List.sublistView(bytes, payloadStart, payloadEnd);
      if (hasPrefix(payload, const [0x45, 0x78, 0x69, 0x66, 0, 0])) {
        final found = readOrientationFromExifPayload(payload);
        if (found != null) orientation ??= found;
      }
    }
    pos = payloadEnd;
  }
  if (!reachedEnd) throw const FormatException('truncated JPEG');
  return orientation;
}

Uint8List _sanitizeJpeg(Uint8List bytes) {
  final orientation = _scanJpegOrientation(bytes);
  final keepExif = isRotationOrientation(orientation);

  final out = BytesBuilder(copy: false)..add(const [0xFF, 0xD8]);
  var inserted = false;
  void insertExifIfNeeded() {
    if (keepExif && !inserted) {
      out.add(_minimalJpegExifSegment(orientation!));
      inserted = true;
    }
  }

  // 先頭付近の standalone marker は JFIF APP0 の位置を優先するため一時保留する。
  final pendingStandalone = BytesBuilder(copy: false);
  void flushStandalone() {
    if (pendingStandalone.length > 0) {
      out.add(pendingStandalone.takeBytes());
    }
  }

  var pos = 2;
  while (pos < bytes.length) {
    final markerStart = pos;
    while (pos < bytes.length && bytes[pos] == 0xFF) {
      pos++;
    }
    if (pos >= bytes.length) break;
    final marker = bytes[pos++];
    if (marker == 0xD9 || marker == 0xDA) {
      // 保持セグメントが無ければ SOS/EOI の直前に EXIF を挿入する。
      insertExifIfNeeded();
      flushStandalone();
      out.add(Uint8List.sublistView(bytes, markerStart));
      break;
    }
    if (_isStandaloneJpegMarker(marker)) {
      final standalone = Uint8List.sublistView(bytes, markerStart, pos);
      if (keepExif && !inserted) {
        pendingStandalone.add(standalone);
      } else {
        flushStandalone();
        out.add(standalone);
      }
      continue;
    }
    final segmentLength = readU16BE(bytes, pos);
    final segmentEnd = pos + segmentLength;
    final payloadStart = pos + 2;
    final payload = Uint8List.sublistView(bytes, payloadStart, segmentEnd);

    var keep = true;
    switch (marker) {
      case 0xE0: // APP0 (JFIF のみ保持)
        keep = hasPrefix(payload, _jfifApp0Prefix);
      case 0xE1: // APP1 (Exif / XMP 等)
        keep = false;
      case 0xE2: // APP2 (ICC_PROFILE のみ保持)
        keep = hasPrefix(payload, const [
          0x49,
          0x43,
          0x43,
          0x5F,
          0x50,
          0x52,
          0x4F,
          0x46,
          0x49,
          0x4C,
          0x45,
          0x00,
        ]);
      case >= 0xE3 && <= 0xED:
        keep = false;
      case 0xEE: // APP14 (Adobe のみ保持)
        keep = hasPrefix(payload, const [0x41, 0x64, 0x6F, 0x62, 0x65]);
      case 0xEF: // APP15
        keep = false;
      case 0xFE: // COM
        keep = false;
      default:
        keep = true;
    }
    if (keep) {
      final isJfifApp0 = marker == 0xE0 && hasPrefix(payload, _jfifApp0Prefix);
      if (!isJfifApp0) {
        // 最初の保持セグメントが JFIF APP0 でなければその直前に挿入する。
        insertExifIfNeeded();
        flushStandalone();
        out.add(Uint8List.sublistView(bytes, markerStart, segmentEnd));
      } else {
        // JFIF APP0 は SOI 直後に保ち、その直後に EXIF を挿入する。
        out.add(Uint8List.sublistView(bytes, markerStart, segmentEnd));
        insertExifIfNeeded();
        flushStandalone();
      }
    }
    pos = segmentEnd;
  }
  return out.toBytes();
}

Uint8List _minimalJpegExifSegment(int orientation) {
  final tiff = _buildMinimalOrientationTiff(orientation);
  final segment = Uint8List(4 + 6 + tiff.length);
  segment[0] = 0xFF;
  segment[1] = 0xE1;
  segment[2] = 0x00;
  segment[3] = 4 + 6 + tiff.length - 2; // length は自分自身の 2 バイトを含む
  segment.setRange(4, 10, const [0x45, 0x78, 0x69, 0x66, 0x00, 0x00]);
  segment.setRange(10, segment.length, tiff);
  return segment;
}
