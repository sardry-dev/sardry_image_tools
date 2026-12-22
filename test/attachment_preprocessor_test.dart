// prepareAttachments の前処理（HEIC 変換・メタデータ除去・未変換 HEIC 確認）のテスト。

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

class _ConfirmCall {
  _ConfirmCall(this.names, this.hasOtherFiles);

  final List<String> names;
  final bool hasOtherFiles;
}

class _Warning {
  _Warning(this.message, this.error, this.stackTrace);

  final String message;
  final Object? error;
  final StackTrace? stackTrace;
}

void main() {
  late Uint8List jpeg;
  late Uint8List png;
  late Uint8List webp;
  late Uint8List heic;

  setUpAll(() {
    jpeg = _fixture('sample_exif_gps_orient6.jpg');
    png = _fixture('sample_exif_orient3.png');
    webp = _fixture('sample_exif_orient8.webp');
    heic = _fixture('sample_with_gps.heic');
  });

  test('非 HEIC の画像をサニタイズし順序を維持する', () async {
    final confirmCalls = <_ConfirmCall>[];
    final prepared = await prepareAttachments(
      [
        RawAttachment('a.jpg', jpeg),
        RawAttachment('b.png', png),
        RawAttachment('c.webp', webp),
      ],
      heicConverter: (bytes, {int quality = 90}) async => null,
      confirmMetadataStripFailed: (names, {required hasOtherFiles}) async =>
          false,
      confirmUnconvertedHeic: (names, {required hasOtherFiles}) async {
        confirmCalls.add(_ConfirmCall(names, hasOtherFiles));
        return false;
      },
    );

    expect(prepared.map((f) => f.name), ['a.jpg', 'b.png', 'c.webp']);
    expect(confirmCalls, isEmpty);

    final jpgExif = img.decodeJpgExif(prepared[0].bytes);
    expect(jpgExif?.imageIfd.orientation, 6);
    expect(jpgExif?.hasTag(0x8825), isFalse);
    expect(
      latin1.decode(prepared[0].bytes, allowInvalid: true),
      isNot(contains('SardryCam')),
    );
    expect(img.decodePng(prepared[1].bytes), isNotNull);
    expect(
      latin1.decode(prepared[1].bytes, allowInvalid: true),
      isNot(contains('SardryCam')),
    );
    expect(img.decodeWebP(prepared[2].bytes), isNotNull);
    expect(
      latin1.decode(prepared[2].bytes, allowInvalid: true),
      isNot(contains('SardryCam')),
    );
  });

  test('HEIC 変換成功時は確認なしで .jpg にリネームし EXIF を除去する', () async {
    var confirmCalls = 0;
    Uint8List? receivedBytes;
    int? receivedQuality;
    final prepared = await prepareAttachments(
      [RawAttachment('photo.heic', heic)],
      heicConverter: (bytes, {int quality = 90}) async {
        receivedBytes = bytes;
        receivedQuality = quality;
        return jpeg;
      },
      confirmMetadataStripFailed: (names, {required hasOtherFiles}) async =>
          false,
      confirmUnconvertedHeic: (names, {required hasOtherFiles}) async {
        confirmCalls++;
        return false;
      },
    );

    expect(confirmCalls, 0);
    expect(receivedBytes, heic);
    expect(receivedQuality, 90);
    expect(prepared, hasLength(1));
    expect(prepared.single.name, 'photo.jpg');
    final exif = img.decodeJpgExif(prepared.single.bytes);
    expect(exif?.imageIfd.orientation, 6);
    expect(exif?.hasTag(0x8825), isFalse);
    expect(
      latin1.decode(prepared.single.bytes, allowInvalid: true),
      isNot(contains('SardryCam')),
    );
  });

  test('HEIC 変換不可時は確認を 1 回呼び、false で除外する', () async {
    final confirmCalls = <_ConfirmCall>[];
    final prepared = await prepareAttachments(
      [RawAttachment('photo.heic', heic)],
      heicConverter: (bytes, {int quality = 90}) async => null,
      confirmMetadataStripFailed: (names, {required hasOtherFiles}) async =>
          false,
      confirmUnconvertedHeic: (names, {required hasOtherFiles}) async {
        confirmCalls.add(_ConfirmCall(names, hasOtherFiles));
        return false;
      },
    );

    expect(confirmCalls, hasLength(1));
    expect(confirmCalls.single.names, ['photo.heic']);
    expect(confirmCalls.single.hasOtherFiles, isFalse);
    expect(prepared, isEmpty);
  });

  test('HEIC 変換不可時に確認が true なら元の HEIC のまま返す', () async {
    final confirmCalls = <_ConfirmCall>[];
    final prepared = await prepareAttachments(
      [RawAttachment('photo.heic', heic)],
      heicConverter: (bytes, {int quality = 90}) async => null,
      confirmMetadataStripFailed: (names, {required hasOtherFiles}) async =>
          false,
      confirmUnconvertedHeic: (names, {required hasOtherFiles}) async {
        confirmCalls.add(_ConfirmCall(names, hasOtherFiles));
        return true;
      },
    );

    expect(confirmCalls, hasLength(1));
    expect(confirmCalls.single.names, ['photo.heic']);
    expect(confirmCalls.single.hasOtherFiles, isFalse);
    expect(prepared, hasLength(1));
    expect(prepared.single.name, 'photo.heic');
    expect(prepared.single.bytes, heic);
  });

  test('複数ファイル（JPEG + HEIC ×2）で確認は 1 回だけ呼ばれる', () async {
    final confirmCalls = <_ConfirmCall>[];
    Future<bool> confirm(
      List<String> names, {
      required bool hasOtherFiles,
    }) async {
      confirmCalls.add(_ConfirmCall(names, hasOtherFiles));
      return false;
    }

    final excluded = await prepareAttachments(
      [
        RawAttachment('a.heic', heic),
        RawAttachment('b.jpg', jpeg),
        RawAttachment('c.heif', heic),
      ],
      heicConverter: (bytes, {int quality = 90}) async => null,
      confirmMetadataStripFailed: (names, {required hasOtherFiles}) async =>
          false,
      confirmUnconvertedHeic: confirm,
    );
    expect(confirmCalls, hasLength(1));
    expect(confirmCalls.single.names, ['a.heic', 'c.heif']);
    expect(confirmCalls.single.hasOtherFiles, isTrue);
    expect(excluded.map((f) => f.name), ['b.jpg']);
    expect(
      latin1.decode(excluded.single.bytes, allowInvalid: true),
      isNot(contains('SardryCam')),
    );

    confirmCalls.clear();
    final all = await prepareAttachments(
      [
        RawAttachment('a.heic', heic),
        RawAttachment('b.jpg', jpeg),
        RawAttachment('c.heif', heic),
      ],
      heicConverter: (bytes, {int quality = 90}) async => null,
      confirmMetadataStripFailed: (names, {required hasOtherFiles}) async =>
          false,
      confirmUnconvertedHeic: (names, {required hasOtherFiles}) async {
        confirmCalls.add(_ConfirmCall(names, hasOtherFiles));
        return true;
      },
    );
    expect(confirmCalls, hasLength(1));
    expect(confirmCalls.single.names, ['a.heic', 'c.heif']);
    expect(confirmCalls.single.hasOtherFiles, isTrue);
    expect(all.map((f) => f.name), ['a.heic', 'b.jpg', 'c.heif']);
    expect(all[0].bytes, heic);
    expect(all[2].bytes, heic);
    expect(img.decodeJpgExif(all[1].bytes)?.imageIfd.orientation, 6);
    expect(
      latin1.decode(all[1].bytes, allowInvalid: true),
      isNot(contains('SardryCam')),
    );
  });

  test('converter が非 JPEG を返す場合は未変換扱いにして警告する', () async {
    final warnings = <_Warning>[];
    final confirmCalls = <_ConfirmCall>[];
    final pngBytes = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 1, 2, 3]);
    final prepared = await prepareAttachments(
      [RawAttachment('photo.heic', heic)],
      heicConverter: (bytes, {int quality = 90}) async => pngBytes,
      confirmMetadataStripFailed: (names, {required hasOtherFiles}) async =>
          false,
      confirmUnconvertedHeic: (names, {required hasOtherFiles}) async {
        confirmCalls.add(_ConfirmCall(names, hasOtherFiles));
        return false;
      },
      onWarning: (message, [error, stackTrace]) {
        warnings.add(_Warning(message, error, stackTrace));
      },
    );

    expect(confirmCalls, hasLength(1));
    expect(confirmCalls.single.names, ['photo.heic']);
    expect(prepared, isEmpty);
    expect(warnings, hasLength(1));
    expect(warnings.single.message, contains('HEIC 変換結果が JPEG ではありません'));
    expect(warnings.single.message, contains('photo.heic'));
    expect(warnings.single.error, isNull);
  });

  test('converter が例外を投げる場合は未変換扱いにして警告する', () async {
    final warnings = <_Warning>[];
    final confirmCalls = <_ConfirmCall>[];
    final prepared = await prepareAttachments(
      [RawAttachment('photo.heic', heic)],
      heicConverter: (bytes, {int quality = 90}) async {
        throw StateError('conversion failed');
      },
      confirmMetadataStripFailed: (names, {required hasOtherFiles}) async =>
          false,
      confirmUnconvertedHeic: (names, {required hasOtherFiles}) async {
        confirmCalls.add(_ConfirmCall(names, hasOtherFiles));
        return true;
      },
      onWarning: (message, [error, stackTrace]) {
        warnings.add(_Warning(message, error, stackTrace));
      },
    );

    expect(confirmCalls, hasLength(1));
    expect(prepared, hasLength(1));
    expect(prepared.single.name, 'photo.heic');
    expect(prepared.single.bytes, heic);
    expect(warnings, hasLength(1));
    expect(warnings.single.message, contains('HEIC の変換に失敗しました'));
    expect(warnings.single.message, contains('photo.heic'));
    expect(warnings.single.error, isA<StateError>());
    expect(warnings.single.stackTrace, isNotNull);
  });

  test('converter が空バイト列を返す場合は未変換扱いにして警告する', () async {
    final warnings = <_Warning>[];
    final confirmCalls = <_ConfirmCall>[];
    final prepared = await prepareAttachments(
      [RawAttachment('photo.heic', heic)],
      heicConverter: (bytes, {int quality = 90}) async => Uint8List(0),
      confirmMetadataStripFailed: (names, {required hasOtherFiles}) async =>
          false,
      confirmUnconvertedHeic: (names, {required hasOtherFiles}) async {
        confirmCalls.add(_ConfirmCall(names, hasOtherFiles));
        return false;
      },
      onWarning: (message, [error, stackTrace]) {
        warnings.add(_Warning(message, error, stackTrace));
      },
    );

    expect(confirmCalls, hasLength(1));
    expect(confirmCalls.single.names, ['photo.heic']);
    expect(prepared, isEmpty);
    expect(warnings, hasLength(1));
    expect(warnings.single.message, contains('HEIC 変換結果が JPEG ではありません'));
  });

  test('空リストでは確認コールバックを呼ばず空を返す', () async {
    var confirmCalls = 0;
    final prepared = await prepareAttachments(
      const [],
      heicConverter: (bytes, {int quality = 90}) async {
        fail('converter should not be called');
      },
      confirmMetadataStripFailed: (names, {required hasOtherFiles}) async =>
          false,
      confirmUnconvertedHeic: (names, {required hasOtherFiles}) async {
        confirmCalls++;
        return true;
      },
    );

    expect(prepared, isEmpty);
    expect(confirmCalls, 0);
  });

  test('HEIC 変換結果が JPEG マジックを持つ場合だけ変換成功とする', () async {
    final prepared = await prepareAttachments(
      [RawAttachment('photo.heic', heic)],
      heicConverter: (bytes, {int quality = 90}) async => jpeg,
      confirmMetadataStripFailed: (names, {required hasOtherFiles}) async =>
          false,
      confirmUnconvertedHeic: (names, {required hasOtherFiles}) async => false,
    );

    expect(prepared, hasLength(1));
    expect(prepared.single.name, 'photo.jpg');
    expect(_startsWith(prepared.single.bytes, [0xFF, 0xD8, 0xFF]), isTrue);
    expect(img.decodeJpgExif(prepared.single.bytes)?.hasTag(0x8825), isFalse);
  });

  group('メタデータ除去失敗時の確認', () {
    final brokenJpeg = Uint8List.fromList([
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

    test('破損 JPEG は確認 false で除外し、警告と確認を 1 回ずつ出す', () async {
      final confirmCalls = <_ConfirmCall>[];
      final warnings = <_Warning>[];
      final prepared = await prepareAttachments(
        [RawAttachment('broken.jpg', brokenJpeg)],
        heicConverter: (bytes, {int quality = 90}) async => null,
        confirmUnconvertedHeic: (names, {required hasOtherFiles}) async =>
            fail('confirmUnconvertedHeic should not be called'),
        confirmMetadataStripFailed: (names, {required hasOtherFiles}) async {
          confirmCalls.add(_ConfirmCall(names, hasOtherFiles));
          return false;
        },
        onWarning: (message, [error, stackTrace]) {
          warnings.add(_Warning(message, error, stackTrace));
        },
      );

      expect(prepared, isEmpty);
      expect(confirmCalls, hasLength(1));
      expect(confirmCalls.single.names, ['broken.jpg']);
      expect(confirmCalls.single.hasOtherFiles, isFalse);
      expect(warnings, hasLength(1));
      expect(warnings.single.message, contains('画像メタデータを除去できませんでした'));
      expect(warnings.single.message, contains('broken.jpg'));
    });

    test('破損 JPEG は確認 true で元バイトのまま返す', () async {
      final confirmCalls = <_ConfirmCall>[];
      final prepared = await prepareAttachments(
        [RawAttachment('broken.jpg', brokenJpeg)],
        heicConverter: (bytes, {int quality = 90}) async => null,
        confirmUnconvertedHeic: (names, {required hasOtherFiles}) async =>
            fail('confirmUnconvertedHeic should not be called'),
        confirmMetadataStripFailed: (names, {required hasOtherFiles}) async {
          confirmCalls.add(_ConfirmCall(names, hasOtherFiles));
          return true;
        },
      );

      expect(confirmCalls, hasLength(1));
      expect(confirmCalls.single.names, ['broken.jpg']);
      expect(confirmCalls.single.hasOtherFiles, isFalse);
      expect(prepared, hasLength(1));
      expect(prepared.single.name, 'broken.jpg');
      expect(prepared.single.bytes, brokenJpeg);
    });

    test('正常 JPEG と破損 JPEG の混在で確認は 1 回、false なら正常のみ残る', () async {
      final confirmCalls = <_ConfirmCall>[];
      final prepared = await prepareAttachments(
        [
          RawAttachment('good.jpg', jpeg),
          RawAttachment('broken.jpg', brokenJpeg),
          RawAttachment('note.txt', Uint8List.fromList(utf8.encode('hello'))),
        ],
        heicConverter: (bytes, {int quality = 90}) async => null,
        confirmUnconvertedHeic: (names, {required hasOtherFiles}) async =>
            fail('confirmUnconvertedHeic should not be called'),
        confirmMetadataStripFailed: (names, {required hasOtherFiles}) async {
          confirmCalls.add(_ConfirmCall(names, hasOtherFiles));
          return false;
        },
      );

      expect(confirmCalls, hasLength(1));
      expect(confirmCalls.single.names, ['broken.jpg']);
      expect(confirmCalls.single.hasOtherFiles, isTrue);
      expect(prepared.map((f) => f.name), ['good.jpg', 'note.txt']);
      expect(img.decodeJpgExif(prepared[0].bytes)?.hasTag(0x8825), isFalse);
      expect(prepared[1].bytes, Uint8List.fromList(utf8.encode('hello')));
    });

    test('正常 JPEG と破損 JPEG の混在で true なら元の順序で全件返す', () async {
      final confirmCalls = <_ConfirmCall>[];
      final prepared = await prepareAttachments(
        [
          RawAttachment('broken.jpg', brokenJpeg),
          RawAttachment('good.jpg', jpeg),
          RawAttachment('broken2.jpg', brokenJpeg),
        ],
        heicConverter: (bytes, {int quality = 90}) async => null,
        confirmUnconvertedHeic: (names, {required hasOtherFiles}) async =>
            fail('confirmUnconvertedHeic should not be called'),
        confirmMetadataStripFailed: (names, {required hasOtherFiles}) async {
          confirmCalls.add(_ConfirmCall(names, hasOtherFiles));
          return true;
        },
      );

      expect(confirmCalls, hasLength(1));
      expect(confirmCalls.single.names, ['broken.jpg', 'broken2.jpg']);
      expect(confirmCalls.single.hasOtherFiles, isTrue);
      expect(prepared.map((f) => f.name), [
        'broken.jpg',
        'good.jpg',
        'broken2.jpg',
      ]);
      expect(prepared[0].bytes, brokenJpeg);
      expect(prepared[2].bytes, brokenJpeg);
      expect(img.decodeJpgExif(prepared[1].bytes)?.hasTag(0x8825), isFalse);
    });

    test('非画像テキストは失敗扱いにならず確認も呼ばれない', () async {
      var confirmCalls = 0;
      final text = Uint8List.fromList(utf8.encode('plain text file'));
      final prepared = await prepareAttachments(
        [RawAttachment('note.txt', text)],
        heicConverter: (bytes, {int quality = 90}) async => null,
        confirmUnconvertedHeic: (names, {required hasOtherFiles}) async =>
            fail('confirmUnconvertedHeic should not be called'),
        confirmMetadataStripFailed: (names, {required hasOtherFiles}) async {
          confirmCalls++;
          return false;
        },
      );

      expect(confirmCalls, 0);
      expect(prepared, hasLength(1));
      expect(prepared.single.name, 'note.txt');
      expect(prepared.single.bytes, text);
    });

    test('HEIC 変換後の JPEG が破損している場合は .jpg 名と変換後バイトを確認対象にする', () async {
      final confirmCalls = <_ConfirmCall>[];
      final prepared = await prepareAttachments(
        [RawAttachment('photo.heic', heic)],
        heicConverter: (bytes, {int quality = 90}) async => brokenJpeg,
        confirmUnconvertedHeic: (names, {required hasOtherFiles}) async =>
            fail('confirmUnconvertedHeic should not be called'),
        confirmMetadataStripFailed: (names, {required hasOtherFiles}) async {
          confirmCalls.add(_ConfirmCall(names, hasOtherFiles));
          return true;
        },
      );

      expect(confirmCalls, hasLength(1));
      expect(confirmCalls.single.names, ['photo.jpg']);
      expect(confirmCalls.single.hasOtherFiles, isFalse);
      expect(prepared, hasLength(1));
      expect(prepared.single.name, 'photo.jpg');
      expect(prepared.single.bytes, brokenJpeg);
    });

    test('未変換 HEIC とメタデータ除去失敗が両方ある場合は各コールバックを 1 回呼ぶ', () async {
      final heicCalls = <_ConfirmCall>[];
      final stripCalls = <_ConfirmCall>[];
      final prepared = await prepareAttachments(
        [
          RawAttachment('photo.heic', heic),
          RawAttachment('broken.jpg', brokenJpeg),
        ],
        heicConverter: (bytes, {int quality = 90}) async => null,
        confirmUnconvertedHeic: (names, {required hasOtherFiles}) async {
          heicCalls.add(_ConfirmCall(names, hasOtherFiles));
          return false;
        },
        confirmMetadataStripFailed: (names, {required hasOtherFiles}) async {
          stripCalls.add(_ConfirmCall(names, hasOtherFiles));
          return false;
        },
      );

      expect(heicCalls, hasLength(1));
      expect(heicCalls.single.names, ['photo.heic']);
      expect(heicCalls.single.hasOtherFiles, isTrue);
      expect(stripCalls, hasLength(1));
      expect(stripCalls.single.names, ['broken.jpg']);
      expect(stripCalls.single.hasOtherFiles, isFalse);
      expect(prepared, isEmpty);
    });

    test(
      '未変換 HEIC を承認した後にメタデータ除去失敗の確認が来る場合は hasOtherFiles が true になる',
      () async {
        final heicCalls = <_ConfirmCall>[];
        final stripCalls = <_ConfirmCall>[];
        final prepared = await prepareAttachments(
          [
            RawAttachment('photo.heic', heic),
            RawAttachment('broken.jpg', brokenJpeg),
          ],
          heicConverter: (bytes, {int quality = 90}) async => null,
          confirmUnconvertedHeic: (names, {required hasOtherFiles}) async {
            heicCalls.add(_ConfirmCall(names, hasOtherFiles));
            return true;
          },
          confirmMetadataStripFailed: (names, {required hasOtherFiles}) async {
            stripCalls.add(_ConfirmCall(names, hasOtherFiles));
            return false;
          },
        );

        expect(heicCalls.single.hasOtherFiles, isTrue);
        expect(stripCalls.single.hasOtherFiles, isTrue);
        expect(prepared.map((f) => f.name), ['photo.heic']);
        expect(prepared.single.bytes, heic);
      },
    );

    test('HEIC 変換後 JPEG のメタデータ除去失敗警告は .jpg 名で記録される', () async {
      final warnings = <_Warning>[];
      await prepareAttachments(
        [RawAttachment('photo.heic', heic)],
        heicConverter: (bytes, {int quality = 90}) async => brokenJpeg,
        confirmUnconvertedHeic: (names, {required hasOtherFiles}) async =>
            fail('confirmUnconvertedHeic should not be called'),
        confirmMetadataStripFailed: (names, {required hasOtherFiles}) async =>
            false,
        onWarning: (message, [error, stackTrace]) {
          warnings.add(_Warning(message, error, stackTrace));
        },
      );

      expect(warnings, hasLength(1));
      expect(warnings.single.message, contains('photo.jpg'));
      expect(warnings.single.message, isNot(contains('photo.heic')));
    });
  });

  group('TIFF / SVG の前処理', () {
    test('正常な TIFF / SVG はダイアログなしでメタデータを除去する', () async {
      final tiff = img.encodeTiff(img.Image(width: 2, height: 2));
      final svg = Uint8List.fromList(
        utf8.encode(
          '<svg xmlns="http://www.w3.org/2000/svg">'
          '<title>Secret Title</title>'
          '<!-- secret comment -->'
          '<rect width="1" height="1"/>'
          '</svg>',
        ),
      );
      var confirmCalls = 0;
      var warningCalls = 0;
      final prepared = await prepareAttachments(
        [RawAttachment('photo.tiff', tiff), RawAttachment('drawing.svg', svg)],
        heicConverter: (bytes, {int quality = 90}) async => null,
        confirmUnconvertedHeic: (names, {required hasOtherFiles}) async =>
            fail('confirmUnconvertedHeic should not be called'),
        confirmMetadataStripFailed: (names, {required hasOtherFiles}) async {
          confirmCalls++;
          return false;
        },
        onWarning: (message, [error, stackTrace]) {
          warningCalls++;
        },
      );

      expect(confirmCalls, 0);
      expect(warningCalls, 0);
      expect(prepared.map((f) => f.name), ['photo.tiff', 'drawing.svg']);
      expect(prepared[0].bytes, isNot(tiff));
      final decoded = img.decodeTiff(prepared[0].bytes);
      expect(decoded, isNotNull);
      expect(decoded!.width, 2);
      expect(decoded.height, 2);
      final svgOutput = utf8.decode(prepared[1].bytes);
      expect(svgOutput, isNot(contains('Secret Title')));
      expect(svgOutput, isNot(contains('secret comment')));
      expect(svgOutput, contains('<rect width="1" height="1"/>'));
    });

    test(
      '破損 TIFF / SVG と RAW(DNG/CR2) は confirmMetadataStripFailed を呼ぶ',
      () async {
        final brokenTiff = Uint8List.fromList([
          0x49,
          0x49,
          0x2A,
          0x00,
          0xFF,
          0xFF,
          0xFF,
          0xFF,
        ]);
        final brokenSvg = Uint8List.fromList(utf8.encode('<svg><g></svg>'));
        final dng = Uint8List.fromList([
          0x49,
          0x49,
          0x2A,
          0x00,
          0x08,
          0x00,
          0x00,
          0x00,
          0x01,
          0x00,
          0x12,
          0xC6,
          0x01,
          0x00,
          0x04,
          0x00,
          0x00,
          0x00,
          0x01,
          0x04,
          0x00,
          0x00,
          0x00,
          0x00,
          0x00,
          0x00,
        ]);
        final cr2 = Uint8List.fromList([
          0x49,
          0x49,
          0x2A,
          0x00,
          0x10,
          0x00,
          0x00,
          0x00,
          0x43,
          0x52,
          0x02,
          0x00,
          0x00,
          0x00,
          0x00,
          0x00,
        ]);
        final confirmCalls = <_ConfirmCall>[];
        final prepared = await prepareAttachments(
          [
            RawAttachment('broken.tiff', brokenTiff),
            RawAttachment('broken.svg', brokenSvg),
            RawAttachment('raw.dng', dng),
            RawAttachment('raw.cr2', cr2),
          ],
          heicConverter: (bytes, {int quality = 90}) async => null,
          confirmUnconvertedHeic: (names, {required hasOtherFiles}) async =>
              fail('confirmUnconvertedHeic should not be called'),
          confirmMetadataStripFailed: (names, {required hasOtherFiles}) async {
            confirmCalls.add(_ConfirmCall(names, hasOtherFiles));
            return false;
          },
        );

        expect(confirmCalls, hasLength(1));
        expect(confirmCalls.single.names, [
          'broken.tiff',
          'broken.svg',
          'raw.dng',
          'raw.cr2',
        ]);
        expect(confirmCalls.single.hasOtherFiles, isFalse);
        expect(prepared, isEmpty);
      },
    );
  });
}
