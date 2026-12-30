import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:sardry_image_tools/sardry_image_tools.dart';

img.Image _quadrants({
  int width = 40,
  int height = 30,
  bool withAlphaChannel = false,
}) => _quadrantImage(
  width: width,
  height: height,
  channels: withAlphaChannel ? 4 : 3,
  colors: const <(int, int, int, int)>[
    (255, 0, 0, 255),
    (0, 200, 0, 255),
    (0, 0, 255, 255),
    (255, 255, 0, 255),
  ],
);
img.Image _alphaQuadrants() => _quadrantImage(
  width: 20,
  height: 20,
  channels: 4,
  colors: const <(int, int, int, int)>[
    (0, 0, 0, 0),
    (255, 0, 0, 255),
    (0, 255, 0, 128),
    (0, 0, 255, 255),
  ],
);
img.Image _quadrantImage({
  required int width,
  required int height,
  required int channels,
  required List<(int, int, int, int)> colors,
}) {
  final image = img.Image(width: width, height: height, numChannels: channels);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final c = colors[(x >= width ~/ 2 ? 1 : 0) + (y >= height ~/ 2 ? 2 : 0)];
      image.setPixelRgba(x, y, c.$1, c.$2, c.$3, c.$4);
    }
  }
  return image;
}

Uint8List _png(img.Image image) => img.encodePng(image);
Uint8List _jpg(img.Image image, {int quality = 95}) =>
    img.encodeJpg(image, quality: quality);
Uint8List _webpLossless(img.Image image) =>
    img.encodeWebP(image, lossless: true);
const List<int> _pngSignature = <int>[
  0x89,
  0x50,
  0x4E,
  0x47,
  0x0D,
  0x0A,
  0x1A,
  0x0A,
];
int _readU32BE(Uint8List b, int o) =>
    ((b[o] << 24) | (b[o + 1] << 16) | (b[o + 2] << 8) | b[o + 3]) & 0xFFFFFFFF;
int _crc32(List<int> data) {
  var crc = 0xFFFFFFFF;
  for (final byte in data) {
    crc ^= byte & 0xFF;
    for (var i = 0; i < 8; i++) {
      crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB88320 : crc >> 1;
    }
  }
  return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}

Uint8List _pngChunk(String type, List<int> data) {
  final typed = <int>[...ascii.encode(type), ...data];
  final out = ByteData(8 + typed.length)
    ..setUint32(0, data.length)
    ..setUint32(4 + typed.length, _crc32(typed));
  final bytes = out.buffer.asUint8List();
  bytes.setRange(4, 4 + typed.length, typed);
  return bytes;
}

Uint8List _asApng(Uint8List png) {
  const ihdrEnd = 8 + 25;
  return (BytesBuilder()
        ..add(png.sublist(0, ihdrEnd))
        ..add(_pngChunk('acTL', <int>[0, 0, 0, 1, 0, 0, 0, 0]))
        ..add(png.sublist(ihdrEnd)))
      .toBytes();
}

Uint8List _hugePngHeader({int width = 20000, int height = 15000}) {
  final ihdr = ByteData(13)
    ..setUint32(0, width)
    ..setUint32(4, height)
    ..setUint8(8, 8)
    ..setUint8(9, 2);
  final chunk = _pngChunk('IHDR', ihdr.buffer.asUint8List());
  chunk[chunk.length - 1] ^= 0xFF;
  return (BytesBuilder()
        ..add(_pngSignature)
        ..add(chunk)
        ..add(_pngChunk('IEND', const [])))
      .toBytes();
}

Uint8List _fakeVp8xWebp(int flags) =>
    (BytesBuilder()
          ..add(ascii.encode('RIFF'))
          ..add(<int>[22, 0, 0, 0])
          ..add(ascii.encode('WEBP'))
          ..add(ascii.encode('VP8X'))
          ..add(<int>[10, 0, 0, 0])
          ..add(<int>[flags, 0, 0, 0, 0, 0, 0, 0, 0, 0]))
        .toBytes();
Uint8List _splitPngIdat(Uint8List png, {int chunkSize = 16}) {
  final chunks = <(String, List<int>)>[];
  var pos = 8;
  while (pos + 12 <= png.length) {
    final length = _readU32BE(png, pos);
    final type = ascii.decode(png.sublist(pos + 4, pos + 8));
    chunks.add((type, png.sublist(pos + 8, pos + 8 + length)));
    pos += 12 + length;
  }
  final idat = chunks.where((c) => c.$1 == 'IDAT').expand((c) => c.$2).toList();
  final out = BytesBuilder(copy: false)..add(png.sublist(0, 8));
  var emitted = false;
  for (final (type, data) in chunks) {
    if (type != 'IDAT') {
      out.add(_pngChunk(type, data));
    } else if (!emitted) {
      emitted = true;
      for (var i = 0; i < idat.length; i += chunkSize) {
        out.add(
          _pngChunk(
            'IDAT',
            idat.sublist(i, math.min(i + chunkSize, idat.length)),
          ),
        );
      }
    }
  }
  return out.toBytes();
}

Uint8List _fixture(String name) =>
    File('test/fixtures/$name').readAsBytesSync();
String? _mimeOf(Uint8List bytes) {
  if (bytes.length >= 3 &&
      bytes[0] == 0xFF &&
      bytes[1] == 0xD8 &&
      bytes[2] == 0xFF) {
    return 'image/jpeg';
  }
  if (bytes.length >= 8 &&
      latin1.decode(bytes.sublist(0, 8)) == '\x89PNG\r\n\x1a\n') {
    return 'image/png';
  }
  if (bytes.length >= 12 &&
      ascii.decode(bytes.sublist(0, 4)) == 'RIFF' &&
      ascii.decode(bytes.sublist(8, 12)) == 'WEBP') {
    return 'image/webp';
  }
  return null;
}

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

class _InvalidRect extends CropRect {
  const _InvalidRect({this.overrideLeft, this.overrideTop, this.overrideWidth})
    : super(left: 0, top: 0, width: 1, height: 1);
  final double? overrideLeft;
  final double? overrideTop;
  final double? overrideWidth;
  @override
  double get left => overrideLeft ?? 0;
  @override
  double get top => overrideTop ?? 0;
  @override
  double get width => overrideWidth ?? 1;
}

Matcher _throwsCropError(ImageCropErrorCode code) => throwsA(
  isA<ImageCropException>()
      .having((ImageCropException e) => e.code, 'code', code)
      .having((ImageCropException e) => e.message, 'message', isNotEmpty),
);
const List<(String, String, ImageCropFormat, int, int)> _fixtures =
    <(String, String, ImageCropFormat, int, int)>[
      (
        'sample_exif_gps_orient6.jpg',
        'image/jpeg',
        ImageCropFormat.jpeg,
        24,
        32,
      ),
      ('sample_exif_orient3.png', 'image/png', ImageCropFormat.png, 32, 24),
      ('sample_exif_orient8.webp', 'image/webp', ImageCropFormat.webp, 24, 32),
    ];
int _fixtureTolerance(String mime) => mime == 'image/png' ? 1 : 35;
(int, int, int) _fixtureColor(String mime) => switch (mime) {
  'image/jpeg' => (28, 171, 115),
  'image/png' => (135, 209, 3),
  _ => (95, 217, 68),
};
void main() {
  late Uint8List pngBytes;
  late Uint8List jpgBytes;
  late Uint8List webpBytes;
  late Uint8List alphaPngBytes;
  setUpAll(() {
    pngBytes = _png(_quadrants());
    jpgBytes = _jpg(_quadrants());
    webpBytes = _webpLossless(_quadrants());
    alphaPngBytes = _png(_alphaQuadrants());
  });
  group('isCroppableImage', () {
    test('accepts still PNG, JPEG, and WebP', () {
      for (final (bytes, mime) in <(Uint8List, String)>[
        (pngBytes, 'image/png'),
        (jpgBytes, 'image/jpeg'),
        (webpBytes, 'image/webp'),
        (img.encodeWebP(_quadrants(), lossless: false), 'image/webp'),
        (alphaPngBytes, 'image/png'),
      ]) {
        expect(_mimeOf(bytes), mime);
        expect(isCroppableImage(bytes), isTrue, reason: mime);
      }
      expect(isCroppableImage(_fakeVp8xWebp(0x10)), isTrue);
    });
    test('rejects non-image, GIF, BMP, short, and corrupt containers', () {
      final rejected = <Uint8List>[
        img.encodeGif(_quadrants(width: 4, height: 4)),
        img.encodeBmp(_quadrants(width: 4, height: 4)),
        Uint8List.fromList(utf8.encode('hello world')),
        Uint8List(0),
        Uint8List.fromList(<int>[0xFF, 0xD8, 0xFF]),
        Uint8List.fromList(<int>[
          ..._pngSignature,
          0,
          0,
          0,
          10,
          ...ascii.encode('IHDR'),
          1,
          2,
        ]),
        Uint8List.fromList(<int>[
          ...ascii.encode('RIFF'),
          20,
          0,
          0,
          0,
          ...ascii.encode('WEBP'),
          ...ascii.encode('VP8 '),
          10,
          0,
          0,
          0,
          1,
          2,
        ]),
      ];
      for (final bytes in rejected) {
        expect(() => isCroppableImage(bytes), returnsNormally);
        expect(isCroppableImage(bytes), isFalse);
      }
    });
    test('rejects APNG and animated WebP but ignores trailing RIFF data', () {
      expect(isCroppableImage(_asApng(pngBytes)), isFalse);
      expect(isCroppableImage(_fakeVp8xWebp(0x02)), isFalse);
      final animation = _quadrants(width: 8, height: 8)
        ..addFrame(_quadrants(width: 8, height: 8));
      final animated = img.encodeWebP(
        animation,
        lossless: true,
        singleFrame: false,
      );
      expect(_mimeOf(animated), 'image/webp');
      expect(isCroppableImage(animated), isFalse);
      final padded =
          (BytesBuilder()
                ..add(webpBytes)
                ..add(ascii.encode('ANIM'))
                ..add(<int>[6, 0, 0, 0, 0, 0, 0, 0, 0, 0]))
              .toBytes();
      expect(isCroppableImage(padded), isTrue);
    });
  });
  group('prepareImageForCrop', () {
    test('fast path returns upright small images unchanged', () async {
      for (final (bytes, mime, width, height)
          in <(Uint8List, String, int, int)>[
            (pngBytes, 'image/png', 40, 30),
            (jpgBytes, 'image/jpeg', 40, 30),
            (webpBytes, 'image/webp', 40, 30),
            (alphaPngBytes, 'image/png', 20, 20),
          ]) {
        final preview = await prepareImageForCrop(bytes);
        expect(preview.previewBytes, same(bytes), reason: mime);
        expect(preview.mimeType, mime);
        expect(
          <int>[preview.imageWidth, preview.imageHeight],
          <int>[width, height],
        );
      }
    });
    test(
      'slow path downscales while preserving aspect ratio and format',
      () async {
        for (final (encode, mime) in <(Uint8List Function(img.Image), String)>[
          (_png, 'image/png'),
          (_jpg, 'image/jpeg'),
          (_webpLossless, 'image/webp'),
        ]) {
          final preview = await prepareImageForCrop(
            encode(_quadrants(width: 120, height: 60)),
            maxDimension: 30,
          );
          expect(
            <int>[preview.imageWidth, preview.imageHeight],
            <int>[120, 60],
          );
          expect(preview.mimeType, mime);
          expect(_mimeOf(preview.previewBytes), mime);
          final decoded = img.decodeImage(preview.previewBytes)!;
          expect(<int>[decoded.width, decoded.height], <int>[30, 15]);
        }
      },
    );
    test('rejects maxDimension below 1', () async {
      await expectLater(
        prepareImageForCrop(pngBytes, maxDimension: 0),
        throwsArgumentError,
      );
    });
    test('enforces maxPixels from header and disables it when <= 0', () async {
      expect(
        (await prepareImageForCrop(pngBytes, maxPixels: 0)).imageWidth,
        40,
      );
      final huge = _hugePngHeader();
      await expectLater(
        prepareImageForCrop(huge, maxPixels: 100),
        _throwsCropError(ImageCropErrorCode.tooLarge),
      );
      await expectLater(
        prepareImageForCrop(huge, maxPixels: 300000000),
        _throwsCropError(ImageCropErrorCode.decodeFailed),
      );
      await expectLater(
        prepareImageForCrop(huge, maxPixels: 0),
        _throwsCropError(ImageCropErrorCode.decodeFailed),
      );
    });
    test('rejects empty, corrupt, and animated input', () async {
      final corrupt = Uint8List.fromList(<int>[
        ...pngBytes.sublist(0, 8),
        ...List<int>.filled(64, 0),
      ]);
      for (final (bytes, code) in <(Uint8List, ImageCropErrorCode)>[
        (Uint8List(0), ImageCropErrorCode.decodeFailed),
        (corrupt, ImageCropErrorCode.decodeFailed),
        (_asApng(pngBytes), ImageCropErrorCode.unsupportedFormat),
      ]) {
        await expectLater(prepareImageForCrop(bytes), _throwsCropError(code));
      }
    });
    test('decodes a PNG split across multiple IDAT chunks', () async {
      final multiIdat = _splitPngIdat(pngBytes, chunkSize: 16);
      expect(isCroppableImage(multiIdat), isTrue);
      final preview = await prepareImageForCrop(multiIdat, maxDimension: 20);
      final decoded = img.decodeImage(preview.previewBytes)!;
      expect(<int>[decoded.width, decoded.height], <int>[20, 15]);
      _expectPixelNear(decoded, 2, 2, (255, 0, 0), 0, reason: 'preview');
      final cropped = await cropImageBytes(
        multiIdat,
        rect: const CropRect(left: 0.5, top: 0, width: 0.5, height: 0.5),
      );
      expect(<int>[cropped.width, cropped.height], <int>[20, 15]);
      _expectPixelNear(
        img.decodeImage(cropped.bytes)!,
        5,
        5,
        (0, 200, 0),
        0,
        reason: 'crop',
      );
    });
  });
  group('cropImageBytes', () {
    test('crops quadrants and preserves JPEG/PNG/WebP formats', () async {
      const topRight = CropRect(left: 0.5, top: 0, width: 0.5, height: 0.5);
      const topLeft = CropRect(left: 0, top: 0, width: 0.5, height: 0.5);
      for (final (bytes, rect, format, mime, color)
          in <(Uint8List, CropRect, ImageCropFormat, String, (int, int, int))>[
            (pngBytes, topLeft, ImageCropFormat.png, 'image/png', (255, 0, 0)),
            (
              jpgBytes,
              topRight,
              ImageCropFormat.jpeg,
              'image/jpeg',
              (0, 200, 0),
            ),
            (
              webpBytes,
              topLeft,
              ImageCropFormat.webp,
              'image/webp',
              (255, 0, 0),
            ),
          ]) {
        final result = await cropImageBytes(bytes, rect: rect);
        expect(result.format, format);
        expect(result.mimeType, mime);
        expect(_mimeOf(result.bytes), mime);
        expect(<int>[result.width, result.height], <int>[20, 15]);
        expect(result.isOriginal, isFalse);
        expect(result.bytes, isNot(equals(bytes)));
        final decoded = img.decodeImage(result.bytes)!;
        _expectPixelNear(
          decoded,
          5,
          5,
          color,
          mime == 'image/png' ? 0 : 35,
          reason: '$mime crop',
        );
      }
      final alpha = await cropImageBytes(
        alphaPngBytes,
        rect: const CropRect(left: 0, top: 0, width: 1, height: 0.5),
      );
      expect(alpha.format, ImageCropFormat.png);
      expect(alpha.mimeType, 'image/png');
      expect(<int>[alpha.width, alpha.height], <int>[20, 10]);
      final alphaDecoded = img.decodeImage(alpha.bytes)!;
      expect(alphaDecoded.hasAlpha, isTrue);
      expect(alphaDecoded.getPixel(2, 2).a, 0);
      final red = alphaDecoded.getPixel(15, 2);
      expect(<num>[red.r, red.g, red.b, red.a], <num>[255, 0, 0, 255]);
    });
    test('isOriginal is true only for full-range passthrough', () async {
      for (final (bytes, format, mime)
          in <(Uint8List, ImageCropFormat, String)>[
            (pngBytes, ImageCropFormat.png, 'image/png'),
            (jpgBytes, ImageCropFormat.jpeg, 'image/jpeg'),
            (webpBytes, ImageCropFormat.webp, 'image/webp'),
          ]) {
        final full = await cropImageBytes(bytes, rect: CropRect.full);
        expect(full.bytes, equals(bytes));
        expect(full.format, format);
        expect(full.mimeType, mime);
        expect(<int>[full.width, full.height], <int>[40, 30]);
        expect(full.isOriginal, isTrue);
        final reencoded = await cropImageBytes(
          bytes,
          rect: CropRect.full,
          returnOriginalIfFull: false,
        );
        expect(reencoded.format, format);
        expect(reencoded.mimeType, mime);
        expect(_mimeOf(reencoded.bytes), mime);
        expect(<int>[reencoded.width, reencoded.height], <int>[40, 30]);
        expect(reencoded.isOriginal, isFalse);
      }
      final roundedFull = await cropImageBytes(
        pngBytes,
        rect: const CropRect(left: 0, top: 0, width: 0.999, height: 0.999),
      );
      expect(roundedFull.bytes, equals(pngBytes));
      expect(roundedFull.isOriginal, isTrue);
      final partial = await cropImageBytes(
        pngBytes,
        rect: const CropRect(left: 0.5, top: 0, width: 0.5, height: 0.5),
      );
      expect(partial.isOriginal, isFalse);
    });
    test('maxPixels precheck rejects huge headers and <= 0 disables', () async {
      await expectLater(
        cropImageBytes(_hugePngHeader(), rect: CropRect.full, maxPixels: 100),
        _throwsCropError(ImageCropErrorCode.tooLarge),
      );
      await expectLater(
        cropImageBytes(pngBytes, rect: CropRect.full, maxPixels: 100),
        _throwsCropError(ImageCropErrorCode.tooLarge),
      );
      for (final maxPixels in <int>[0, -1]) {
        final result = await cropImageBytes(
          pngBytes,
          rect: const CropRect(left: 0.5, top: 0, width: 0.5, height: 0.5),
          maxPixels: maxPixels,
        );
        expect(<int>[result.width, result.height], <int>[20, 15]);
        _expectPixelNear(
          img.decodeImage(result.bytes)!,
          5,
          5,
          (0, 200, 0),
          0,
          reason: 'maxPixels $maxPixels',
        );
      }
    });
    test('throws invalidRect for invalid rectangles', () async {
      for (final rect in <CropRect>[
        const _InvalidRect(overrideLeft: -0.1),
        const _InvalidRect(overrideWidth: 0),
        const _InvalidRect(overrideLeft: 0.6, overrideWidth: 0.6),
        const _InvalidRect(overrideTop: double.nan),
      ]) {
        await expectLater(
          cropImageBytes(pngBytes, rect: rect),
          _throwsCropError(ImageCropErrorCode.invalidRect),
        );
      }
    });
    test('throws decodeFailed, unsupportedFormat, and tooLarge', () async {
      final corrupt = Uint8List.fromList(<int>[
        ...pngBytes.sublist(0, 8),
        ...List<int>.filled(64, 0),
      ]);
      for (final (bytes, code) in <(Uint8List, ImageCropErrorCode)>[
        (Uint8List(0), ImageCropErrorCode.decodeFailed),
        (
          Uint8List.fromList(utf8.encode('plain text')),
          ImageCropErrorCode.unsupportedFormat,
        ),
        (corrupt, ImageCropErrorCode.decodeFailed),
        (_asApng(pngBytes), ImageCropErrorCode.unsupportedFormat),
        (_fakeVp8xWebp(0x02), ImageCropErrorCode.unsupportedFormat),
      ]) {
        await expectLater(
          cropImageBytes(bytes, rect: CropRect.full),
          _throwsCropError(code),
        );
      }
    });
  });
  group('実フィクスチャの正立化・部分切り抜き・メタデータ除去', () {
    const secrets = <String>[
      'SardryCam',
      'Model-X',
      'Sardry Secret',
      'Sardry Secret Png Text',
      'Sardry Secret iTXt',
      'Sardry Secret Xmp Creator',
    ];
    const topHalf = CropRect(left: 0, top: 0, width: 1, height: 0.5);
    void expectNoMetadata(Uint8List output, String mime, String reason) {
      final text = latin1.decode(output, allowInvalid: true);
      for (final secret in secrets) {
        expect(text, isNot(contains(secret)), reason: '$reason $secret');
      }
      if (mime == 'image/jpeg') {
        final exif = img.decodeJpgExif(output);
        expect(exif == null || exif.isEmpty, isTrue, reason: '$reason exif');
      } else if (mime == 'image/png') {
        for (final type in <String>['eXIf', 'tEXt', 'iTXt']) {
          expect(text, isNot(contains(type)), reason: '$reason $type');
        }
      } else {
        for (final type in <String>['EXIF', 'XMP ']) {
          expect(text, isNot(contains(type)), reason: '$reason $type');
        }
      }
    }

    test('prepareImageForCrop が実フィクスチャを正立化しメタデータを除去する', () async {
      for (final (name, mime, _, width, height) in _fixtures) {
        final preview = await prepareImageForCrop(_fixture(name));
        expect(preview.mimeType, mime, reason: name);
        expect(_mimeOf(preview.previewBytes), mime, reason: name);
        expect(
          <int>[preview.imageWidth, preview.imageHeight],
          <int>[width, height],
        );
        final decoded = img.decodeImage(preview.previewBytes)!;
        _expectPixelNear(
          decoded,
          4,
          4,
          _fixtureColor(mime),
          _fixtureTolerance(mime),
          reason: '$name top-left',
        );
        expectNoMetadata(preview.previewBytes, mime, '$name prepare');
      }
    });
    test('cropImageBytes が実フィクスチャを向きに従って部分切り抜きする', () async {
      for (final (name, mime, format, width, height) in _fixtures) {
        final cropped = await cropImageBytes(_fixture(name), rect: topHalf);
        expect(cropped.format, format, reason: name);
        expect(cropped.mimeType, mime, reason: name);
        expect(<int>[cropped.width, cropped.height], <int>[width, height ~/ 2]);
        expect(cropped.isOriginal, isFalse, reason: name);
        expectNoMetadata(cropped.bytes, mime, '$name crop');
      }
    });
    test('full passthrough and returnOriginalIfFull: false', () async {
      for (final (name, mime, format, width, height) in _fixtures) {
        final input = _fixture(name);
        final passthrough = await cropImageBytes(input, rect: CropRect.full);
        expect(passthrough.bytes, equals(input), reason: name);
        expect(passthrough.format, format, reason: name);
        expect(passthrough.mimeType, mime, reason: name);
        expect(
          <int>[passthrough.width, passthrough.height],
          <int>[width, height],
        );
        expect(passthrough.isOriginal, isTrue, reason: name);
        final reencoded = await cropImageBytes(
          input,
          rect: CropRect.full,
          returnOriginalIfFull: false,
        );
        expect(reencoded.format, format, reason: name);
        expect(reencoded.mimeType, mime, reason: name);
        expect(<int>[reencoded.width, reencoded.height], <int>[width, height]);
        expect(reencoded.isOriginal, isFalse, reason: name);
        expect(reencoded.bytes, isNot(equals(input)), reason: name);
        expectNoMetadata(reencoded.bytes, mime, '$name reencoded');
      }
      final jpeg = _fixture('sample_exif_gps_orient6.jpg');
      final passthrough = await cropImageBytes(jpeg, rect: CropRect.full);
      expect(img.decodeJpgExif(passthrough.bytes)?.imageIfd.orientation, 6);
    });
    test('quality <= 0 や > 100 は 1..100 に丸められ JPEG / WebP とも失敗しない', () async {
      final jpeg = _fixture('sample_exif_gps_orient6.jpg');
      final webp = _fixture('sample_exif_orient8.webp');
      for (final q in const [-5, 0, 500]) {
        final croppedJpg = await cropImageBytes(
          jpeg,
          rect: topHalf,
          quality: q,
        );
        expect(croppedJpg.format, ImageCropFormat.jpeg);
        expect(img.decodeJpg(croppedJpg.bytes), isNotNull);

        final croppedWebp = await cropImageBytes(
          webp,
          rect: topHalf,
          quality: q,
        );
        expect(croppedWebp.format, ImageCropFormat.webp);
        expect(img.decodeWebP(croppedWebp.bytes), isNotNull);

        final previewJpg = await prepareImageForCrop(
          jpeg,
          maxDimension: 12,
          quality: q,
        );
        expect(img.decodeJpg(previewJpg.previewBytes), isNotNull);
      }
    });
  });
}
