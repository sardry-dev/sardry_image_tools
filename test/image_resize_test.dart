// 静止画自動リサイズのユニットテスト。

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:sardry_image_tools/sardry_image_tools.dart';

enum _TestFormat { jpeg, png, webp }

img.Image _makeImage(int width, int height) {
  final image = img.Image(width: width, height: height);
  img.fill(image, color: img.ColorRgba8(120, 180, 220, 255));
  return image;
}

img.Image _makeTransparentImage(int width, int height) {
  final image = img.Image(width: width, height: height, numChannels: 4);
  image.clear(img.ColorRgba8(0, 0, 0, 0));
  img.fillRect(
    image,
    x1: 0,
    y1: 0,
    x2: width ~/ 2,
    y2: height - 1,
    color: img.ColorRgba8(255, 0, 0, 255),
  );
  return image;
}

Uint8List _encode(_TestFormat format, img.Image image) {
  switch (format) {
    case _TestFormat.jpeg:
      return img.encodeJpg(image, quality: 85);
    case _TestFormat.png:
      return img.encodePng(image);
    case _TestFormat.webp:
      return img.encodeWebP(image, lossless: false, quality: 85);
  }
}

void _expectFormat(Uint8List bytes, _TestFormat format) {
  switch (format) {
    case _TestFormat.jpeg:
      expect(bytes.sublist(0, 3), [0xFF, 0xD8, 0xFF]);
    case _TestFormat.png:
      expect(bytes.sublist(0, 8), [
        0x89,
        0x50,
        0x4E,
        0x47,
        0x0D,
        0x0A,
        0x1A,
        0x0A,
      ]);
    case _TestFormat.webp:
      expect(ascii.decode(bytes.sublist(0, 4)), 'RIFF');
      expect(ascii.decode(bytes.sublist(8, 12)), 'WEBP');
  }
}

Uint8List _fixture(String name) =>
    File('test/fixtures/$name').readAsBytesSync();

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

int _readU32BE(Uint8List b, int o) =>
    ((b[o] << 24) | (b[o + 1] << 16) | (b[o + 2] << 8) | b[o + 3]) & 0xFFFFFFFF;

int _readU32LE(Uint8List b, int o) =>
    (b[o] | (b[o + 1] << 8) | (b[o + 2] << 16) | (b[o + 3] << 24)) & 0xFFFFFFFF;

void _writeU32LE(Uint8List b, int o, int v) {
  b[o] = v & 0xFF;
  b[o + 1] = (v >> 8) & 0xFF;
  b[o + 2] = (v >> 16) & 0xFF;
  b[o + 3] = (v >> 24) & 0xFF;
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

Uint8List _insertPngChunkAfterIhdr(Uint8List png, String type, List<int> data) {
  final out = BytesBuilder(copy: false)..add(png.sublist(0, 8));
  var pos = 8;
  while (pos < png.length) {
    final length = _readU32BE(png, pos);
    final end = pos + 12 + length;
    final chunkType = ascii.decode(png.sublist(pos + 4, pos + 8));
    out.add(Uint8List.sublistView(png, pos, end));
    if (chunkType == 'IHDR') {
      out.add(_pngChunk(type, data));
    }
    pos = end;
  }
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
  while (pos + 8 <= bytes.length) {
    final fourcc = ascii.decode(bytes.sublist(pos, pos + 4));
    final size = _readU32LE(bytes, pos + 4);
    final data = Uint8List.sublistView(bytes, pos + 8, pos + 8 + size);
    chunks.add(_WebpChunk(fourcc, data));
    pos += 8 + size + (size & 1);
  }
  return chunks;
}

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
  _writeU32LE(out, 4, bodyBytes.length);
  out.setRange(8, out.length, bodyBytes);
  return out;
}

Uint8List _withWebpAnimChunk(Uint8List webp) {
  final chunks = _parseWebp(webp);
  return _buildWebp([
    _WebpChunk('ANIM', Uint8List.fromList([0, 0, 0, 0, 0, 0])),
    ...chunks,
  ]);
}

Uint8List _withWebpVp8xAnimationFlag(Uint8List webp, int width, int height) {
  final payload = Uint8List(10);
  payload[0] = 0x02; // animation flag
  final w = width - 1;
  payload[4] = w & 0xFF;
  payload[5] = (w >> 8) & 0xFF;
  payload[6] = (w >> 16) & 0xFF;
  final h = height - 1;
  payload[7] = h & 0xFF;
  payload[8] = (h >> 8) & 0xFF;
  payload[9] = (h >> 16) & 0xFF;
  final chunks = _parseWebp(webp)
      .where((chunk) => chunk.fourcc != 'VP8X')
      .toList();
  return _buildWebp([_WebpChunk('VP8X', payload), ...chunks]);
}

void _writeU32BE(Uint8List b, int o, int v) {
  b[o] = (v >> 24) & 0xFF;
  b[o + 1] = (v >> 16) & 0xFF;
  b[o + 2] = (v >> 8) & 0xFF;
  b[o + 3] = v & 0xFF;
}

Uint8List _tiffOrientation(int orientation) {
  final b = Uint8List(26);
  b.setRange(0, 8, const [0x4D, 0x4D, 0x00, 0x2A, 0, 0, 0, 8]);
  b[8] = 0;
  b[9] = 1;
  b.setRange(10, 12, const [0x01, 0x12]);
  b.setRange(12, 14, const [0x00, 0x03]);
  b.setRange(14, 18, const [0, 0, 0, 1]);
  b.setRange(18, 20, [0, orientation & 0xFF]);
  return b;
}

const _exifPrefixBytes = [0x45, 0x78, 0x69, 0x66, 0x00, 0x00];

Uint8List _injectPngExif(Uint8List png, List<int> payload) =>
    _insertPngChunkAfterIhdr(png, 'eXIf', payload);

Uint8List _injectWebpExif(Uint8List webp, List<int> payload) {
  final chunks = _parseWebp(webp);
  return _buildWebp([
    ...chunks,
    _WebpChunk('EXIF', Uint8List.fromList(payload)),
  ]);
}

Uint8List _injectJpegOrientation(Uint8List jpeg, int orientation) {
  final exif = img.ExifData()..imageIfd.orientation = orientation;
  final injected = img.injectJpgExif(jpeg, exif);
  expect(injected, isNotNull);
  return injected!;
}

Uint8List _encodeWithOrientation(
  _TestFormat format,
  img.Image image,
  int orientation, {
  bool exifPrefix = false,
}) {
  final base = _encode(format, image);
  final tiff = _tiffOrientation(orientation);
  final payload = exifPrefix ? [..._exifPrefixBytes, ...tiff] : tiff;
  switch (format) {
    case _TestFormat.jpeg:
      return _injectJpegOrientation(base, orientation);
    case _TestFormat.png:
      return _injectPngExif(base, payload);
    case _TestFormat.webp:
      return _injectWebpExif(base, payload);
  }
}

img.Image _makeOrientationSource() {
  const width = 200;
  const height = 100;
  final image = img.Image(width: width, height: height);
  img.fillRect(
    image,
    x1: 0,
    y1: 0,
    x2: width ~/ 2 - 1,
    y2: height ~/ 2 - 1,
    color: img.ColorRgba8(255, 0, 0, 255),
  );
  img.fillRect(
    image,
    x1: width ~/ 2,
    y1: 0,
    x2: width - 1,
    y2: height ~/ 2 - 1,
    color: img.ColorRgba8(0, 255, 0, 255),
  );
  img.fillRect(
    image,
    x1: 0,
    y1: height ~/ 2,
    x2: width ~/ 2 - 1,
    y2: height - 1,
    color: img.ColorRgba8(0, 0, 255, 255),
  );
  img.fillRect(
    image,
    x1: width ~/ 2,
    y1: height ~/ 2,
    x2: width - 1,
    y2: height - 1,
    color: img.ColorRgba8(255, 255, 0, 255),
  );
  return image;
}

const _orientationColors = <int, List<(int, int, int)>>{
  1: [(255, 0, 0), (0, 255, 0), (0, 0, 255), (255, 255, 0)],
  2: [(0, 255, 0), (255, 0, 0), (255, 255, 0), (0, 0, 255)],
  3: [(255, 255, 0), (0, 0, 255), (0, 255, 0), (255, 0, 0)],
  4: [(0, 0, 255), (255, 255, 0), (255, 0, 0), (0, 255, 0)],
  5: [(255, 0, 0), (0, 0, 255), (0, 255, 0), (255, 255, 0)],
  6: [(0, 0, 255), (255, 0, 0), (255, 255, 0), (0, 255, 0)],
  7: [(255, 255, 0), (0, 255, 0), (0, 0, 255), (255, 0, 0)],
  8: [(0, 255, 0), (255, 255, 0), (255, 0, 0), (0, 0, 255)],
};

void _expectPixelNear(
  img.Image image,
  int x,
  int y,
  (int, int, int) expected,
  int tolerance, {
  required String reason,
}) {
  final pixel = image.getPixel(x, y);
  expect(pixel.r, closeTo(expected.$1, tolerance), reason: '$reason r');
  expect(pixel.g, closeTo(expected.$2, tolerance), reason: '$reason g');
  expect(pixel.b, closeTo(expected.$3, tolerance), reason: '$reason b');
}

int _countBytes(List<int> haystack, List<int> needle) {
  var count = 0;
  for (var i = 0; i + needle.length <= haystack.length; i++) {
    var matched = true;
    for (var j = 0; j < needle.length; j++) {
      if (haystack[i + j] != needle[j]) {
        matched = false;
        break;
      }
    }
    if (matched) count++;
  }
  return count;
}

bool _hasJpegRestartMarker(Uint8List bytes) {
  for (var i = 0; i + 1 < bytes.length; i++) {
    if (bytes[i] == 0xFF && bytes[i + 1] >= 0xD0 && bytes[i + 1] <= 0xD7) {
      return true;
    }
  }
  return false;
}

List<String> _pngChunkTypes(Uint8List bytes) {
  final types = <String>[];
  var pos = 8;
  while (pos + 12 <= bytes.length) {
    final length = _readU32BE(bytes, pos);
    if (length > bytes.length - pos - 12) break;
    types.add(ascii.decode(bytes.sublist(pos + 4, pos + 8)));
    pos += 12 + length;
  }
  return types;
}

Uint8List _corruptPngChunkCrc(Uint8List png, String targetType) {
  final out = Uint8List.fromList(png);
  var pos = 8;
  while (pos + 12 <= out.length) {
    final length = _readU32BE(out, pos);
    final type = ascii.decode(out.sublist(pos + 4, pos + 8));
    if (type == targetType) {
      out[pos + 8 + length] ^= 0xFF;
      return out;
    }
    pos += 12 + length;
  }
  throw StateError('PNG chunk $targetType not found');
}

Uint8List _buildHugePngHeader() {
  final out = BytesBuilder(copy: false)
    ..add(const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  final ihdr = Uint8List(13);
  _writeU32BE(ihdr, 0, 0x7FFFFFFF);
  _writeU32BE(ihdr, 4, 0x7FFFFFFF);
  ihdr[8] = 8; // bit depth
  ihdr[9] = 2; // color type: RGB
  out
    ..add(_pngChunk('IHDR', ihdr))
    ..add(_pngChunk('IEND', const []));
  return out.toBytes();
}

void main() {
  group('リサイズ実行', () {
    test('3000x1500 の JPEG / PNG / WebP を長辺 2048px に縮小する', () async {
      for (final format in _TestFormat.values) {
        final input = _encode(format, _makeImage(3000, 1500));
        final result = await resizeImageIfExceeds(input);

        expect(result.resized, isTrue, reason: '$format');
        expect(result.width, 2048);
        expect(result.height, 1024);
        expect(result.bytes, isNot(equals(input)));
        _expectFormat(result.bytes, format);

        final decoded = img.decodeImage(result.bytes);
        expect(decoded, isNotNull, reason: '$format');
        expect(decoded!.width, 2048);
        expect(decoded.height, 1024);
      }
    });

    test('1200x2600 の JPEG / PNG / WebP を長辺 2048px に縮小する', () {
      for (final format in _TestFormat.values) {
        final input = _encode(format, _makeImage(1200, 2600));
        final result = resizeImageIfExceedsSync(input);

        expect(result.resized, isTrue, reason: '$format');
        expect(result.width, 945);
        expect(result.height, 2048);
        _expectFormat(result.bytes, format);

        final decoded = img.decodeImage(result.bytes);
        expect(decoded, isNotNull, reason: '$format');
        expect(decoded!.width, 945);
        expect(decoded.height, 2048);
      }
    });

    test('EXIF Orientation 6 の JPEG を正立化して縮小し EXIF/GPS を残さない', () {
      final base = _encode(_TestFormat.jpeg, _makeImage(3000, 1500));
      final exif = img.decodeJpgExif(_fixture('sample_exif_gps_orient6.jpg'));
      expect(exif, isNotNull);
      expect(exif!.imageIfd.orientation, 6);
      final input = img.injectJpgExif(base, exif);
      expect(input, isNotNull);

      final result = resizeImageIfExceedsSync(input!);
      expect(result.resized, isTrue);
      expect(result.width, 1024);
      expect(result.height, 2048);

      final decoded = img.decodeImage(result.bytes);
      expect(decoded, isNotNull);
      expect(decoded!.width, 1024);
      expect(decoded.height, 2048);

      final outputExif = img.decodeJpgExif(result.bytes);
      expect(outputExif == null || outputExif.isEmpty, isTrue);
      final text = latin1.decode(result.bytes, allowInvalid: true);
      expect(text, isNot(contains('SardryCam')));
      expect(text, isNot(contains('Sardry Secret')));
    });

    test('透過 PNG / WebP のアルファチャンネルを保持する', () {
      for (final format in [_TestFormat.png, _TestFormat.webp]) {
        final input = _encode(format, _makeTransparentImage(2100, 100));
        final result = resizeImageIfExceedsSync(input);
        expect(result.resized, isTrue, reason: '$format');

        final decoded = img.decodeImage(result.bytes);
        expect(decoded, isNotNull, reason: '$format');
        expect(decoded!.numChannels, 4, reason: '$format');
        expect(
          decoded.getPixel(10, decoded.height ~/ 2).a,
          greaterThan(200),
          reason: '$format',
        );
        expect(
          decoded.getPixel(decoded.width - 10, decoded.height ~/ 2).a,
          0,
          reason: '$format',
        );
      }
    });
  });

  group('リサイズ不要・境界値', () {
    test('2048px 以下は拡大も再圧縮もせず元バイト列を返す', () async {
      const sizes = [(2048, 2048), (2048, 1000), (100, 100)];
      for (final format in _TestFormat.values) {
        for (final (width, height) in sizes) {
          final input = _encode(format, _makeImage(width, height));
          final sync = resizeImageIfExceedsSync(input);
          expect(sync.resized, isFalse, reason: '$format ${width}x$height');
          expect(identical(sync.bytes, input), isTrue);
          expect(sync.bytes, equals(input));
          expect(sync.width, width);
          expect(sync.height, height);

          final asyncResult = await resizeImageIfExceeds(input);
          expect(
            asyncResult.resized,
            isFalse,
            reason: '$format ${width}x$height',
          );
          expect(identical(asyncResult.bytes, input), isTrue);
          expect(asyncResult.bytes, equals(input));
          expect(asyncResult.width, width);
          expect(asyncResult.height, height);
        }
      }
    });

    test('maxDimension <= 0 は ArgumentError を投げる', () async {
      final input = _encode(_TestFormat.jpeg, _makeImage(100, 100));
      expect(
        () => resizeImageIfExceedsSync(input, maxDimension: 0),
        throwsArgumentError,
      );
      expect(
        () => resizeImageIfExceedsSync(input, maxDimension: -1),
        throwsArgumentError,
      );
      await expectLater(
        resizeImageIfExceeds(input, maxDimension: 0),
        throwsArgumentError,
      );
    });
  });

  group('スキップ・フォールバック', () {
    test('APNG は acTL チャンクを検出してスキップする', () async {
      final png = _encode(_TestFormat.png, _makeImage(2100, 100));
      final apng = _insertPngChunkAfterIhdr(png, 'acTL', [
        0,
        0,
        0,
        2,
        0,
        0,
        0,
        0,
      ]);
      final result = await resizeImageIfExceeds(apng);
      expect(result.resized, isFalse);
      expect(identical(result.bytes, apng), isTrue);
    });

    test('アニメーション WebP（ANIM チャンク）をスキップする', () {
      final webp = _encode(_TestFormat.webp, _makeImage(2100, 100));
      final animated = _withWebpAnimChunk(webp);
      final result = resizeImageIfExceedsSync(animated);
      expect(result.resized, isFalse);
      expect(identical(result.bytes, animated), isTrue);
    });

    test('アニメーション WebP（VP8X アニメフラグ）をスキップする', () async {
      final webp = _encode(_TestFormat.webp, _makeImage(2100, 100));
      final animated = _withWebpVp8xAnimationFlag(webp, 2100, 100);
      final result = await resizeImageIfExceeds(animated);
      expect(result.resized, isFalse);
      expect(identical(result.bytes, animated), isTrue);
    });

    test('GIF・未変換 HEIC・非画像・空バイト列は元バイト列を返す', () async {
      final gif = img.encodeGif(_makeImage(2100, 100));
      final heic = _fixture('sample_with_gps.heic');
      final text = Uint8List.fromList(utf8.encode('not an image'));
      final empty = Uint8List(0);
      final random = Uint8List.fromList(
        List.generate(64, (i) => (i * 37) & 0xFF),
      );

      for (final input in [gif, heic, text, empty, random]) {
        final sync = resizeImageIfExceedsSync(input);
        expect(sync.resized, isFalse);
        expect(identical(sync.bytes, input), isTrue);

        final asyncResult = await resizeImageIfExceeds(input);
        expect(asyncResult.resized, isFalse);
        expect(identical(asyncResult.bytes, input), isTrue);
      }
    });

    test('破損データは安全に元バイト列を返す', () async {
      final jpeg = _encode(_TestFormat.jpeg, _makeImage(3000, 1500));
      final truncatedJpeg = Uint8List.sublistView(jpeg, 0, jpeg.length ~/ 2);
      final badJpeg = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 0x00]);
      final png = _encode(_TestFormat.png, _makeImage(100, 100));
      final truncatedPng = Uint8List.sublistView(png, 0, 20);

      for (final input in [truncatedJpeg, badJpeg, truncatedPng]) {
        final sync = resizeImageIfExceedsSync(input);
        expect(sync.resized, isFalse);
        expect(identical(sync.bytes, input), isTrue);

        final warnings = <String>[];
        final asyncResult = await resizeImageIfExceeds(
          input,
          onWarning: (message, [error, stackTrace]) {
            warnings.add(message);
          },
        );
        expect(asyncResult.resized, isFalse);
        expect(identical(asyncResult.bytes, input), isTrue);
        expect(warnings, isNotEmpty);
      }
    });

    test('maxPixels 超過時はスキップし非同期版で onWarning を呼ぶ', () async {
      final input = _encode(_TestFormat.jpeg, _makeImage(3000, 1500));
      final warnings = <String>[];

      final sync = resizeImageIfExceedsSync(input, maxPixels: 1000);
      expect(sync.resized, isFalse);
      expect(identical(sync.bytes, input), isTrue);

      final result = await resizeImageIfExceeds(
        input,
        maxPixels: 1000,
        onWarning: (message, [error, stackTrace]) {
          warnings.add(message);
        },
      );
      expect(result.resized, isFalse);
      expect(identical(result.bytes, input), isTrue);
      expect(warnings, hasLength(1));
    });
  });

  group('プログレッシブ・リスタート JPEG', () {
    test('プログレッシブ JPEG をリサイズできる', () {
      final input = _fixture('sample_progressive.jpg');
      expect(_countBytes(input, const [0xFF, 0xDA]), greaterThan(1));

      final result = resizeImageIfExceedsSync(input);
      expect(result.resized, isTrue);
      expect(result.width, 2048);
      expect(result.height, 98);
      _expectFormat(result.bytes, _TestFormat.jpeg);

      final decoded = img.decodeImage(result.bytes);
      expect(decoded, isNotNull);
      expect(decoded!.width, 2048);
      expect(decoded.height, 98);
    });

    test('リスタートマーカーと FF00 を含む JPEG をリサイズできる', () async {
      final input = _fixture('sample_restart.jpg');
      expect(_hasJpegRestartMarker(input), isTrue);
      expect(_countBytes(input, const [0xFF, 0x00]), greaterThan(0));

      final result = await resizeImageIfExceeds(input);
      expect(result.resized, isTrue);
      expect(result.width, 2048);
      expect(result.height, 98);
      _expectFormat(result.bytes, _TestFormat.jpeg);

      final decoded = img.decodeImage(result.bytes);
      expect(decoded, isNotNull);
      expect(decoded!.width, 2048);
      expect(decoded.height, 98);
    });

    test('途中で切れたプログレッシブ JPEG は元バイト列を返し非同期版で警告される', () async {
      final full = _fixture('sample_progressive.jpg');
      final truncated = Uint8List.sublistView(full, 0, full.length * 3 ~/ 5);
      expect(_countBytes(truncated, const [0xFF, 0xDA]), greaterThan(0));

      final sync = resizeImageIfExceedsSync(truncated);
      expect(sync.resized, isFalse);
      expect(identical(sync.bytes, truncated), isTrue);

      final warnings = <String>[];
      final result = await resizeImageIfExceeds(
        truncated,
        onWarning: (message, [error, stackTrace]) {
          warnings.add(message);
        },
      );
      expect(result.resized, isFalse);
      expect(identical(result.bytes, truncated), isTrue);
      expect(warnings, isNotEmpty);
    });
  });

  group('EXIF Orientation', () {
    test('JPEG / PNG / WebP の Orientation 1..8 を正立化してリサイズする', () {
      final source = _makeOrientationSource();
      for (final format in _TestFormat.values) {
        for (var orientation = 1; orientation <= 8; orientation++) {
          final input = _encodeWithOrientation(format, source, orientation);
          final result = resizeImageIfExceedsSync(input, maxDimension: 100);
          final expectedWidth = orientation >= 5 ? 50 : 100;
          final expectedHeight = orientation >= 5 ? 100 : 50;
          final reason = '$format orientation=$orientation';

          expect(result.resized, isTrue, reason: reason);
          expect(result.width, expectedWidth, reason: reason);
          expect(result.height, expectedHeight, reason: reason);

          final decoded = img.decodeImage(result.bytes);
          expect(decoded, isNotNull, reason: reason);
          expect(decoded!.width, expectedWidth, reason: reason);
          expect(decoded.height, expectedHeight, reason: reason);

          final colors = _orientationColors[orientation]!;
          final tolerance = format == _TestFormat.png ? 2 : 80;
          final w = decoded.width;
          final h = decoded.height;
          final samplePoints = [
            (w ~/ 4, h ~/ 4),
            (w * 3 ~/ 4, h ~/ 4),
            (w ~/ 4, h * 3 ~/ 4),
            (w * 3 ~/ 4, h * 3 ~/ 4),
          ];
          for (var i = 0; i < 4; i++) {
            _expectPixelNear(
              decoded,
              samplePoints[i].$1,
              samplePoints[i].$2,
              colors[i],
              tolerance,
              reason: '$reason quadrant=$i',
            );
          }
        }
      }
    });

    test('未リサイズ時も Orientation 5..8 は正立後の幅高さを返す', () async {
      final source = _makeOrientationSource();
      for (final format in _TestFormat.values) {
        for (var orientation = 1; orientation <= 8; orientation++) {
          final input = _encodeWithOrientation(format, source, orientation);
          final expectedWidth = orientation >= 5 ? 100 : 200;
          final expectedHeight = orientation >= 5 ? 200 : 100;
          final reason = '$format orientation=$orientation';

          final sync = resizeImageIfExceedsSync(input);
          expect(sync.resized, isFalse, reason: reason);
          expect(identical(sync.bytes, input), isTrue, reason: reason);
          expect(sync.width, expectedWidth, reason: reason);
          expect(sync.height, expectedHeight, reason: reason);

          final warnings = <String>[];
          final asyncResult = await resizeImageIfExceeds(
            input,
            onWarning: (message, [error, stackTrace]) {
              warnings.add(message);
            },
          );
          expect(asyncResult.resized, isFalse, reason: reason);
          expect(identical(asyncResult.bytes, input), isTrue, reason: reason);
          expect(asyncResult.width, expectedWidth, reason: reason);
          expect(asyncResult.height, expectedHeight, reason: reason);
          expect(warnings, isEmpty, reason: reason);
        }
      }
    });

    test('PNG の eXIf は Exif\\0\\0 プレフィックス付きでも Orientation を読む', () {
      final input = _encodeWithOrientation(
        _TestFormat.png,
        _makeOrientationSource(),
        6,
        exifPrefix: true,
      );
      final result = resizeImageIfExceedsSync(input, maxDimension: 100);
      expect(result.resized, isTrue);
      expect(result.width, 50);
      expect(result.height, 100);
    });

    test('不正な PNG eXIf は例外にせず無視してリサイズする', () {
      final base = _encode(_TestFormat.png, _makeOrientationSource());
      final malformedPayloads = <List<int>>[
        [0x4D, 0x4D, 0x00, 0x2A, 0xFF, 0xFF, 0xFF, 0xFF],
        [0x4D, 0x4D, 0x00, 0x2A, 0x00, 0x00, 0x00, 0x08, 0xFF, 0xFF],
        [..._exifPrefixBytes, 0x4D, 0x4D],
        [0x00, 0x01, 0x02],
      ];
      for (final payload in malformedPayloads) {
        final input = _injectPngExif(base, payload);
        final result = resizeImageIfExceedsSync(input, maxDimension: 100);
        expect(result.resized, isTrue);
        expect(result.width, 100);
        expect(result.height, 50);
        expect(img.decodeImage(result.bytes), isNotNull);
      }
    });
  });

  group('極端な縦横比・品質・ロスレス WebP', () {
    test('極端な縦横比でも短辺を最低 1px に保つ', () {
      const cases = [(5000, 1, 100, 1), (1, 5000, 1, 100)];
      for (final format in _TestFormat.values) {
        for (final (width, height, expectedWidth, expectedHeight) in cases) {
          final input = _encode(format, _makeImage(width, height));
          final result = resizeImageIfExceedsSync(input, maxDimension: 100);
          final reason = '$format ${width}x$height';

          expect(result.resized, isTrue, reason: reason);
          expect(result.width, expectedWidth, reason: reason);
          expect(result.height, expectedHeight, reason: reason);

          final decoded = img.decodeImage(result.bytes);
          expect(decoded, isNotNull, reason: reason);
          expect(decoded!.width, expectedWidth, reason: reason);
          expect(decoded.height, expectedHeight, reason: reason);
        }
      }
    });

    test('ロスレス WebP 入力をリサイズできる', () async {
      final input = img.encodeWebP(_makeImage(2100, 100), lossless: true);
      final sync = resizeImageIfExceedsSync(input);
      expect(sync.resized, isTrue);
      expect(sync.width, 2048);
      expect(sync.height, 98);
      expect(img.decodeImage(sync.bytes)!.width, 2048);

      final asyncResult = await resizeImageIfExceeds(input);
      expect(asyncResult.resized, isTrue);
      expect(asyncResult.width, 2048);
      expect(asyncResult.height, 98);
    });

    test('quality は 1..100 に clamp され範囲外でも落ちない', () async {
      for (final format in _TestFormat.values) {
        final input = _encode(format, _makeImage(200, 100));
        for (final quality in [-5, 0, 101, 1000]) {
          final result = resizeImageIfExceedsSync(
            input,
            maxDimension: 100,
            quality: quality,
          );
          final reason = '$format quality=$quality';
          expect(result.resized, isTrue, reason: reason);
          expect(result.width, 100, reason: reason);
          expect(result.height, 50, reason: reason);
          expect(img.decodeImage(result.bytes), isNotNull, reason: reason);
        }
      }
      final asyncResult = await resizeImageIfExceeds(
        _encode(_TestFormat.jpeg, _makeImage(200, 100)),
        maxDimension: 100,
        quality: 0,
      );
      expect(asyncResult.resized, isTrue);
    });
  });

  group('メタデータ除去', () {
    test('PNG の EXIF / tEXt / iTXt と秘密文字列を再エンコード後に残さない', () {
      final fixture = _fixture('sample_exif_orient3.png');
      final fixtureResult = resizeImageIfExceedsSync(fixture, maxDimension: 16);
      expect(fixtureResult.resized, isTrue);
      expect(fixtureResult.width, 16);
      expect(fixtureResult.height, 12);
      final fixtureText = latin1.decode(
        fixtureResult.bytes,
        allowInvalid: true,
      );
      for (final secret in [
        'Sardry Secret Png Text',
        'Sardry Secret iTXt',
        'SardryCam',
      ]) {
        expect(fixtureText, isNot(contains(secret)), reason: secret);
      }
      final fixtureTypes = _pngChunkTypes(fixtureResult.bytes);
      expect(fixtureTypes, isNot(contains('eXIf')));
      expect(fixtureTypes, isNot(contains('tEXt')));
      expect(fixtureTypes, isNot(contains('iTXt')));

      final base = _encode(_TestFormat.png, _makeImage(200, 100));
      final withText = _insertPngChunkAfterIhdr(base, 'tEXt', [
        ...ascii.encode('Comment'),
        0,
        ...ascii.encode('PNG secret tEXt'),
      ]);
      final withTexts = _insertPngChunkAfterIhdr(withText, 'iTXt', [
        ...ascii.encode('Description'),
        0,
        0,
        0,
        0,
        0,
        ...ascii.encode('PNG secret iTXt'),
      ]);
      final result = resizeImageIfExceedsSync(withTexts, maxDimension: 100);
      expect(result.resized, isTrue);
      final text = latin1.decode(result.bytes, allowInvalid: true);
      expect(text, isNot(contains('PNG secret tEXt')));
      expect(text, isNot(contains('PNG secret iTXt')));
      final types = _pngChunkTypes(result.bytes);
      expect(types, isNot(contains('tEXt')));
      expect(types, isNot(contains('iTXt')));
      expect(types, isNot(contains('eXIf')));
    });

    test('WebP の EXIF / XMP と秘密文字列を再エンコード後に残さない', () {
      final input = _fixture('sample_exif_orient8.webp');
      final result = resizeImageIfExceedsSync(input, maxDimension: 16);
      expect(result.resized, isTrue);
      expect(result.width, 12);
      expect(result.height, 16);

      final decoded = img.decodeImage(result.bytes);
      expect(decoded, isNotNull);
      expect(decoded!.width, 12);
      expect(decoded.height, 16);

      final chunks = _parseWebp(result.bytes);
      expect(chunks.map((chunk) => chunk.fourcc), isNot(contains('EXIF')));
      expect(chunks.map((chunk) => chunk.fourcc), isNot(contains('XMP ')));
      for (final chunk in chunks.where((c) => c.fourcc == 'VP8X')) {
        if (chunk.data.isNotEmpty) {
          expect(chunk.data[0] & 0x0C, 0);
        }
      }
      final text = latin1.decode(result.bytes, allowInvalid: true);
      expect(text, isNot(contains('SardryCam')));
      expect(text, isNot(contains('Sardry Secret Xmp Creator')));
    });
  });

  group('maxPixels と破損データ', () {
    test('maxPixels <= 0 は kind 検出前に ArgumentError を投げる', () async {
      final nonImage = Uint8List.fromList(utf8.encode('not an image'));
      final png = _encode(_TestFormat.png, _makeImage(10, 10));
      for (final input in [nonImage, png]) {
        expect(
          () => resizeImageIfExceedsSync(input, maxPixels: 0),
          throwsArgumentError,
        );
        expect(
          () => resizeImageIfExceedsSync(input, maxPixels: -1),
          throwsArgumentError,
        );
        await expectLater(
          resizeImageIfExceeds(input, maxPixels: 0),
          throwsArgumentError,
        );
        await expectLater(
          resizeImageIfExceeds(input, maxPixels: -1),
          throwsArgumentError,
        );
      }
    });

    test('リサイズ不要な小画像は maxPixels が低くても警告せず元を返す', () async {
      final input = _encode(_TestFormat.png, _makeImage(100, 100));
      final sync = resizeImageIfExceedsSync(input, maxPixels: 10);
      expect(sync.resized, isFalse);
      expect(identical(sync.bytes, input), isTrue);
      expect(sync.width, 100);
      expect(sync.height, 100);

      final warnings = <String>[];
      final result = await resizeImageIfExceeds(
        input,
        maxPixels: 10,
        onWarning: (message, [error, stackTrace]) {
          warnings.add(message);
        },
      );
      expect(result.resized, isFalse);
      expect(identical(result.bytes, input), isTrue);
      expect(result.width, 100);
      expect(result.height, 100);
      expect(warnings, isEmpty);
    });

    test('width*height == maxPixels ちょうどは超過扱いしない', () async {
      final input = _encode(_TestFormat.png, _makeImage(2100, 100));
      final sync = resizeImageIfExceedsSync(
        input,
        maxDimension: 2048,
        maxPixels: 210000,
      );
      expect(sync.resized, isTrue);
      expect(sync.width, 2048);

      final warnings = <String>[];
      final result = await resizeImageIfExceeds(
        input,
        maxDimension: 2048,
        maxPixels: 210000,
        onWarning: (message, [error, stackTrace]) {
          warnings.add(message);
        },
      );
      expect(result.resized, isTrue);
      expect(result.width, 2048);
      expect(warnings, isEmpty);
    });

    test('巨大寸法 PNG ヘッダはデコードせず maxPixels 超過でスキップし警告する', () async {
      final input = _buildHugePngHeader();
      final sync = resizeImageIfExceedsSync(input);
      expect(sync.resized, isFalse);
      expect(identical(sync.bytes, input), isTrue);

      final warnings = <String>[];
      final result = await resizeImageIfExceeds(
        input,
        onWarning: (message, [error, stackTrace]) {
          warnings.add(message);
        },
      );
      expect(result.resized, isFalse);
      expect(identical(result.bytes, input), isTrue);
      expect(warnings, hasLength(1));
    });

    test('既定上限を超える maxPixels 指定でも小画像は失敗しない', () async {
      final input = _encode(_TestFormat.jpeg, _makeImage(2100, 100));
      final sync = resizeImageIfExceedsSync(input, maxPixels: (1 << 28) + 1);
      expect(sync.resized, isTrue);
      expect(sync.width, 2048);

      final result = await resizeImageIfExceeds(
        input,
        maxPixels: (1 << 28) + 1,
      );
      expect(result.resized, isTrue);
      expect(result.width, 2048);
    });

    test('破損 WebP・CRC 破損 PNG は安全に元バイト列を返し非同期版で警告する', () async {
      final webp = _encode(_TestFormat.webp, _makeImage(2100, 100));
      final truncatedWebp = Uint8List.sublistView(webp, 0, webp.length ~/ 2);
      final badRiffSize = Uint8List.fromList(webp);
      _writeU32LE(badRiffSize, 4, 0xFFFFFFFF);
      final badChunkSize = Uint8List.fromList(webp);
      _writeU32LE(badChunkSize, 16, 0x7FFFFFFF);

      final png = _encode(_TestFormat.png, _makeImage(2100, 100));
      final badIhdrCrc = _corruptPngChunkCrc(png, 'IHDR');
      final badIdatCrc = _corruptPngChunkCrc(png, 'IDAT');
      final truncatedPng = Uint8List.sublistView(png, 0, png.length ~/ 2);

      final cases = <(String, Uint8List)>[
        ('truncated webp', truncatedWebp),
        ('bad riff size', badRiffSize),
        ('bad chunk size', badChunkSize),
        ('bad ihdr crc', badIhdrCrc),
        ('bad idat crc', badIdatCrc),
        ('truncated png', truncatedPng),
      ];
      for (final (name, input) in cases) {
        final sync = resizeImageIfExceedsSync(input);
        expect(sync.resized, isFalse, reason: name);
        expect(identical(sync.bytes, input), isTrue, reason: name);

        final warnings = <String>[];
        final result = await resizeImageIfExceeds(
          input,
          onWarning: (message, [error, stackTrace]) {
            warnings.add(message);
          },
        );
        expect(result.resized, isFalse, reason: name);
        expect(identical(result.bytes, input), isTrue, reason: name);
        expect(warnings, isNotEmpty, reason: name);
      }
    });
  });

  group('prepareImageForUpload WebP 変換', () {
    test('2048px 以下の JPEG / PNG を WebP に変換する', () async {
      for (final format in [_TestFormat.jpeg, _TestFormat.png]) {
        final input = _encode(format, _makeImage(200, 100));
        final results = [
          prepareImageForUploadSync(input, convertJpegAndPngToWebp: true),
          await prepareImageForUpload(input, convertJpegAndPngToWebp: true),
        ];
        for (final result in results) {
          expect(result.resized, isFalse, reason: '$format');
          expect(result.convertedToWebp, isTrue, reason: '$format');
          expect(result.width, 200, reason: '$format');
          expect(result.height, 100, reason: '$format');
          expect(identical(result.bytes, input), isFalse, reason: '$format');
          _expectFormat(result.bytes, _TestFormat.webp);

          final decoded = img.decodeImage(result.bytes);
          expect(decoded, isNotNull, reason: '$format');
          expect(decoded!.width, 200, reason: '$format');
          expect(decoded.height, 100, reason: '$format');
        }
      }
    });

    test('PNG は可逆 WebP（VP8L）に変換し透過含む全画素を保持する', () async {
      final source = img.Image(width: 64, height: 48, numChannels: 4);
      for (var y = 0; y < source.height; y++) {
        for (var x = 0; x < source.width; x++) {
          final alpha = x % 4 == 0 ? 0 : (x * 7 + y * 13) % 256;
          source.setPixelRgba(
            x,
            y,
            (x * 17) % 256,
            (y * 23) % 256,
            ((x + y) * 29) % 256,
            alpha,
          );
        }
      }
      final input = img.encodePng(source);
      final original = img.decodePng(input);
      expect(original, isNotNull);

      final results = [
        prepareImageForUploadSync(input, convertJpegAndPngToWebp: true),
        await prepareImageForUpload(input, convertJpegAndPngToWebp: true),
      ];
      for (final result in results) {
        expect(result.resized, isFalse);
        expect(result.convertedToWebp, isTrue);
        expect(result.width, 64);
        expect(result.height, 48);

        final chunks = _parseWebp(result.bytes);
        final fourccs = chunks.map((chunk) => chunk.fourcc).toList();
        expect(fourccs, contains('VP8L'));
        expect(fourccs, isNot(contains('VP8 ')));

        final decoded = img.decodeWebP(result.bytes);
        expect(decoded, isNotNull);
        expect(decoded!.width, original!.width);
        expect(decoded.height, original.height);
        expect(decoded.numChannels, 4);
        for (var y = 0; y < decoded.height; y++) {
          for (var x = 0; x < decoded.width; x++) {
            final expected = original.getPixel(x, y);
            final actual = decoded.getPixel(x, y);
            expect(
              [actual.r, actual.g, actual.b, actual.a],
              [expected.r, expected.g, expected.b, expected.a],
              reason: 'pixel ($x, $y)',
            );
          }
        }
      }
    });

    test('JPEG は非可逆 WebP（VP8）に変換する', () async {
      final input = _encode(_TestFormat.jpeg, _makeImage(200, 100));
      final results = [
        prepareImageForUploadSync(input, convertJpegAndPngToWebp: true),
        await prepareImageForUpload(input, convertJpegAndPngToWebp: true),
      ];
      for (final result in results) {
        expect(result.resized, isFalse);
        expect(result.convertedToWebp, isTrue);
        expect(result.width, 200);
        expect(result.height, 100);
        _expectFormat(result.bytes, _TestFormat.webp);

        final fourccs = _parseWebp(result.bytes)
            .map((chunk) => chunk.fourcc)
            .toList();
        expect(fourccs, contains('VP8 '));
        expect(fourccs, isNot(contains('VP8L')));

        final decoded = img.decodeImage(result.bytes);
        expect(decoded, isNotNull);
        expect(decoded!.width, 200);
        expect(decoded.height, 100);
      }
    });

    test('2048px 超の JPEG / PNG を 1 パスで 2048px 縮小＋WebP 変換する', () async {
      for (final format in [_TestFormat.jpeg, _TestFormat.png]) {
        final input = _encode(format, _makeImage(2100, 1050));
        final results = [
          prepareImageForUploadSync(input, convertJpegAndPngToWebp: true),
          await prepareImageForUpload(input, convertJpegAndPngToWebp: true),
        ];
        for (final result in results) {
          expect(result.resized, isTrue, reason: '$format');
          expect(result.convertedToWebp, isTrue, reason: '$format');
          expect(result.width, 2048, reason: '$format');
          expect(result.height, 1024, reason: '$format');
          _expectFormat(result.bytes, _TestFormat.webp);

          final fourccs = _parseWebp(result.bytes)
              .map((chunk) => chunk.fourcc)
              .toList();
          if (format == _TestFormat.png) {
            expect(fourccs, contains('VP8L'), reason: '$format');
          } else {
            expect(fourccs, contains('VP8 '), reason: '$format');
          }

          final decoded = img.decodeImage(result.bytes);
          expect(decoded, isNotNull, reason: '$format');
          expect(decoded!.width, 2048, reason: '$format');
          expect(decoded.height, 1024, reason: '$format');
        }
      }
    });

    test('maxDimension: null で 2048px 超も原寸のまま WebP 変換する', () async {
      for (final format in [_TestFormat.jpeg, _TestFormat.png]) {
        final input = _encode(format, _makeImage(2100, 1050));
        final results = [
          prepareImageForUploadSync(
            input,
            maxDimension: null,
            convertJpegAndPngToWebp: true,
          ),
          await prepareImageForUpload(
            input,
            maxDimension: null,
            convertJpegAndPngToWebp: true,
          ),
        ];
        for (final result in results) {
          expect(result.resized, isFalse, reason: '$format');
          expect(result.convertedToWebp, isTrue, reason: '$format');
          expect(result.width, 2100, reason: '$format');
          expect(result.height, 1050, reason: '$format');
          _expectFormat(result.bytes, _TestFormat.webp);

          final decoded = img.decodeImage(result.bytes);
          expect(decoded, isNotNull, reason: '$format');
          expect(decoded!.width, 2100, reason: '$format');
          expect(decoded.height, 1050, reason: '$format');
        }
      }
    });

    test('Orientation 6 の JPEG を正立化し EXIF/GPS なしの WebP に変換する', () async {
      final base = _encode(_TestFormat.jpeg, _makeOrientationSource());
      final exif = img.decodeJpgExif(_fixture('sample_exif_gps_orient6.jpg'));
      expect(exif, isNotNull);
      final injected = img.injectJpgExif(base, exif!);
      expect(injected, isNotNull);
      final input = injected!;

      final results = [
        prepareImageForUploadSync(input, convertJpegAndPngToWebp: true),
        await prepareImageForUpload(input, convertJpegAndPngToWebp: true),
      ];
      for (final result in results) {
        expect(result.resized, isFalse);
        expect(result.convertedToWebp, isTrue);
        expect(result.width, 100);
        expect(result.height, 200);

        final fourccs = _parseWebp(result.bytes)
            .map((chunk) => chunk.fourcc)
            .toList();
        expect(fourccs, isNot(contains('EXIF')));
        expect(fourccs, isNot(contains('XMP ')));

        final decoded = img.decodeImage(result.bytes);
        expect(decoded, isNotNull);
        expect(decoded!.width, 100);
        expect(decoded.height, 200);

        final colors = _orientationColors[6]!;
        final w = decoded.width;
        final h = decoded.height;
        final samplePoints = [
          (w ~/ 4, h ~/ 4),
          (w * 3 ~/ 4, h ~/ 4),
          (w ~/ 4, h * 3 ~/ 4),
          (w * 3 ~/ 4, h * 3 ~/ 4),
        ];
        for (var i = 0; i < 4; i++) {
          _expectPixelNear(
            decoded,
            samplePoints[i].$1,
            samplePoints[i].$2,
            colors[i],
            80,
            reason: 'quadrant=$i',
          );
        }

        final text = latin1.decode(result.bytes, allowInvalid: true);
        expect(text, isNot(contains('SardryCam')));
        expect(text, isNot(contains('Sardry Secret')));
      }
    });

    test('Orientation 6 とテキストを持つ PNG を正立化しメタデータなしの WebP に変換する', () async {
      var input = _encodeWithOrientation(
        _TestFormat.png,
        _makeOrientationSource(),
        6,
      );
      input = _insertPngChunkAfterIhdr(input, 'tEXt', [
        ...ascii.encode('Comment'),
        0,
        ...ascii.encode('PNG secret tEXt'),
      ]);
      input = _insertPngChunkAfterIhdr(input, 'iTXt', [
        ...ascii.encode('Description'),
        0,
        0,
        0,
        0,
        0,
        ...ascii.encode('PNG secret iTXt'),
      ]);

      final results = [
        prepareImageForUploadSync(input, convertJpegAndPngToWebp: true),
        await prepareImageForUpload(input, convertJpegAndPngToWebp: true),
      ];
      for (final result in results) {
        expect(result.resized, isFalse);
        expect(result.convertedToWebp, isTrue);
        expect(result.width, 100);
        expect(result.height, 200);

        final fourccs = _parseWebp(result.bytes)
            .map((chunk) => chunk.fourcc)
            .toList();
        expect(fourccs, contains('VP8L'));
        expect(fourccs, isNot(contains('EXIF')));
        expect(fourccs, isNot(contains('XMP ')));

        final decoded = img.decodeImage(result.bytes);
        expect(decoded, isNotNull);
        expect(decoded!.width, 100);
        expect(decoded.height, 200);

        final colors = _orientationColors[6]!;
        final w = decoded.width;
        final h = decoded.height;
        final samplePoints = [
          (w ~/ 4, h ~/ 4),
          (w * 3 ~/ 4, h ~/ 4),
          (w ~/ 4, h * 3 ~/ 4),
          (w * 3 ~/ 4, h * 3 ~/ 4),
        ];
        for (var i = 0; i < 4; i++) {
          _expectPixelNear(
            decoded,
            samplePoints[i].$1,
            samplePoints[i].$2,
            colors[i],
            2,
            reason: 'quadrant=$i',
          );
        }

        final text = latin1.decode(result.bytes, allowInvalid: true);
        expect(text, isNot(contains('PNG secret tEXt')));
        expect(text, isNot(contains('PNG secret iTXt')));
      }
    });

    test('Orientation 1..8 の JPEG / PNG を正立化して WebP に変換する', () async {
      final source = _makeOrientationSource();
      for (final format in [_TestFormat.jpeg, _TestFormat.png]) {
        for (var orientation = 1; orientation <= 8; orientation++) {
          final input = _encodeWithOrientation(format, source, orientation);
          final expectedWidth = orientation >= 5 ? 100 : 200;
          final expectedHeight = orientation >= 5 ? 200 : 100;
          final reason = '$format orientation=$orientation';
          final results = [
            prepareImageForUploadSync(input, convertJpegAndPngToWebp: true),
            if (orientation == 6)
              await prepareImageForUpload(input, convertJpegAndPngToWebp: true),
          ];
          for (final result in results) {
            expect(result.resized, isFalse, reason: reason);
            expect(result.convertedToWebp, isTrue, reason: reason);
            expect(result.width, expectedWidth, reason: reason);
            expect(result.height, expectedHeight, reason: reason);
            _expectFormat(result.bytes, _TestFormat.webp);

            final fourccs = _parseWebp(result.bytes)
                .map((chunk) => chunk.fourcc)
                .toList();
            expect(fourccs, isNot(contains('EXIF')), reason: reason);
            expect(fourccs, isNot(contains('XMP ')), reason: reason);
            if (format == _TestFormat.png) {
              expect(fourccs, contains('VP8L'), reason: reason);
              expect(fourccs, isNot(contains('VP8 ')), reason: reason);
            } else {
              expect(fourccs, contains('VP8 '), reason: reason);
              expect(fourccs, isNot(contains('VP8L')), reason: reason);
            }

            final decoded = img.decodeImage(result.bytes);
            expect(decoded, isNotNull, reason: reason);
            expect(decoded!.width, expectedWidth, reason: reason);
            expect(decoded.height, expectedHeight, reason: reason);

            final colors = _orientationColors[orientation]!;
            final tolerance = format == _TestFormat.png ? 2 : 80;
            final w = decoded.width;
            final h = decoded.height;
            final samplePoints = [
              (w ~/ 4, h ~/ 4),
              (w * 3 ~/ 4, h ~/ 4),
              (w ~/ 4, h * 3 ~/ 4),
              (w * 3 ~/ 4, h * 3 ~/ 4),
            ];
            for (var i = 0; i < 4; i++) {
              _expectPixelNear(
                decoded,
                samplePoints[i].$1,
                samplePoints[i].$2,
                colors[i],
                tolerance,
                reason: '$reason quadrant=$i',
              );
            }
          }
        }
      }
    });

    test('Orientation 6 の JPEG / PNG を 1 パスで縮小＋WebP 変換する', () async {
      final source = _makeOrientationSource();
      for (final format in [_TestFormat.jpeg, _TestFormat.png]) {
        final input = _encodeWithOrientation(format, source, 6);
        final results = [
          prepareImageForUploadSync(
            input,
            maxDimension: 100,
            convertJpegAndPngToWebp: true,
          ),
          await prepareImageForUpload(
            input,
            maxDimension: 100,
            convertJpegAndPngToWebp: true,
          ),
        ];
        for (final result in results) {
          expect(result.resized, isTrue, reason: '$format');
          expect(result.convertedToWebp, isTrue, reason: '$format');
          expect(result.width, 50, reason: '$format');
          expect(result.height, 100, reason: '$format');
          _expectFormat(result.bytes, _TestFormat.webp);

          final fourccs = _parseWebp(result.bytes)
              .map((chunk) => chunk.fourcc)
              .toList();
          expect(fourccs, isNot(contains('EXIF')), reason: '$format');
          expect(fourccs, isNot(contains('XMP ')), reason: '$format');
          if (format == _TestFormat.png) {
            expect(fourccs, contains('VP8L'), reason: '$format');
          } else {
            expect(fourccs, contains('VP8 '), reason: '$format');
          }

          final decoded = img.decodeImage(result.bytes);
          expect(decoded, isNotNull, reason: '$format');
          expect(decoded!.width, 50, reason: '$format');
          expect(decoded.height, 100, reason: '$format');

          final colors = _orientationColors[6]!;
          final tolerance = format == _TestFormat.png ? 2 : 80;
          final samplePoints = [
            (decoded.width ~/ 4, decoded.height ~/ 4),
            (decoded.width * 3 ~/ 4, decoded.height ~/ 4),
            (decoded.width ~/ 4, decoded.height * 3 ~/ 4),
            (decoded.width * 3 ~/ 4, decoded.height * 3 ~/ 4),
          ];
          for (var i = 0; i < 4; i++) {
            _expectPixelNear(
              decoded,
              samplePoints[i].$1,
              samplePoints[i].$2,
              colors[i],
              tolerance,
              reason: '$format quadrant=$i',
            );
          }
        }
      }
    });

    test('透過 PNG を 2048px 超から縮小＋可逆 WebP 変換してもアルファを保持する', () {
      final input = img.encodePng(_makeTransparentImage(2100, 100));
      final result = prepareImageForUploadSync(
        input,
        convertJpegAndPngToWebp: true,
      );
      expect(result.resized, isTrue);
      expect(result.convertedToWebp, isTrue);
      expect(result.width, 2048);
      expect(result.height, 98);

      final fourccs = _parseWebp(result.bytes)
          .map((chunk) => chunk.fourcc)
          .toList();
      expect(fourccs, contains('VP8L'));
      expect(fourccs, isNot(contains('VP8 ')));

      final decoded = img.decodeWebP(result.bytes);
      expect(decoded, isNotNull);
      expect(decoded!.width, 2048);
      expect(decoded.height, 98);
      expect(decoded.numChannels, 4);
      final left = decoded.getPixel(decoded.width ~/ 4, decoded.height ~/ 2);
      expect(left.a, 255);
      final right = decoded.getPixel(
        decoded.width * 3 ~/ 4,
        decoded.height ~/ 2,
      );
      expect(right.a, 0);
    });

    test('WebP 変換でも quality は 1..100 に clamp される', () async {
      for (final format in [_TestFormat.jpeg, _TestFormat.png]) {
        final input = _encode(format, _makeImage(64, 48));
        for (final quality in [-5, 0, 101, 1000]) {
          final result = prepareImageForUploadSync(
            input,
            convertJpegAndPngToWebp: true,
            quality: quality,
          );
          final reason = '$format quality=$quality';
          expect(result.resized, isFalse, reason: reason);
          expect(result.convertedToWebp, isTrue, reason: reason);
          expect(img.decodeWebP(result.bytes), isNotNull, reason: reason);
        }
      }
      final asyncResult = await prepareImageForUpload(
        _encode(_TestFormat.jpeg, _makeImage(64, 48)),
        convertJpegAndPngToWebp: true,
        quality: 0,
      );
      expect(asyncResult.convertedToWebp, isTrue);
      expect(img.decodeWebP(asyncResult.bytes), isNotNull);
    });

    test('変換のみ指定時の maxPixels 境界と 2048px ちょうどの扱い', () async {
      final png = _encode(_TestFormat.png, _makeImage(100, 100));
      final syncOk = prepareImageForUploadSync(
        png,
        maxDimension: null,
        convertJpegAndPngToWebp: true,
        maxPixels: 10000,
      );
      expect(syncOk.resized, isFalse);
      expect(syncOk.convertedToWebp, isTrue);
      expect(syncOk.width, 100);
      expect(syncOk.height, 100);

      final asyncOk = await prepareImageForUpload(
        png,
        maxDimension: null,
        convertJpegAndPngToWebp: true,
        maxPixels: 10000,
      );
      expect(asyncOk.convertedToWebp, isTrue);

      for (final format in [_TestFormat.jpeg, _TestFormat.png]) {
        final input = _encode(format, _makeImage(100, 100));
        final syncExceeded = prepareImageForUploadSync(
          input,
          maxDimension: null,
          convertJpegAndPngToWebp: true,
          maxPixels: 9999,
        );
        expect(syncExceeded.resized, isFalse, reason: '$format');
        expect(syncExceeded.convertedToWebp, isFalse, reason: '$format');
        expect(identical(syncExceeded.bytes, input), isTrue, reason: '$format');

        final warnings = <String>[];
        final asyncExceeded = await prepareImageForUpload(
          input,
          maxDimension: null,
          convertJpegAndPngToWebp: true,
          maxPixels: 9999,
          onWarning: (message, [error, stackTrace]) {
            warnings.add(message);
          },
        );
        expect(asyncExceeded.resized, isFalse, reason: '$format');
        expect(asyncExceeded.convertedToWebp, isFalse, reason: '$format');
        expect(
          identical(asyncExceeded.bytes, input),
          isTrue,
          reason: '$format',
        );
        expect(warnings, hasLength(1), reason: '$format');
      }

      for (final format in [_TestFormat.jpeg, _TestFormat.png]) {
        final input = _encode(format, _makeImage(2048, 100));
        final results = [
          prepareImageForUploadSync(input, convertJpegAndPngToWebp: true),
          await prepareImageForUpload(input, convertJpegAndPngToWebp: true),
        ];
        for (final result in results) {
          expect(result.resized, isFalse, reason: '$format');
          expect(result.convertedToWebp, isTrue, reason: '$format');
          expect(result.width, 2048, reason: '$format');
          expect(result.height, 100, reason: '$format');
        }
      }
    });

    test('WebP 変換後も ICC プロファイル（ICCP）を保持する', () async {
      final profileBytes = Uint8List.fromList(List.generate(128, (i) => i));
      for (final format in [_TestFormat.jpeg, _TestFormat.png]) {
        final source = _makeImage(64, 48)
          ..iccProfile = img.IccProfile(
            'TestProfile',
            img.IccProfileCompression.none,
            Uint8List.fromList(profileBytes),
          );
        final input = _encode(format, source);
        final results = [
          prepareImageForUploadSync(input, convertJpegAndPngToWebp: true),
          await prepareImageForUpload(input, convertJpegAndPngToWebp: true),
        ];
        for (final result in results) {
          expect(result.convertedToWebp, isTrue, reason: '$format');
          final fourccs = _parseWebp(result.bytes)
              .map((chunk) => chunk.fourcc)
              .toList();
          expect(fourccs, contains('ICCP'), reason: '$format');

          final decoded = img.decodeWebP(result.bytes);
          expect(decoded, isNotNull, reason: '$format');
          expect(decoded!.iccProfile, isNotNull, reason: '$format');
          expect(
            decoded.iccProfile!.data,
            equals(profileBytes),
            reason: '$format',
          );
        }
      }
    });
  });

  group('prepareImageForUpload スキップ・検証', () {
    test('2048px 以下の静止画 WebP は convertedToWebp: false で元を返す', () async {
      final input = _encode(_TestFormat.webp, _makeImage(200, 100));
      final results = [
        prepareImageForUploadSync(input, convertJpegAndPngToWebp: true),
        await prepareImageForUpload(input, convertJpegAndPngToWebp: true),
      ];
      for (final result in results) {
        expect(result.resized, isFalse);
        expect(result.convertedToWebp, isFalse);
        expect(identical(result.bytes, input), isTrue);
        expect(result.width, 200);
        expect(result.height, 100);
      }
    });

    test('2048px 超の WebP は WebP のまま縮小し convertedToWebp: false', () async {
      final input = _encode(_TestFormat.webp, _makeImage(2100, 1050));
      final results = [
        prepareImageForUploadSync(input, convertJpegAndPngToWebp: true),
        await prepareImageForUpload(input, convertJpegAndPngToWebp: true),
      ];
      for (final result in results) {
        expect(result.resized, isTrue);
        expect(result.convertedToWebp, isFalse);
        expect(result.width, 2048);
        expect(result.height, 1024);
        _expectFormat(result.bytes, _TestFormat.webp);
      }
    });

    test('APNG・アニメーション WebP は convertedToWebp: false で元を返す', () async {
      final png = _encode(_TestFormat.png, _makeImage(2100, 100));
      final apng = _insertPngChunkAfterIhdr(png, 'acTL', [
        0,
        0,
        0,
        2,
        0,
        0,
        0,
        0,
      ]);
      final webp = _encode(_TestFormat.webp, _makeImage(2100, 100));
      final animatedWebp = _withWebpAnimChunk(webp);
      final vp8xAnimatedWebp = _withWebpVp8xAnimationFlag(webp, 2100, 100);

      for (final input in [apng, animatedWebp, vp8xAnimatedWebp]) {
        final sync = prepareImageForUploadSync(
          input,
          convertJpegAndPngToWebp: true,
        );
        expect(sync.resized, isFalse);
        expect(sync.convertedToWebp, isFalse);
        expect(identical(sync.bytes, input), isTrue);

        final asyncResult = await prepareImageForUpload(
          input,
          convertJpegAndPngToWebp: true,
        );
        expect(asyncResult.resized, isFalse);
        expect(asyncResult.convertedToWebp, isFalse);
        expect(identical(asyncResult.bytes, input), isTrue);
      }
    });

    test('GIF・未変換 HEIC・非画像・空データは convertedToWebp: false で元を返す', () async {
      final gif = img.encodeGif(_makeImage(100, 100));
      final heic = _fixture('sample_with_gps.heic');
      final text = Uint8List.fromList(utf8.encode('not an image'));
      final empty = Uint8List(0);
      final random = Uint8List.fromList(
        List.generate(64, (i) => (i * 37) & 0xFF),
      );

      for (final input in [gif, heic, text, empty, random]) {
        final sync = prepareImageForUploadSync(
          input,
          convertJpegAndPngToWebp: true,
        );
        expect(sync.resized, isFalse);
        expect(sync.convertedToWebp, isFalse);
        expect(identical(sync.bytes, input), isTrue);

        final asyncResult = await prepareImageForUpload(
          input,
          convertJpegAndPngToWebp: true,
        );
        expect(asyncResult.resized, isFalse);
        expect(asyncResult.convertedToWebp, isFalse);
        expect(identical(asyncResult.bytes, input), isTrue);
      }
    });

    test('破損データは convertedToWebp: false で元を返し非同期版で警告する', () async {
      final jpeg = _encode(_TestFormat.jpeg, _makeImage(200, 100));
      final truncatedJpeg = Uint8List.sublistView(jpeg, 0, jpeg.length ~/ 2);
      final badJpeg = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 0x00]);
      final png = _encode(_TestFormat.png, _makeImage(200, 100));
      final truncatedPng = Uint8List.sublistView(png, 0, 20);
      final badIhdrCrc = _corruptPngChunkCrc(png, 'IHDR');

      for (final input in [truncatedJpeg, badJpeg, truncatedPng, badIhdrCrc]) {
        final sync = prepareImageForUploadSync(
          input,
          convertJpegAndPngToWebp: true,
        );
        expect(sync.resized, isFalse);
        expect(sync.convertedToWebp, isFalse);
        expect(identical(sync.bytes, input), isTrue);

        final warnings = <String>[];
        final asyncResult = await prepareImageForUpload(
          input,
          convertJpegAndPngToWebp: true,
          onWarning: (message, [error, stackTrace]) {
            warnings.add(message);
          },
        );
        expect(asyncResult.resized, isFalse);
        expect(asyncResult.convertedToWebp, isFalse);
        expect(identical(asyncResult.bytes, input), isTrue);
        expect(warnings, isNotEmpty);
      }
    });

    test('maxPixels 超過時は convertedToWebp: false で元を返し非同期版で警告する', () async {
      final largeJpeg = _encode(_TestFormat.jpeg, _makeImage(2100, 1050));
      final smallPng = _encode(_TestFormat.png, _makeImage(100, 100));
      final cases = <(String, Uint8List, int)>[
        ('resize and convert', largeJpeg, 1000),
        ('convert only', smallPng, 10),
      ];
      for (final (name, input, maxPixels) in cases) {
        final sync = prepareImageForUploadSync(
          input,
          convertJpegAndPngToWebp: true,
          maxPixels: maxPixels,
        );
        expect(sync.resized, isFalse, reason: name);
        expect(sync.convertedToWebp, isFalse, reason: name);
        expect(identical(sync.bytes, input), isTrue, reason: name);

        final warnings = <String>[];
        final asyncResult = await prepareImageForUpload(
          input,
          convertJpegAndPngToWebp: true,
          maxPixels: maxPixels,
          onWarning: (message, [error, stackTrace]) {
            warnings.add(message);
          },
        );
        expect(asyncResult.resized, isFalse, reason: name);
        expect(asyncResult.convertedToWebp, isFalse, reason: name);
        expect(identical(asyncResult.bytes, input), isTrue, reason: name);
        expect(warnings, hasLength(1), reason: name);
      }
    });

    test('引数検証と maxDimension: null / 変換なしの即時返却', () async {
      final png = _encode(_TestFormat.png, _makeImage(100, 100));
      final nonImage = Uint8List.fromList(utf8.encode('not an image'));
      for (final input in [png, nonImage]) {
        expect(
          () => prepareImageForUploadSync(input, maxDimension: 0),
          throwsArgumentError,
        );
        expect(
          () => prepareImageForUploadSync(input, maxDimension: -1),
          throwsArgumentError,
        );
        expect(
          () => prepareImageForUploadSync(input, maxPixels: 0),
          throwsArgumentError,
        );
        expect(
          () => prepareImageForUploadSync(input, maxPixels: -1),
          throwsArgumentError,
        );
        expect(
          () => prepareImageForUploadSync(
            input,
            maxDimension: null,
            maxPixels: 0,
          ),
          throwsArgumentError,
        );
        await expectLater(
          prepareImageForUpload(input, maxDimension: 0),
          throwsArgumentError,
        );
        await expectLater(
          prepareImageForUpload(input, maxDimension: -1),
          throwsArgumentError,
        );
        await expectLater(
          prepareImageForUpload(input, maxPixels: 0),
          throwsArgumentError,
        );
        await expectLater(
          prepareImageForUpload(input, maxPixels: -1),
          throwsArgumentError,
        );
        await expectLater(
          prepareImageForUpload(input, maxDimension: null, maxPixels: 0),
          throwsArgumentError,
        );
      }

      final sync = prepareImageForUploadSync(png, maxDimension: null);
      expect(sync.resized, isFalse);
      expect(sync.convertedToWebp, isFalse);
      expect(identical(sync.bytes, png), isTrue);
      expect(sync.width, isNull);
      expect(sync.height, isNull);

      final warnings = <String>[];
      final asyncResult = await prepareImageForUpload(
        png,
        maxDimension: null,
        onWarning: (message, [error, stackTrace]) {
          warnings.add(message);
        },
      );
      expect(asyncResult.resized, isFalse);
      expect(asyncResult.convertedToWebp, isFalse);
      expect(identical(asyncResult.bytes, png), isTrue);
      expect(asyncResult.width, isNull);
      expect(asyncResult.height, isNull);
      expect(warnings, isEmpty);
    });

    test('変換不要な小画像は元バイト列と正立後の寸法を返す', () async {
      final input = _encodeWithOrientation(
        _TestFormat.png,
        _makeOrientationSource(),
        6,
      );
      final sync = prepareImageForUploadSync(input);
      expect(sync.resized, isFalse);
      expect(sync.convertedToWebp, isFalse);
      expect(identical(sync.bytes, input), isTrue);
      expect(sync.width, 100);
      expect(sync.height, 200);

      final asyncResult = await prepareImageForUpload(input);
      expect(asyncResult.resized, isFalse);
      expect(asyncResult.convertedToWebp, isFalse);
      expect(identical(asyncResult.bytes, input), isTrue);
      expect(asyncResult.width, 100);
      expect(asyncResult.height, 200);
    });

    test('同期版で変換なし・リサイズのみは resized: true, convertedToWebp: false', () {
      for (final format in [_TestFormat.jpeg, _TestFormat.png]) {
        final input = _encode(format, _makeImage(2100, 1050));
        final result = prepareImageForUploadSync(
          input,
          convertJpegAndPngToWebp: false,
        );
        expect(result.resized, isTrue, reason: '$format');
        expect(result.convertedToWebp, isFalse, reason: '$format');
        expect(result.width, 2048, reason: '$format');
        expect(result.height, 1024, reason: '$format');
        _expectFormat(result.bytes, format);
      }

      final webp = _encode(_TestFormat.webp, _makeImage(200, 100));
      final unchanged = prepareImageForUploadSync(
        webp,
        maxDimension: null,
        convertJpegAndPngToWebp: false,
      );
      expect(unchanged.resized, isFalse);
      expect(unchanged.convertedToWebp, isFalse);
      expect(identical(unchanged.bytes, webp), isTrue);
    });

    test('警告文言は指定したリサイズ・WebP 変換に応じて変わる', () async {
      final corruptPng = Uint8List.sublistView(
        _encode(_TestFormat.png, _makeImage(200, 100)),
        0,
        20,
      );

      // リサイズのみ: WebP に言及しない
      final resizeCorruptWarnings = <String>[];
      await prepareImageForUpload(
        corruptPng,
        convertJpegAndPngToWebp: false,
        onWarning: (message, [error, stackTrace]) {
          resizeCorruptWarnings.add(message);
        },
      );
      expect(resizeCorruptWarnings, hasLength(1));
      expect(resizeCorruptWarnings.single, contains('リサイズ'));
      expect(resizeCorruptWarnings.single, isNot(contains('WebP')));

      final resizeMaxPixelsWarnings = <String>[];
      await prepareImageForUpload(
        _encode(_TestFormat.png, _makeImage(2100, 100)),
        convertJpegAndPngToWebp: false,
        maxPixels: 1000,
        onWarning: (message, [error, stackTrace]) {
          resizeMaxPixelsWarnings.add(message);
        },
      );
      expect(resizeMaxPixelsWarnings, hasLength(1));
      expect(resizeMaxPixelsWarnings.single, contains('リサイズ'));
      expect(resizeMaxPixelsWarnings.single, isNot(contains('WebP')));

      // 変換のみ: リサイズに言及しない
      final convertMaxPixelsWarnings = <String>[];
      await prepareImageForUpload(
        _encode(_TestFormat.png, _makeImage(100, 100)),
        maxDimension: null,
        convertJpegAndPngToWebp: true,
        maxPixels: 10,
        onWarning: (message, [error, stackTrace]) {
          convertMaxPixelsWarnings.add(message);
        },
      );
      expect(convertMaxPixelsWarnings, hasLength(1));
      expect(convertMaxPixelsWarnings.single, contains('WebP 変換'));
      expect(convertMaxPixelsWarnings.single, isNot(contains('リサイズ')));

      // 両方: 両方に言及
      final bothWarnings = <String>[];
      await prepareImageForUpload(
        corruptPng,
        convertJpegAndPngToWebp: true,
        onWarning: (message, [error, stackTrace]) {
          bothWarnings.add(message);
        },
      );
      expect(bothWarnings, hasLength(1));
      expect(bothWarnings.single, contains('WebP 変換'));
      expect(bothWarnings.single, contains('リサイズ'));
    });
  });

  group('replaceExtensionWithWebp', () {
    test('拡張子を .webp に置き換える', () {
      expect(replaceExtensionWithWebp('photo.JPG'), 'photo.webp');
      expect(replaceExtensionWithWebp('photo.jpeg'), 'photo.webp');
      expect(replaceExtensionWithWebp('photo.png'), 'photo.webp');
      expect(replaceExtensionWithWebp('dir/a.b.heif'), 'dir/a.b.webp');
      expect(replaceExtensionWithWebp('noext'), 'noext.webp');
      expect(replaceExtensionWithWebp('archive.tar.png'), 'archive.tar.webp');
      expect(
        replaceExtensionWithWebp('dir.with.dot/photo'),
        'dir.with.dot/photo.webp',
      );
      expect(
        replaceExtensionWithWebp(r'dir.with.dot\photo.jpg'),
        r'dir.with.dot\photo.webp',
      );
      expect(replaceExtensionWithWebp('.hidden'), '.hidden.webp');
      expect(replaceExtensionWithWebp('dir/.hidden'), 'dir/.hidden.webp');
      expect(replaceExtensionWithWebp('.hidden.png'), '.hidden.webp');
      expect(replaceExtensionWithWebp('..hidden'), '..hidden.webp');
      expect(replaceExtensionWithWebp('dir/..hidden'), 'dir/..hidden.webp');
      expect(replaceExtensionWithWebp('..hidden.png'), '..hidden.webp');
      expect(replaceExtensionWithWebp('...hidden.png'), '...hidden.webp');
      expect(replaceExtensionWithWebp('photo.'), 'photo.webp');
      expect(replaceExtensionWithWebp('dir/photo.'), 'dir/photo.webp');
      expect(
        replaceExtensionWithWebp('dir.with.dot/photo'),
        'dir.with.dot/photo.webp',
      );
      expect(replaceExtensionWithWebp('noext'), 'noext.webp');
      expect(replaceExtensionWithWebp('photo.JPG'), 'photo.webp');
      expect(
        replaceExtensionWithWebp(r'dir\.hidden\photo.PNG'),
        r'dir\.hidden\photo.webp',
      );
      expect(replaceExtensionWithWebp(r'dir\photo.'), r'dir\photo.webp');
      expect(replaceExtensionWithWebp(r'dir\.hidden'), r'dir\.hidden.webp');
    });
  });
}
