// 画像メタデータ除去・HEIC 判定のユニットテスト。

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:sardry_image_tools/sardry_image_tools.dart';

Uint8List _fixture(String name) =>
    File('test/fixtures/$name').readAsBytesSync();

bool _startsWith(List<int> bytes, List<int> prefix) {
  if (bytes.length < prefix.length) return false;
  for (var i = 0; i < prefix.length; i++) {
    if (bytes[i] != prefix[i]) return false;
  }
  return true;
}

Uint8List _tiffOrientation(int orientation, {bool littleEndian = false}) {
  final b = Uint8List(26);
  if (littleEndian) {
    b.setRange(0, 8, const [0x49, 0x49, 0x2A, 0x00, 0x08, 0, 0, 0]);
    b[8] = 1;
    b[9] = 0;
    b.setRange(10, 12, const [0x12, 0x01]);
    b.setRange(12, 14, const [0x03, 0x00]);
    b.setRange(14, 18, const [1, 0, 0, 0]);
    b.setRange(18, 20, [orientation & 0xFF, 0]);
  } else {
    b.setRange(0, 8, const [0x4D, 0x4D, 0x00, 0x2A, 0, 0, 0, 8]);
    b[8] = 0;
    b[9] = 1;
    b.setRange(10, 12, const [0x01, 0x12]);
    b.setRange(12, 14, const [0x00, 0x03]);
    b.setRange(14, 18, const [0, 0, 0, 1]);
    b.setRange(18, 20, [0, orientation & 0xFF]);
  }
  return b;
}

Uint8List _replaceFirstExifApp1(Uint8List jpeg, List<int> newPayload) {
  final out = BytesBuilder(copy: false)..add(const [0xFF, 0xD8]);
  var pos = 2;
  var replaced = false;
  while (pos < jpeg.length) {
    final start = pos;
    while (pos < jpeg.length && jpeg[pos] == 0xFF) {
      pos++;
    }
    final marker = jpeg[pos++];
    if (marker == 0xD9 || marker == 0xDA) {
      out.add(Uint8List.sublistView(jpeg, start));
      break;
    }
    final len = (jpeg[pos] << 8) | jpeg[pos + 1];
    final end = pos + len;
    final payload = jpeg.sublist(pos + 2, end);
    if (!replaced &&
        marker == 0xE1 &&
        _startsWith(payload, const [0x45, 0x78, 0x69, 0x66, 0, 0])) {
      final segLen = newPayload.length + 2;
      out
        ..add([0xFF, 0xE1, (segLen >> 8) & 0xFF, segLen & 0xFF])
        ..add(newPayload);
      replaced = true;
    } else {
      out.add(Uint8List.sublistView(jpeg, start, end));
    }
    pos = end;
  }
  return out.toBytes();
}

class _PngChunk {
  _PngChunk(this.type, this.data, this.raw);
  final String type;
  final Uint8List data;
  final Uint8List raw;
}

List<_PngChunk> _parsePng(Uint8List bytes) {
  final chunks = <_PngChunk>[];
  var pos = 8;
  while (pos < bytes.length) {
    final len =
        (bytes[pos] << 24) |
        (bytes[pos + 1] << 16) |
        (bytes[pos + 2] << 8) |
        bytes[pos + 3];
    final type = ascii.decode(bytes.sublist(pos + 4, pos + 8));
    final data = Uint8List.sublistView(bytes, pos + 8, pos + 8 + len);
    final end = pos + 12 + len;
    chunks.add(_PngChunk(type, data, Uint8List.sublistView(bytes, pos, end)));
    pos = end;
  }
  return chunks;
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

Uint8List _pngChunk(String type, List<int> data) {
  final out = BytesBuilder(copy: false);
  final len = data.length;
  out.add([
    (len >> 24) & 0xFF,
    (len >> 16) & 0xFF,
    (len >> 8) & 0xFF,
    len & 0xFF,
  ]);
  final typed = [...ascii.encode(type), ...data];
  out.add(typed);
  final crc = _crc32(typed);
  out.add([
    (crc >> 24) & 0xFF,
    (crc >> 16) & 0xFF,
    (crc >> 8) & 0xFF,
    crc & 0xFF,
  ]);
  return out.toBytes();
}

class _WebpChunk {
  _WebpChunk(this.fourcc, this.data);
  final String fourcc;
  final Uint8List data;
}

List<_WebpChunk> _parseWebp(Uint8List bytes) {
  final chunks = <_WebpChunk>[];
  var pos = 12;
  while (pos < bytes.length) {
    final fourcc = ascii.decode(bytes.sublist(pos, pos + 4));
    final size =
        bytes[pos + 4] |
        (bytes[pos + 5] << 8) |
        (bytes[pos + 6] << 16) |
        (bytes[pos + 7] << 24);
    final data = Uint8List.sublistView(bytes, pos + 8, pos + 8 + size);
    chunks.add(_WebpChunk(fourcc, data));
    pos += 8 + size + (size & 1);
  }
  return chunks;
}

int _readU32LE(Uint8List b, int o) =>
    b[o] | (b[o + 1] << 8) | (b[o + 2] << 16) | (b[o + 3] << 24);

Uint8List _buildWebp(List<_WebpChunk> chunks) {
  final body = BytesBuilder(copy: false)..add(ascii.encode('WEBP'));
  for (final chunk in chunks) {
    final size = chunk.data.length;
    body
      ..add(ascii.encode(chunk.fourcc))
      ..add([
        size & 0xFF,
        (size >> 8) & 0xFF,
        (size >> 16) & 0xFF,
        (size >> 24) & 0xFF,
      ])
      ..add(chunk.data);
    if ((size & 1) != 0) body.addByte(0);
  }
  final bodyBytes = body.toBytes();
  final out = Uint8List(8 + bodyBytes.length);
  out.setRange(0, 4, ascii.encode('RIFF'));
  out[4] = bodyBytes.length & 0xFF;
  out[5] = (bodyBytes.length >> 8) & 0xFF;
  out[6] = (bodyBytes.length >> 16) & 0xFF;
  out[7] = (bodyBytes.length >> 24) & 0xFF;
  out.setRange(8, out.length, bodyBytes);
  return out;
}

void main() {
  group('isHeicBytes / replaceExtensionWithJpg', () {
    test('HEIC フィクスチャはマジックバイトで判定できる', () {
      final heic = _fixture('sample_with_gps.heic');
      expect(isHeicBytes(heic), isTrue);
      expect(isHeicBytes(heic, fileName: 'sample.jpg'), isTrue);
      expect(isHeicBytes(heic, fileName: 'sample.heic'), isTrue);
    });

    test('JPEG/PNG/WebP/GIF は拡張子が .heic でも false', () {
      expect(
        isHeicBytes(
          _fixture('sample_exif_gps_orient6.jpg'),
          fileName: 'x.heic',
        ),
        isFalse,
      );
      expect(
        isHeicBytes(_fixture('sample_exif_orient3.png'), fileName: 'x.heic'),
        isFalse,
      );
      expect(
        isHeicBytes(_fixture('sample_exif_orient8.webp'), fileName: 'x.heic'),
        isFalse,
      );
      expect(
        isHeicBytes(
          Uint8List.fromList(ascii.encode('GIF89a....')),
          fileName: 'x.heic',
        ),
        isFalse,
      );
    });

    test('マジックバイトで判別できない場合は拡張子にフォールバックする', () {
      final unknown = Uint8List.fromList([1, 2, 3, 4]);
      expect(isHeicBytes(unknown, fileName: 'photo.HEIC'), isTrue);
      expect(isHeicBytes(unknown, fileName: 'photo.heif'), isTrue);
      expect(isHeicBytes(unknown, fileName: 'photo.hif'), isTrue);
      expect(isHeicBytes(unknown, fileName: 'photo.png'), isFalse);
      expect(isHeicBytes(unknown), isFalse);
    });

    test('replaceExtensionWithJpg は拡張子を .jpg に置き換える', () {
      expect(replaceExtensionWithJpg('photo.HEIC'), 'photo.jpg');
      expect(replaceExtensionWithJpg('dir/a.b.heif'), 'dir/a.b.jpg');
      expect(replaceExtensionWithJpg('noext'), 'noext.jpg');
      expect(replaceExtensionWithJpg('archive.tar.heic'), 'archive.tar.jpg');
      expect(
        replaceExtensionWithJpg('dir.with.dot/photo'),
        'dir.with.dot/photo.jpg',
      );
      expect(replaceExtensionWithJpg('.hidden'), '.hidden.jpg');
      expect(replaceExtensionWithJpg('dir/.hidden'), 'dir/.hidden.jpg');
      expect(replaceExtensionWithJpg('.hidden.png'), '.hidden.jpg');
      expect(replaceExtensionWithJpg('..hidden'), '..hidden.jpg');
      expect(replaceExtensionWithJpg('dir/..hidden'), 'dir/..hidden.jpg');
      expect(replaceExtensionWithJpg('..hidden.png'), '..hidden.jpg');
      expect(replaceExtensionWithJpg('photo.'), 'photo.jpg');
      expect(replaceExtensionWithJpg('dir/photo.'), 'dir/photo.jpg');
      expect(
        replaceExtensionWithJpg(r'dir\.hidden\photo.HEIC'),
        r'dir\.hidden\photo.jpg',
      );
    });
  });

  group('JPEG メタデータ除去', () {
    test('Orientation=6 のみ残し GPS/XMP/IPTC/COM を削除、ICC/JFIF を保持する', () {
      final original = _fixture('sample_exif_gps_orient6.jpg');
      final sanitized = stripImageMetadataKeepingOrientation(original);

      // image パッケージは Orientation=6 を適用して 90 度回転した寸法で返す
      final decoded = img.decodeJpg(sanitized);
      expect(decoded, isNotNull);
      expect(decoded!.width, 24);
      expect(decoded.height, 32);

      final exif = img.decodeJpgExif(sanitized);
      expect(exif, isNotNull);
      expect(exif!.imageIfd.orientation, 6);
      expect(exif.imageIfd.keys.toList(), [0x0112]);
      expect(exif.containsKey('ifd1'), isFalse);
      expect(exif['ifd0'].sub.isEmpty, isTrue);
      expect(exif.hasTag(0x010F), isFalse); // Make
      expect(exif.hasTag(0x0110), isFalse); // Model
      expect(exif.hasTag(0x9003), isFalse); // DateTimeOriginal
      expect(exif.hasTag(0x8825), isFalse); // GPS IFD
      expect(exif.hasTag(0xA002), isFalse); // PixelXDimension

      final text = latin1.decode(sanitized, allowInvalid: true);
      expect(text, isNot(contains('SardryCam')));
      expect(text, isNot(contains('Model-X')));
      expect(text, isNot(contains('2024:05:06')));
      expect(text, isNot(contains('Sardry Secret')));
      expect(text, isNot(contains('http://ns.adobe.com/xap/1.0/')));
      expect(text, isNot(contains('Photoshop 3.0')));
      expect(text, contains('ICC_PROFILE'));
      expect(sanitized[0], 0xFF);
      expect(sanitized[1], 0xD8);
      expect(sanitized[2], 0xFF);
      expect(sanitized[3], 0xE0); // APP0 が先頭に残る

      // APP0 直後に 26 バイトの最小 EXIF が入っている
      final app0Len = (sanitized[4] << 8) | sanitized[5];
      final app1Start = 4 + app0Len;
      expect(sanitized[app1Start], 0xFF);
      expect(sanitized[app1Start + 1], 0xE1);
      final app1Len =
          (sanitized[app1Start + 2] << 8) | sanitized[app1Start + 3];
      expect(app1Len, 2 + 6 + 26);
      expect(sanitized.sublist(app1Start + 4, app1Start + 10), [
        0x45,
        0x78,
        0x69,
        0x66,
        0,
        0,
      ]);
    });

    test('Orientation=1 は EXIF セグメント自体を削除する', () {
      final original = _fixture('sample_exif_gps_orient1.jpg');
      final sanitized = stripImageMetadataKeepingOrientation(original);

      expect(img.decodeJpg(sanitized), isNotNull);
      expect(img.decodeJpgExif(sanitized), isNull);
      final text = latin1.decode(sanitized, allowInvalid: true);
      expect(text, isNot(contains('SardryCam')));
      expect(text, isNot(contains('Sardry Secret')));
      expect(text, isNot(contains('Exif')));
      expect(text, contains('ICC_PROFILE'));
    });

    test('Little-Endian の EXIF Orientation=5 も読み取って保持する', () {
      final original = _fixture('sample_exif_gps_orient1.jpg');
      final littleEndian = _tiffOrientation(5, littleEndian: true);
      final input = _replaceFirstExifApp1(original, [
        0x45,
        0x78,
        0x69,
        0x66,
        0,
        0,
        ...littleEndian,
      ]);
      final sanitized = stripImageMetadataKeepingOrientation(input);
      final exif = img.decodeJpgExif(sanitized);
      expect(exif, isNotNull);
      expect(exif!.imageIfd.orientation, 5);
      expect(exif.imageIfd.keys.toList(), [0x0112]);
    });

    test('JFIF 以外の APP0 と Adobe 以外の APP14 は削除する', () {
      final base = _fixture('sample_exif_gps_orient6.jpg');
      Uint8List segment(int marker, List<int> payload) => Uint8List.fromList([
        0xFF,
        marker,
        ((payload.length + 2) >> 8) & 0xFF,
        (payload.length + 2) & 0xFF,
        ...payload,
      ]);
      final input = Uint8List.fromList([
        0xFF,
        0xD8,
        ...segment(0xE0, ascii.encode('JFXX\x00thumbnail')),
        ...segment(0xEE, ascii.encode('NotAdobe!')),
        ...base.sublist(2),
      ]);
      final sanitized = stripImageMetadataKeepingOrientation(input);

      expect(img.decodeJpg(sanitized), isNotNull);
      expect(img.decodeJpgExif(sanitized)?.imageIfd.orientation, 6);
      final text = latin1.decode(sanitized, allowInvalid: true);
      expect(text, isNot(contains('JFXX')));
      expect(text, isNot(contains('NotAdobe')));
      expect(text, contains('JFIF'));
      expect(text, contains('ICC_PROFILE'));

      // JFXX が先頭にあっても SOI → JFIF APP0 → 最小 EXIF の順になる。
      expect(sanitized[2], 0xFF);
      expect(sanitized[3], 0xE0);
      expect(ascii.decode(sanitized.sublist(6, 11)), 'JFIF\x00');
      final app0Len = (sanitized[4] << 8) | sanitized[5];
      final app1Start = 4 + app0Len;
      expect(sanitized[app1Start], 0xFF);
      expect(sanitized[app1Start + 1], 0xE1);
      expect(sanitized.sublist(app1Start + 4, app1Start + 10), [
        0x45,
        0x78,
        0x69,
        0x66,
        0,
        0,
      ]);
    });

    test('最初の保持セグメントが JFIF APP0 でなければその直前に EXIF を挿入する', () {
      final base = _fixture('sample_exif_gps_orient6.jpg');
      Uint8List segment(int marker, List<int> payload) => Uint8List.fromList([
        0xFF,
        marker,
        ((payload.length + 2) >> 8) & 0xFF,
        (payload.length + 2) & 0xFF,
        ...payload,
      ]);
      final input = Uint8List.fromList([
        0xFF,
        0xD8,
        ...segment(0xE2, ascii.encode('ICC_PROFILE\x00custom')),
        ...base.sublist(2),
      ]);
      final sanitized = stripImageMetadataKeepingOrientation(input);

      expect(sanitized[2], 0xFF);
      expect(sanitized[3], 0xE1);
      expect(sanitized.sublist(6, 12), [0x45, 0x78, 0x69, 0x66, 0, 0]);
      final app1Len = (sanitized[4] << 8) | sanitized[5];
      final nextStart = 4 + app1Len;
      expect(sanitized[nextStart], 0xFF);
      expect(sanitized[nextStart + 1], 0xE2);
      expect(img.decodeJpgExif(sanitized)?.imageIfd.orientation, 6);
    });

    test('保持セグメントが無い場合は SOS の直前に EXIF を挿入する', () {
      final exifPayload = [
        0x45,
        0x78,
        0x69,
        0x66,
        0,
        0,
        ..._tiffOrientation(6),
      ];
      final input = Uint8List.fromList([
        0xFF,
        0xD8,
        0xFF,
        0xE1,
        ((exifPayload.length + 2) >> 8) & 0xFF,
        (exifPayload.length + 2) & 0xFF,
        ...exifPayload,
        0xFF,
        0xDA,
        0x00,
        0x02,
        0x11,
        0x22,
        0xFF,
        0xD9,
      ]);
      final sanitized = stripImageMetadataKeepingOrientation(input);

      expect(sanitized.sublist(0, 4), [0xFF, 0xD8, 0xFF, 0xE1]);
      final app1Len = (sanitized[4] << 8) | sanitized[5];
      final next = 4 + app1Len;
      expect(sanitized[next], 0xFF);
      expect(sanitized[next + 1], 0xDA);
      expect(img.decodeJpgExif(sanitized)?.imageIfd.orientation, 6);
    });

    test('先頭の standalone marker があっても JFIF APP0 を SOI 直後に保つ', () {
      final base = _fixture('sample_exif_gps_orient6.jpg');
      final input = Uint8List.fromList([
        0xFF,
        0xD8,
        0xFF,
        0x01, // TEM
        ...base.sublist(2),
      ]);
      final sanitized = stripImageMetadataKeepingOrientation(input);

      expect(sanitized[2], 0xFF);
      expect(sanitized[3], 0xE0);
      final app0Len = (sanitized[4] << 8) | sanitized[5];
      final exifStart = 4 + app0Len;
      expect(sanitized[exifStart], 0xFF);
      expect(sanitized[exifStart + 1], 0xE1);
      final exifLen =
          (sanitized[exifStart + 2] << 8) | sanitized[exifStart + 3];
      final temStart = exifStart + 2 + exifLen;
      expect(sanitized[temStart], 0xFF);
      expect(sanitized[temStart + 1], 0x01);
      expect(img.decodeJpgExif(sanitized)?.imageIfd.orientation, 6);
    });

    test('複数の EXIF がある場合は先勝ちで Orientation を採用する', () {
      final base = _fixture('sample_exif_gps_orient1.jpg');
      Uint8List exifSegment(int orientation) {
        final payload = [
          0x45,
          0x78,
          0x69,
          0x66,
          0,
          0,
          ..._tiffOrientation(orientation),
        ];
        return Uint8List.fromList([
          0xFF,
          0xE1,
          ((payload.length + 2) >> 8) & 0xFF,
          (payload.length + 2) & 0xFF,
          ...payload,
        ]);
      }

      final input = Uint8List.fromList([
        0xFF,
        0xD8,
        ...exifSegment(6),
        ...exifSegment(3),
        ...base.sublist(2),
      ]);
      final sanitized = stripImageMetadataKeepingOrientation(input);
      expect(img.decodeJpgExif(sanitized)?.imageIfd.orientation, 6);
    });

    test('壊れた EXIF（不正マジック/範囲外オフセット/巨大エントリ数/範囲外値）で落ちない', () {
      final base = _fixture('sample_exif_gps_orient1.jpg');
      final brokenTiffs = <List<int>>[
        // 不正な TIFF マジック
        [0x58, 0x58, 0x00, 0x2A, 0, 0, 0, 8, 0, 0],
        // 範囲外の IFD オフセット
        [0x4D, 0x4D, 0x00, 0x2A, 0xFF, 0xFF, 0xFF, 0xF0, 0, 0],
        // 巨大なエントリ数
        [0x4D, 0x4D, 0x00, 0x2A, 0, 0, 0, 8, 0xFF, 0xFF, 0, 0],
        // 範囲外の Orientation 値
        _tiffOrientation(0),
        _tiffOrientation(99),
      ];
      for (final tiff in brokenTiffs) {
        final input = _replaceFirstExifApp1(base, [
          0x45,
          0x78,
          0x69,
          0x66,
          0,
          0,
          ...tiff,
        ]);
        final sanitized = stripImageMetadataKeepingOrientation(input);
        expect(img.decodeJpg(sanitized), isNotNull);
        expect(img.decodeJpgExif(sanitized), isNull);
        final text = latin1.decode(sanitized, allowInvalid: true);
        expect(text, isNot(contains('SardryCam')));
      }
    });
  });

  group('PNG メタデータ除去', () {
    test('Orientation=3 のみ eXIf に残し tEXt/iTXt/tIME を削除、iCCP を保持する', () {
      final original = _fixture('sample_exif_orient3.png');
      final sanitized = stripImageMetadataKeepingOrientation(original);

      final decoded = img.decodePng(sanitized);
      expect(decoded, isNotNull);
      expect(decoded!.width, 32);
      expect(decoded.height, 24);

      final originalChunks = _parsePng(original);
      final chunks = _parsePng(sanitized);
      final types = chunks.map((c) => c.type).toList();
      expect(types, isNot(contains('tEXt')));
      expect(types, isNot(contains('iTXt')));
      expect(types, isNot(contains('tIME')));
      expect(types, contains('iCCP'));
      expect(types, contains('eXIf'));
      expect(types.indexOf('eXIf'), types.indexOf('IHDR') + 1);

      final exifChunk = chunks.firstWhere((c) => c.type == 'eXIf');
      expect(exifChunk.data.length, 26);
      final exif = img.ExifData.fromInputBuffer(
        img.InputBuffer(exifChunk.data),
      );
      expect(exif.imageIfd.orientation, 3);
      expect(exif.imageIfd.keys.toList(), [0x0112]);
      expect(exif['ifd0'].sub.isEmpty, isTrue);

      final originalIccp = originalChunks.firstWhere((c) => c.type == 'iCCP');
      final sanitizedIccp = chunks.firstWhere((c) => c.type == 'iCCP');
      expect(sanitizedIccp.raw, originalIccp.raw);

      final text = latin1.decode(sanitized, allowInvalid: true);
      expect(text, isNot(contains('SardryCam')));
      expect(text, isNot(contains('Sardry Secret')));
      expect(text, isNot(contains('Model-X')));
    });

    test('APNG の acTL/fcTL/fdAT を保持する', () {
      final original = _fixture('sample_exif_orient3.png');
      final chunks = _parsePng(original);
      final out = BytesBuilder(copy: false)..add(original.sublist(0, 8));
      for (final chunk in chunks) {
        if (chunk.type == 'IHDR') {
          out
            ..add(chunk.raw)
            ..add(_pngChunk('acTL', [0, 0, 0, 2, 0, 0, 0, 0]))
            ..add(
              _pngChunk('fcTL', [
                0, 0, 0, 0, // sequence
                0, 0, 0, 32, 0, 0, 0, 24, // width, height
                0, 0, 0, 0, 0, 0, 0, 0, // x, y
                0, 1, 0, 10, 0, 0, // delay, dispose, blend
              ]),
            );
        } else if (chunk.type == 'IEND') {
          out.add(_pngChunk('fdAT', [0, 0, 0, 1, 1, 2, 3, 4]));
          out.add(chunk.raw);
        } else {
          out.add(chunk.raw);
        }
      }
      final apng = out.toBytes();
      final sanitized = stripImageMetadataKeepingOrientation(apng);
      final types = _parsePng(sanitized).map((c) => c.type).toList();
      expect(types, containsAll(['acTL', 'fcTL', 'fdAT', 'iCCP', 'eXIf']));
      expect(types, isNot(contains('tEXt')));
      expect(types, isNot(contains('iTXt')));
      expect(types, isNot(contains('tIME')));
    });

    test('壊れた eXIf は削除して安全に処理する', () {
      final original = _fixture('sample_exif_orient3.png');
      final chunks = _parsePng(original);
      final out = BytesBuilder(copy: false)..add(original.sublist(0, 8));
      for (final chunk in chunks) {
        if (chunk.type == 'eXIf') {
          out.add(_pngChunk('eXIf', [0x58, 0x58, 0, 0x2A, 0, 0, 0, 8]));
        } else {
          out.add(chunk.raw);
        }
      }
      final sanitized = stripImageMetadataKeepingOrientation(out.toBytes());
      final types = _parsePng(sanitized).map((c) => c.type).toList();
      expect(types, isNot(contains('eXIf')));
      expect(img.decodePng(sanitized), isNotNull);
    });

    test('IEND 以降の余剰データは切り捨てる', () {
      final original = _fixture('sample_exif_orient3.png');
      final baseline = stripImageMetadataKeepingOrientation(original);
      final withTrailing = Uint8List.fromList([
        ...original,
        ...ascii.encode('TRAILING-SECRET-DATA'),
      ]);
      final sanitized = stripImageMetadataKeepingOrientation(withTrailing);
      expect(sanitized, baseline);
      expect(
        latin1.decode(sanitized, allowInvalid: true),
        isNot(contains('TRAILING-SECRET-DATA')),
      );
    });

    test('複数の eXIf がある場合は先勝ちで Orientation を採用する', () {
      final original = _fixture('sample_exif_orient3.png');
      final out = BytesBuilder(copy: false)..add(original.sublist(0, 8));
      for (final chunk in _parsePng(original)) {
        if (chunk.type == 'IHDR') {
          out
            ..add(chunk.raw)
            ..add(_pngChunk('eXIf', _tiffOrientation(6)));
        } else {
          out.add(chunk.raw);
        }
      }
      final sanitized = stripImageMetadataKeepingOrientation(out.toBytes());
      final exifChunk = _parsePng(sanitized)
          .firstWhere((c) => c.type == 'eXIf');
      final exif = img.ExifData.fromInputBuffer(
        img.InputBuffer(exifChunk.data),
      );
      expect(exif.imageIfd.orientation, 6);
    });
  });

  group('WebP メタデータ除去', () {
    test('Orientation=8 のみ EXIF に残し XMP を削除、VP8X と RIFF サイズを更新する', () {
      final original = _fixture('sample_exif_orient8.webp');
      final sanitized = stripImageMetadataKeepingOrientation(original);

      final decoded = img.decodeWebP(sanitized);
      expect(decoded, isNotNull);
      expect(decoded!.width, 32);
      expect(decoded.height, 24);

      final chunks = _parseWebp(sanitized);
      final types = chunks.map((c) => c.fourcc).toList();
      expect(types, isNot(contains('XMP ')));
      expect(types, contains('EXIF'));
      expect(types, contains('VP8X'));

      final vp8x = chunks.firstWhere((c) => c.fourcc == 'VP8X');
      expect(vp8x.data[0] & 0x08, 0x08);
      expect(vp8x.data[0] & 0x04, 0);
      expect(_readU32LE(sanitized, 4), sanitized.length - 8);

      final exifChunk = chunks.firstWhere((c) => c.fourcc == 'EXIF');
      expect(exifChunk.data.length, 26);
      final exif = img.ExifData.fromInputBuffer(
        img.InputBuffer(exifChunk.data),
      );
      expect(exif.imageIfd.orientation, 8);
      expect(exif.imageIfd.keys.toList(), [0x0112]);
      expect(decoded.exif.imageIfd.orientation, 8);

      final text = latin1.decode(sanitized, allowInvalid: true);
      expect(text, isNot(contains('SardryCam')));
      expect(text, isNot(contains('Model-X')));
      expect(text, isNot(contains('Sardry Secret')));
      expect(text, isNot(contains('2024:05:06')));
    });

    test('Orientation=1 の WebP は EXIF/XMP を削除し VP8X フラグもクリアする', () {
      final original = _fixture('sample_exif_orient8.webp');
      // EXIF チャンクを Orientation=1 に差し替える
      final out = BytesBuilder(copy: false);
      final body = BytesBuilder(copy: false);
      body.add(ascii.encode('WEBP'));
      for (final chunk in _parseWebp(original)) {
        if (chunk.fourcc == 'EXIF') {
          final tiff = _tiffOrientation(1);
          final padded = tiff.length & 1;
          body
            ..add(ascii.encode('EXIF'))
            ..add([
              tiff.length & 0xFF,
              (tiff.length >> 8) & 0xFF,
              (tiff.length >> 16) & 0xFF,
              (tiff.length >> 24) & 0xFF,
            ])
            ..add(tiff);
          if (padded != 0) body.addByte(0);
        } else {
          final padded = chunk.data.length & 1;
          body
            ..add(ascii.encode(chunk.fourcc))
            ..add([
              chunk.data.length & 0xFF,
              (chunk.data.length >> 8) & 0xFF,
              (chunk.data.length >> 16) & 0xFF,
              (chunk.data.length >> 24) & 0xFF,
            ])
            ..add(chunk.data);
          if (padded != 0) body.addByte(0);
        }
      }
      final bodyBytes = body.toBytes();
      out
        ..add(ascii.encode('RIFF'))
        ..add([
          bodyBytes.length & 0xFF,
          (bodyBytes.length >> 8) & 0xFF,
          (bodyBytes.length >> 16) & 0xFF,
          (bodyBytes.length >> 24) & 0xFF,
        ])
        ..add(bodyBytes);
      final input = out.toBytes();

      final sanitized = stripImageMetadataKeepingOrientation(input);
      final chunks = _parseWebp(sanitized);
      expect(chunks.map((c) => c.fourcc), isNot(contains('EXIF')));
      expect(chunks.map((c) => c.fourcc), isNot(contains('XMP ')));
      final vp8x = chunks.firstWhere((c) => c.fourcc == 'VP8X');
      expect(vp8x.data[0] & 0x08, 0);
      expect(vp8x.data[0] & 0x04, 0);
      expect(_readU32LE(sanitized, 4), sanitized.length - 8);
      expect(img.decodeWebP(sanitized), isNotNull);
    });

    test('Exif\\0\\0 プレフィックス付き EXIF チャンクも読み取れる', () {
      final original = _fixture('sample_exif_orient8.webp');
      final chunks = _parseWebp(original);
      final body = BytesBuilder(copy: false)..add(ascii.encode('WEBP'));
      for (final chunk in chunks) {
        final payload = chunk.fourcc == 'EXIF'
            ? [0x45, 0x78, 0x69, 0x66, 0, 0, ..._tiffOrientation(7)]
            : chunk.data;
        final size = payload.length;
        body
          ..add(ascii.encode(chunk.fourcc))
          ..add([
            size & 0xFF,
            (size >> 8) & 0xFF,
            (size >> 16) & 0xFF,
            (size >> 24) & 0xFF,
          ])
          ..add(payload);
        if ((size & 1) != 0) body.addByte(0);
      }
      final bodyBytes = body.toBytes();
      final input = Uint8List(8 + bodyBytes.length)
        ..setRange(0, 4, ascii.encode('RIFF'))
        ..setRange(8, 8 + bodyBytes.length, bodyBytes);
      input[4] = bodyBytes.length & 0xFF;
      input[5] = (bodyBytes.length >> 8) & 0xFF;
      input[6] = (bodyBytes.length >> 16) & 0xFF;
      input[7] = (bodyBytes.length >> 24) & 0xFF;

      final sanitized = stripImageMetadataKeepingOrientation(input);
      final exifChunk = _parseWebp(sanitized)
          .firstWhere((c) => c.fourcc == 'EXIF');
      final exif = img.ExifData.fromInputBuffer(
        img.InputBuffer(exifChunk.data),
      );
      expect(exif.imageIfd.orientation, 7);
    });

    test('VP8X ペイロード長が不正でも EXIF/XMP を除去しメタデータを残さない', () {
      final input = _buildWebp([
        _WebpChunk('VP8X', Uint8List.fromList([0x0C, 0, 0, 0])),
        _WebpChunk('VP8 ', Uint8List.fromList([1, 2, 3, 4])),
        _WebpChunk(
          'EXIF',
          Uint8List.fromList([
            ...ascii.encode('Exif\x00\x00'),
            ..._tiffOrientation(8),
            ...ascii.encode('Sardry Secret GPS'),
          ]),
        ),
        _WebpChunk('XMP ', ascii.encode('http://ns.adobe.com/xap/1.0/')),
      ]);
      final sanitized = stripImageMetadataKeepingOrientation(input);
      final chunks = _parseWebp(sanitized);
      expect(chunks.map((c) => c.fourcc), isNot(contains('EXIF')));
      expect(chunks.map((c) => c.fourcc), isNot(contains('XMP ')));
      expect(chunks.first.fourcc, 'VP8X');
      expect(chunks.first.data[0] & 0x0C, 0);
      final text = latin1.decode(sanitized, allowInvalid: true);
      expect(text, isNot(contains('Sardry Secret')));
      expect(text, isNot(contains('adobe.com/xap')));
    });

    test('VP8X が無い WebP には EXIF を付与しない', () {
      final input = _buildWebp([
        _WebpChunk('VP8 ', Uint8List.fromList([1, 2, 3, 4])),
        _WebpChunk('EXIF', _tiffOrientation(8)),
      ]);
      final sanitized = stripImageMetadataKeepingOrientation(input);
      final types = _parseWebp(sanitized).map((c) => c.fourcc).toList();
      expect(types, isNot(contains('EXIF')));
      expect(types, contains('VP8 '));
      expect(_readU32LE(sanitized, 4), sanitized.length - 8);
    });

    test('複数の EXIF がある場合は先勝ちで Orientation を採用する', () {
      final original = _fixture('sample_exif_orient8.webp');
      final chunks = <_WebpChunk>[];
      for (final chunk in _parseWebp(original)) {
        chunks.add(chunk);
        if (chunk.fourcc == 'EXIF') {
          chunks.add(_WebpChunk('EXIF', _tiffOrientation(3)));
        }
      }
      final input = _buildWebp(chunks);
      final sanitized = stripImageMetadataKeepingOrientation(input);
      final exifChunk = _parseWebp(sanitized)
          .firstWhere((c) => c.fourcc == 'EXIF');
      final exif = img.ExifData.fromInputBuffer(
        img.InputBuffer(exifChunk.data),
      );
      expect(exif.imageIfd.orientation, 8);
    });
  });

  group('異常系・フォールバック', () {
    test('空バイト列・非画像はそのまま返す', () {
      final inputs = <Uint8List>[
        Uint8List(0),
        Uint8List.fromList(utf8.encode('plain text file')),
        Uint8List.fromList(ascii.encode('%PDF-1.7\n...')),
        Uint8List.fromList(List.generate(64, (i) => (i * 37) & 0xFF)),
        _fixture('sample_with_gps.heic'),
      ];
      for (final input in inputs) {
        final result = stripImageMetadataKeepingOrientation(input);
        expect(result, input);
      }
    });

    test('途中切断・不正長の JPEG/PNG/WebP/HEIC でクラッシュせず元バイトを返す', () {
      final jpeg = _fixture('sample_exif_gps_orient6.jpg');
      final png = _fixture('sample_exif_orient3.png');
      final webp = _fixture('sample_exif_orient8.webp');
      final heic = _fixture('sample_with_gps.heic');

      final truncatedJpeg = Uint8List.fromList([0xFF, 0xD8]);
      expect(
        stripImageMetadataKeepingOrientation(truncatedJpeg),
        truncatedJpeg,
      );

      // APP1 の長さが実長を超える
      final badJpegLength = Uint8List.fromList([
        0xFF,
        0xD8,
        0xFF,
        0xE1,
        0x00,
        0xFF,
        0x45,
        0x78,
        0x69,
        0x66,
      ]);
      expect(
        stripImageMetadataKeepingOrientation(badJpegLength),
        badJpegLength,
      );

      // 途中で切れた JPEG
      final cutJpeg = Uint8List.sublistView(jpeg, 0, jpeg.length ~/ 2);
      expect(stripImageMetadataKeepingOrientation(cutJpeg), cutJpeg);

      // PNG シグネチャのみ
      final truncatedPng = Uint8List.sublistView(png, 0, 8);
      expect(stripImageMetadataKeepingOrientation(truncatedPng), truncatedPng);

      // PNG チャンク長が不正
      final badPng = Uint8List.fromList([
        0x89,
        0x50,
        0x4E,
        0x47,
        0x0D,
        0x0A,
        0x1A,
        0x0A,
        0xFF,
        0xFF,
        0xFF,
        0xFF,
        0x49,
        0x48,
        0x44,
        0x52,
      ]);
      expect(stripImageMetadataKeepingOrientation(badPng), badPng);

      // WebP の RIFF サイズが不正
      final badWebp = Uint8List.fromList([
        0x52,
        0x49,
        0x46,
        0x46,
        0xFF,
        0xFF,
        0xFF,
        0x7F,
        0x57,
        0x45,
        0x42,
        0x50,
      ]);
      expect(stripImageMetadataKeepingOrientation(badWebp), badWebp);
      final cutWebp = Uint8List.sublistView(webp, 0, webp.length - 10);
      expect(stripImageMetadataKeepingOrientation(cutWebp), cutWebp);

      // HEIC は途中切断でも例外を投げずそのまま返る
      final truncatedHeic = Uint8List.sublistView(heic, 0, 16);
      expect(
        stripImageMetadataKeepingOrientation(truncatedHeic),
        truncatedHeic,
      );
      expect(() => isHeicBytes(truncatedHeic), returnsNormally);
      expect(() => isHeicBytes(Uint8List(3)), returnsNormally);
    });

    test('sanitizeImageMetadata は Isolate.run 経由でも同じ結果を返す', () async {
      for (final name in [
        'sample_exif_gps_orient6.jpg',
        'sample_exif_orient3.png',
        'sample_exif_orient8.webp',
      ]) {
        final bytes = _fixture(name);
        final sync = stripImageMetadataKeepingOrientation(bytes);
        final async = await sanitizeImageMetadata(bytes);
        expect(async, sync);
      }
      final heic = _fixture('sample_with_gps.heic');
      expect(await sanitizeImageMetadata(heic), heic);
    });
  });

  group('SanitizeResult による失敗検知', () {
    test('3 バイトの JPEG マジックも failed=true で元バイトを返す', () async {
      final broken = Uint8List.fromList([0xFF, 0xD8, 0xFF]);
      final sync = stripImageMetadataKeepingOrientationWithResult(broken);
      expect(sync.failed, isTrue);
      expect(sync.bytes, broken);
      final async = await sanitizeImageMetadataWithResult(broken);
      expect(async.failed, isTrue);
      expect(async.bytes, broken);
    });

    test('破損 JPEG（APP1 Exif 付き）は failed=true で元バイトを返す', () async {
      final broken = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE1, 0x00, 0xFF]);
      final sync = stripImageMetadataKeepingOrientationWithResult(broken);
      expect(sync.failed, isTrue);
      expect(sync.bytes, broken);

      final async = await sanitizeImageMetadataWithResult(broken);
      expect(async.failed, isTrue);
      expect(async.bytes, broken);
      expect(await sanitizeImageMetadata(broken), broken);
      expect(stripImageMetadataKeepingOrientation(broken), broken);
    });

    test('破損 PNG / WebP も failed=true になる', () async {
      final badPng = Uint8List.fromList([
        0x89,
        0x50,
        0x4E,
        0x47,
        0x0D,
        0x0A,
        0x1A,
        0x0A,
        0xFF,
        0xFF,
        0xFF,
        0xFF,
      ]);
      final pngResult = await sanitizeImageMetadataWithResult(badPng);
      expect(pngResult.failed, isTrue);
      expect(pngResult.bytes, badPng);

      final badWebp = Uint8List.fromList([
        0x52,
        0x49,
        0x46,
        0x46,
        0xFF,
        0xFF,
        0xFF,
        0x7F,
        0x57,
        0x45,
        0x42,
        0x50,
      ]);
      final webpResult = await sanitizeImageMetadataWithResult(badWebp);
      expect(webpResult.failed, isTrue);
      expect(webpResult.bytes, badWebp);
    });

    test('非対応画像（テキスト・PDF・HEIC）は failed=false で元バイトを返す', () async {
      final inputs = <Uint8List>[
        Uint8List(0),
        Uint8List.fromList(utf8.encode('plain text file')),
        Uint8List.fromList(ascii.encode('%PDF-1.7\n...')),
        _fixture('sample_with_gps.heic'),
      ];
      for (final input in inputs) {
        final sync = stripImageMetadataKeepingOrientationWithResult(input);
        expect(sync.failed, isFalse);
        expect(sync.bytes, input);
        final async = await sanitizeImageMetadataWithResult(input);
        expect(async.failed, isFalse);
        expect(async.bytes, input);
      }
    });

    test('正常な JPEG / PNG / WebP は failed=false で除去結果を返す', () async {
      for (final name in [
        'sample_exif_gps_orient6.jpg',
        'sample_exif_orient3.png',
        'sample_exif_orient8.webp',
      ]) {
        final bytes = _fixture(name);
        final sync = stripImageMetadataKeepingOrientationWithResult(bytes);
        expect(sync.failed, isFalse);
        expect(sync.bytes, stripImageMetadataKeepingOrientation(bytes));
        final async = await sanitizeImageMetadataWithResult(bytes);
        expect(async.failed, isFalse);
        expect(async.bytes, sync.bytes);
      }
    });
  });
}
