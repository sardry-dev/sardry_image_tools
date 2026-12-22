import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:sardry_image_tools/sardry_image_tools.dart';

const _typeSizes = [0, 1, 1, 2, 4, 8, 1, 1, 2, 4, 8, 4, 8, 4];
Uint8List _hex(String hex) => Uint8List.fromList([
  for (final token in hex.split(' ')) int.parse(token, radix: 16),
]);

class _TiffTag {
  _TiffTag(this.tag, this.type, this.count, this.data, [this.k, this.d = 0]);
  final int tag, type, count;
  Uint8List data;
  final Object? k;
  final int d;
}

Uint8List _intData(List<int> values, int size, bool le) {
  final data = Uint8List(values.length * size);
  for (var i = 0; i < values.length; i++) {
    final v = values[i];
    for (var j = 0; j < size; j++) {
      data[i * size + j] = (v >> (8 * (le ? j : size - 1 - j))) & 0xFF;
    }
  }
  return data;
}

void _writeU16(Uint8List b, int o, int v, bool le) =>
    b.setRange(o, o + 2, _intData([v], 2, le));
void _writeU32(Uint8List b, int o, int v, bool le) =>
    b.setRange(o, o + 4, _intData([v], 4, le));
int _readU16(Uint8List b, int o, bool le) =>
    le ? b[o] | (b[o + 1] << 8) : (b[o] << 8) | b[o + 1];
int _readU32(Uint8List b, int o, bool le) => le
    ? b[o] | (b[o + 1] << 8) | (b[o + 2] << 16) | (b[o + 3] << 24)
    : (b[o] << 24) | (b[o + 1] << 16) | (b[o + 2] << 8) | b[o + 3];
_TiffTag _short(int tag, List<int> values, bool le) =>
    _TiffTag(tag, 3, values.length, _intData(values, 2, le));
_TiffTag _long(int tag, List<int> values, bool le) =>
    _TiffTag(tag, 4, values.length, _intData(values, 4, le));
_TiffTag _rational(int tag, int n, int d, bool le, [Object? shareKey]) =>
    _TiffTag(tag, 5, 1, _intData([n, d], 4, le), shareKey);
_TiffTag _ascii(int tag, String value) {
  final bytes = [...ascii.encode(value), 0];
  return _TiffTag(tag, 2, bytes.length, Uint8List.fromList(bytes));
}

_TiffTag _bytes(int tag, int type, List<int> b, [Object? k, int d = 0]) {
  return _TiffTag(tag, type, b.length, Uint8List.fromList(b), k, d);
}

class _TiffPage {
  _TiffPage(
    this.width,
    this.height,
    this.blocks, {
    this.tiled = false,
    this.orientation,
    this.icc,
    this.iccShareKey,
    this.extraTags = const [],
    this.shortPixelTags = false,
    this.includePixelTags = true,
    this.stripOffsetOverride,
    this.stripOffsetDeltas,
    this.stripOffsetTargetTag,
    this.duplicateStripOffsets = false,
  });
  final int width, height;
  final List<Uint8List> blocks;
  final bool tiled, shortPixelTags, includePixelTags, duplicateStripOffsets;
  final int? orientation, stripOffsetOverride, stripOffsetTargetTag;
  final List<int>? icc, stripOffsetDeltas;
  final Object? iccShareKey;
  final List<_TiffTag> extraTags;
}

Uint8List _buildTiff(bool le, List<_TiffPage> pages, {bool circular = false}) {
  final entriesPerPage = <List<_TiffTag>>[];
  for (final page in pages) {
    final byTag = <int, _TiffTag>{};
    final entries = <_TiffTag>[
      _short(0x0100, [page.width], le),
      _short(0x0101, [page.height], le),
      _short(0x0102, [8, 8, 8], le),
      _short(0x0103, [1], le),
      _short(0x0106, [2], le),
      _short(0x0115, [3], le),
      if (!page.tiled) _long(0x0116, [page.height], le),
      if (page.orientation != null) _short(0x0112, [page.orientation!], le),
      if (page.icc != null) _bytes(0x8773, 7, page.icc!, page.iccShareKey),
      ...page.extraTags,
    ];
    for (final e in entries) {
      byTag[e.tag] = e;
    }
    entries
      ..clear()
      ..addAll(byTag.values);
    if (page.includePixelTags) {
      _TiffTag pixelTag(int tag, List<int> values) => page.shortPixelTags
          ? _short(tag, values, le)
          : _long(tag, values, le);
      final offsetsTag = page.tiled ? 0x0144 : 0x0111;
      final zeros = List<int>.filled(page.blocks.length, 0);
      final counts = [for (final b in page.blocks) b.length];
      entries
        ..add(pixelTag(offsetsTag, zeros))
        ..add(pixelTag(offsetsTag == 0x0144 ? 0x0145 : 0x0117, counts));
    }
    entries.sort((a, b) => a.tag.compareTo(b.tag));
    entriesPerPage.add(entries);
  }
  var position = 8;
  final ifdOffsets = <int>[];
  for (final entries in entriesPerPage) {
    ifdOffsets.add(position);
    position += 2 + entries.length * 12 + 4;
  }
  final valueOffsets = <Map<_TiffTag, int>>[];
  final sharedOffsets = <Object, int>{};
  for (final entries in entriesPerPage) {
    final offsets = <_TiffTag, int>{};
    for (final entry in entries) {
      if (entry.data.length <= 4) continue;
      final key = entry.k;
      final shared = key != null ? sharedOffsets[key] : null;
      if (shared != null) {
        offsets[entry] = shared + entry.d;
      } else {
        position = (position + 1) & ~1;
        offsets[entry] = position;
        if (key != null) sharedOffsets[key] = position;
        position += entry.data.length;
      }
    }
    valueOffsets.add(offsets);
  }
  position = (position + 1) & ~1;
  final blockOffsets = <List<int>>[];
  for (final page in pages) {
    final offsets = <int>[];
    for (final block in page.blocks) {
      offsets.add(position);
      position += block.length;
    }
    blockOffsets.add(offsets);
  }
  for (var i = 0; i < pages.length; i++) {
    final page = pages[i];
    if (!page.includePixelTags) continue;
    final entries = entriesPerPage[i];
    final offsetsEntry = entries.firstWhere(
      (e) => e.tag == (page.tiled ? 0x0144 : 0x0111),
    );
    final offsets = List<int>.from(blockOffsets[i]);
    if (page.duplicateStripOffsets && offsets.length > 1) {
      offsets.fillRange(1, offsets.length, offsets[0]);
    }
    if (page.stripOffsetOverride != null) {
      offsets.fillRange(0, offsets.length, page.stripOffsetOverride);
    }
    if (page.stripOffsetDeltas != null) {
      final deltas = page.stripOffsetDeltas!;
      for (var j = 0; j < offsets.length && j < deltas.length; j++) {
        offsets[j] += deltas[j];
      }
    }
    if (page.stripOffsetTargetTag != null) {
      final target = entries.firstWhere(
        (e) => e.tag == page.stripOffsetTargetTag,
      );
      offsets.fillRange(0, offsets.length, valueOffsets[i][target]!);
    }
    offsetsEntry.data = _intData(offsets, page.shortPixelTags ? 2 : 4, le);
  }
  final out = Uint8List(position);
  out[0] = out[1] = le ? 0x49 : 0x4D;
  _writeU16(out, 2, 42, le);
  _writeU32(out, 4, 8, le);
  for (var i = 0; i < entriesPerPage.length; i++) {
    final entries = entriesPerPage[i];
    final base = ifdOffsets[i];
    _writeU16(out, base, entries.length, le);
    var eo = base + 2;
    for (final entry in entries) {
      _writeU16(out, eo, entry.tag, le);
      _writeU16(out, eo + 2, entry.type, le);
      _writeU32(out, eo + 4, entry.count, le);
      if (entry.data.length > 4) {
        _writeU32(out, eo + 8, valueOffsets[i][entry]!, le);
      } else {
        out.setRange(eo + 8, eo + 8 + entry.data.length, entry.data);
      }
      eo += 12;
    }
    final next = circular
        ? ifdOffsets[0]
        : (i + 1 < entriesPerPage.length ? ifdOffsets[i + 1] : 0);
    _writeU32(out, eo, next, le);
  }
  for (var i = 0; i < entriesPerPage.length; i++) {
    for (final entry in entriesPerPage[i]) {
      if (entry.data.length <= 4) continue;
      final offset = valueOffsets[i][entry]!;
      out.setRange(offset, offset + entry.data.length, entry.data);
    }
    for (var j = 0; j < pages[i].blocks.length; j++) {
      final block = pages[i].blocks[j];
      final offset = blockOffsets[i][j];
      out.setRange(offset, offset + block.length, block);
    }
  }
  return out;
}

typedef _EntryInfo = ({
  int tag,
  int type,
  int count,
  int entryOffset,
  int byteLength,
  int? valueOffset,
  Uint8List data,
});
typedef _IfdInfo = ({int offset, Map<int, _EntryInfo> entries, int nextOffset});
typedef _TiffStructure = ({bool le, int firstIfdOffset, List<_IfdInfo> ifds});
_TiffStructure _parseTiff(Uint8List bytes) {
  final le = bytes[0] == 0x49;
  final first = _readU32(bytes, 4, le);
  final ifds = <_IfdInfo>[];
  final visited = <int>{};
  var offset = first;
  while (offset != 0) {
    expect(offset >= 8 && offset <= bytes.length - 2, isTrue);
    expect(visited.add(offset), isTrue);
    final count = _readU16(bytes, offset, le);
    final tableEnd = offset + 2 + count * 12;
    expect(tableEnd + 4 <= bytes.length, isTrue);
    final entries = <int, _EntryInfo>{};
    var eo = offset + 2;
    for (var i = 0; i < count; i++) {
      final tag = _readU16(bytes, eo, le);
      final type = _readU16(bytes, eo + 2, le);
      final n = _readU32(bytes, eo + 4, le);
      final len = n * _typeSizes[type];
      int? valueOffset;
      final Uint8List data;
      if (len > 4) {
        valueOffset = _readU32(bytes, eo + 8, le);
        expect(valueOffset + len <= bytes.length, isTrue);
        data = Uint8List.sublistView(bytes, valueOffset, valueOffset + len);
      } else {
        data = Uint8List.sublistView(bytes, eo + 8, eo + 8 + len);
      }
      entries[tag] = (
        tag: tag,
        type: type,
        count: n,
        entryOffset: eo,
        byteLength: len,
        valueOffset: valueOffset,
        data: data,
      );
      eo += 12;
    }
    final next = _readU32(bytes, tableEnd, le);
    expect(next == 0 || (next >= 8 && next <= bytes.length - 2), isTrue);
    ifds.add((offset: offset, entries: entries, nextOffset: next));
    offset = next;
  }
  return (le: le, firstIfdOffset: first, ifds: ifds);
}

List<int> _entryValues(_EntryInfo e, bool le) {
  if (e.type == 3) {
    return [for (var i = 0; i < e.count; i++) _readU16(e.data, i * 2, le)];
  }
  if (e.type == 4) {
    return [for (var i = 0; i < e.count; i++) _readU32(e.data, i * 4, le)];
  }
  return e.data.toList();
}

Map<int, List<int>> _readTags(Uint8List bytes) {
  final s = _parseTiff(bytes);
  return {
    for (final e in s.ifds.first.entries.values) e.tag: _entryValues(e, s.le),
  };
}

void _expectIntegrity(Uint8List bytes) {
  final s = _parseTiff(bytes);
  for (final ifd in s.ifds) {
    for (final e in ifd.entries.values) {
      if (e.valueOffset != null) {
        expect([
          e.valueOffset!.isEven,
          e.valueOffset! >= 8,
          e.valueOffset! + e.byteLength <= bytes.length,
        ], everyElement(isTrue));
      } else if (!s.le && e.type == 3 && e.byteLength < 4) {
        for (var i = e.byteLength; i < 4; i++) {
          expect(bytes[e.entryOffset + 8 + i], 0);
        }
      }
    }
    for (final tag in const [0x0111, 0x0144]) {
      final offsets = ifd.entries[tag];
      if (offsets == null) continue;
      final counts = ifd.entries[tag == 0x0111 ? 0x0117 : 0x0145];
      expect(counts, isNotNull);
      expect(offsets.type, 4);
      expect(counts!.type, 4);
      final offs = _entryValues(offsets, s.le);
      final cnts = _entryValues(counts, s.le);
      expect(offs.length, cnts.length);
      for (var i = 0; i < offs.length; i++) {
        expect(offs[i].isEven, isTrue);
        expect(offs[i] + cnts[i] <= bytes.length, isTrue);
      }
    }
  }
}

Uint8List _rgb(int w, int h) => Uint8List.fromList([
  for (var i = 0; i < w * h * 3; i++) (i * 37 + 11) & 0xFF,
]);

Uint8List _rgbBytes(img.Image image) =>
    image.getBytes(order: img.ChannelOrder.rgb);
List<Uint8List> _tiles(Uint8List rgb, int w, int h, int tw, int th) => [
  for (var ty = 0; ty < h; ty += th)
    for (var tx = 0; tx < w; tx += tw)
      Uint8List.fromList([
        for (var y = 0; y < th; y++)
          for (var x = 0; x < tw; x++)
            for (var c = 0; c < 3; c++) rgb[((ty + y) * w + tx + x) * 3 + c],
      ]),
];

SanitizeResult _strip(Uint8List input) =>
    stripImageMetadataKeepingOrientationWithResult(input);
void _expectFailed(Uint8List input) {
  final result = _strip(input);
  expect(result.failed, isTrue);
  expect(result.bytes, input);
}

void main() {
  group('TIFF メタデータ除去', () {
    for (final le in [true, false]) {
      final endian = le ? 'LE' : 'BE';
      test('$endian で EXIF/GPS/XMP/Software 等を除去し画素と ICC を保持する', () {
        final rgb = _rgb(2, 2);
        final icc = ascii.encode('FAKE_ICC_PROFILE_DATA_1234');
        final input = _buildTiff(le, [
          _TiffPage(
            2,
            2,
            [rgb],
            orientation: 6,
            icc: icc,
            extraTags: [
              _ascii(0x010D, 'SecretDocumentName'),
              _ascii(0x010E, 'SecretImageDescription'),
              _ascii(0x010F, 'SardryCam'),
              _ascii(0x0110, 'Model-X'),
              _ascii(0x0131, 'SecretSoftware'),
              _ascii(0x0132, '2024:05:06 12:34:56'),
              _ascii(0x013B, 'SecretArtist'),
              _ascii(0x013C, 'SecretHostComputer'),
              _ascii(0x8298, 'SecretCopyright'),
              _long(0x8769, [0], le),
              _long(0x8825, [0], le),
              _bytes(
                0x02BC,
                7,
                utf8.encode('<x:xmpmeta>SecretXMP</x:xmpmeta>'),
              ),
              _bytes(0x83BB, 7, ascii.encode('SecretIPTC')),
              _bytes(0x8649, 7, ascii.encode('Photoshop 3.0 SecretIRB')),
              _bytes(0x927C, 7, ascii.encode('SecretMakerNote')),
              _rational(0x011A, 72, 1, le),
            ],
          ),
        ]);
        final result = _strip(input);
        expect(result.failed, isFalse);
        final text = latin1.decode(result.bytes, allowInvalid: true);
        for (final secret
            in 'SecretDocumentName|SecretImageDescription|SardryCam|Model-X|SecretSoftware|2024:05:06|SecretArtist|SecretHostComputer|SecretCopyright|SecretXMP|SecretIPTC|SecretIRB|SecretMakerNote'
                .split('|')) {
          expect(text, isNot(contains(secret)));
        }
        final decoded = img.decodeTiff(result.bytes)!;
        expect(decoded.width, 2);
        expect(decoded.height, 2);
        expect(_rgbBytes(decoded), rgb);
        final tags = _readTags(result.bytes);
        expect(tags[0x0112], [6]);
        expect(tags[0x8773], icc);
        expect(tags[0x011A], isNotNull);
        for (final removed in [0x010F, 0x02BC, 0x8769, 0x8825]) {
          expect(tags.containsKey(removed), isFalse);
        }
        final keys = tags.keys.toList();
        expect(keys, orderedEquals([...keys]..sort()));
      });
    }
    test('Orientation 2..8 と ICC プロファイルを保持する', () {
      final icc = [0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07];
      for (final le in [true, false]) {
        for (var orientation = 2; orientation <= 8; orientation++) {
          final input = _buildTiff(le, [
            _TiffPage(1, 1, [_rgb(1, 1)], orientation: orientation, icc: icc),
          ]);
          final result = _strip(input);
          expect(result.failed, isFalse);
          final tags = _readTags(result.bytes);
          expect(tags[0x0112], [orientation]);
          expect(tags[0x8773], icc);
          expect(img.decodeTiff(result.bytes)!.width, 1);
        }
      }
    });
    test('マルチページは通常ページを保持しサムネイル IFD を除外する', () {
      final main1 = _rgb(2, 2);
      final thumb = _rgb(1, 1);
      final main2 = _rgb(3, 2);
      final input = _buildTiff(true, [
        _TiffPage(2, 2, [main1], extraTags: [_ascii(0x0131, 'SecretPage0')]),
        _TiffPage(
          1,
          1,
          [thumb],
          extraTags: [
            _long(0x00FE, [1], true),
            _ascii(0x0131, 'SecretThumbnail'),
          ],
        ),
        _TiffPage(3, 2, [main2], extraTags: [_ascii(0x0131, 'SecretPage2')]),
      ]);
      final result = _strip(input);
      expect(result.failed, isFalse);
      final text = latin1.decode(result.bytes, allowInvalid: true);
      for (final secret in 'SecretPage0|SecretThumbnail|SecretPage2'.split(
        '|',
      )) {
        expect(text, isNot(contains(secret)));
      }
      final decoded = img.decodeTiff(result.bytes)!;
      expect(decoded.width, 2);
      expect(decoded.height, 2);
      expect(decoded.numFrames, 2);
      expect(decoded.getFrame(1).width, 3);
      expect(decoded.getFrame(1).height, 2);
    });
    test('旧式 SubfileType=2 とページ 0 の縮小サムネイルを除外する', () {
      final main1 = _rgb(2, 2), thumb = _rgb(1, 1), main2 = _rgb(3, 2);
      final reduced = _long(0x00FE, [1], true);
      final oldStyle = _buildTiff(true, [
        _TiffPage(2, 2, [main1]),
        _TiffPage(
          1,
          1,
          [thumb],
          extraTags: [
            _short(0x00FF, [2], true),
            _ascii(0x0131, 'SecretOldThumbnail'),
          ],
        ),
        _TiffPage(3, 2, [main2]),
      ]);
      final oldResult = _strip(oldStyle);
      expect(oldResult.failed, isFalse);
      _expectIntegrity(oldResult.bytes);
      expect(
        latin1.decode(oldResult.bytes, allowInvalid: true),
        isNot(contains('SecretOldThumbnail')),
      );
      final oldDecoded = img.decodeTiff(oldResult.bytes)!;
      expect(
        [oldDecoded.numFrames, oldDecoded.width, oldDecoded.getFrame(1).width],
        [2, 2, 3],
      );
      final page0 = _buildTiff(true, [
        _TiffPage(
          1,
          1,
          [thumb],
          extraTags: [reduced, _ascii(0x0131, 'SecretPage0Thumbnail')],
        ),
        _TiffPage(2, 2, [main1]),
      ]);
      final page0Result = _strip(page0);
      expect(page0Result.failed, isFalse);
      expect(
        latin1.decode(page0Result.bytes, allowInvalid: true),
        isNot(contains('SecretPage0Thumbnail')),
      );
      final page0Decoded = img.decodeTiff(page0Result.bytes)!;
      expect(
        [page0Decoded.numFrames, page0Decoded.width, page0Decoded.height],
        [1, 2, 2],
      );
      final allReduced = _buildTiff(true, [
        _TiffPage(1, 1, [thumb], extraTags: [reduced]),
        _TiffPage(2, 2, [main1], extraTags: [reduced]),
      ]);
      final allResult = _strip(allReduced);
      expect(allResult.failed, isFalse);
      final allDecoded = img.decodeTiff(allResult.bytes)!;
      expect([allDecoded.numFrames, allDecoded.width], [1, 1]);
    });
    test('タイル TIFF のタイルデータとオフセットを再構成する', () {
      final rgb = _rgb(4, 4);
      final tiles = _tiles(rgb, 4, 4, 2, 2);
      final input = _buildTiff(false, [
        _TiffPage(
          4,
          4,
          tiles,
          tiled: true,
          extraTags: [
            _short(0x0142, [2], false),
            _short(0x0143, [2], false),
            _ascii(0x0131, 'SecretTileSoftware'),
          ],
        ),
      ]);
      final result = _strip(input);
      expect(result.failed, isFalse);
      expect(
        latin1.decode(result.bytes, allowInvalid: true),
        isNot(contains('SecretTileSoftware')),
      );
      final decoded = img.decodeTiff(result.bytes)!;
      expect(decoded.width, 4);
      expect(decoded.height, 4);
      expect(_rgbBytes(decoded), rgb);
      final tags = _readTags(result.bytes);
      expect(tags.containsKey(0x0144), isTrue);
      expect(tags.containsKey(0x0145), isTrue);
      expect(tags.containsKey(0x0111), isFalse);
      expect(tags.containsKey(0x0117), isFalse);
    });
    for (final le in [true, false]) {
      final endian = le ? 'LE' : 'BE';
      test('$endian で SHORT の StripOffsets/ByteCounts を LONG に書き換える', () {
        final rgb1 = _rgb(1, 1);
        final inlineInput = _buildTiff(le, [
          _TiffPage(1, 1, [rgb1], shortPixelTags: true),
        ]);
        final inInline = _parseTiff(inlineInput).ifds.single.entries;
        expect(
          [
            inInline[0x0111]!.type,
            inInline[0x0111]!.valueOffset,
            inInline[0x0117]!.type,
            inInline[0x0117]!.valueOffset,
          ],
          [3, null, 3, null],
        );
        final inlineResult = _strip(inlineInput);
        expect(inlineResult.failed, isFalse);
        final outInline = _parseTiff(inlineResult.bytes).ifds.single.entries;
        expect(
          [
            outInline[0x0111]!.type,
            outInline[0x0117]!.type,
            outInline[0x0111]!.count,
            outInline[0x0117]!.count,
          ],
          [4, 4, 1, 1],
        );
        final inlineOffsets = _entryValues(outInline[0x0111]!, le);
        expect(inlineOffsets, hasLength(1));
        expect(
          inlineOffsets.single.isEven &&
              inlineOffsets.single + rgb1.length <= inlineResult.bytes.length,
          isTrue,
        );
        expect(_entryValues(outInline[0x0117]!, le), [rgb1.length]);
        expect(_rgbBytes(img.decodeTiff(inlineResult.bytes)!), rgb1);
        final rgb3 = _rgb(1, 3);
        final blocks = [
          for (var row = 0; row < 3; row++)
            Uint8List.fromList(rgb3.sublist(row * 3, row * 3 + 3)),
        ];
        final externalInput = _buildTiff(le, [
          _TiffPage(
            1,
            3,
            blocks,
            shortPixelTags: true,
            extraTags: [
              _long(0x0116, [1], le),
            ],
          ),
        ]);
        final inExternal = _parseTiff(externalInput).ifds.single.entries;
        expect(
          [
            inExternal[0x0111]!.type,
            inExternal[0x0111]!.count,
            inExternal[0x0111]!.valueOffset != null,
            inExternal[0x0117]!.type,
            inExternal[0x0117]!.count,
            inExternal[0x0117]!.valueOffset != null,
          ],
          [3, 3, true, 3, 3, true],
        );
        final externalResult = _strip(externalInput);
        expect(externalResult.failed, isFalse);
        final outExternal = _parseTiff(externalResult.bytes)
            .ifds
            .single
            .entries;
        expect(
          [
            outExternal[0x0111]!.type,
            outExternal[0x0111]!.count,
            outExternal[0x0111]!.valueOffset != null,
            outExternal[0x0117]!.type,
            outExternal[0x0117]!.count,
            outExternal[0x0117]!.valueOffset != null,
          ],
          [4, 3, true, 4, 3, true],
        );
        final externalOffsets = _entryValues(outExternal[0x0111]!, le);
        expect(externalOffsets, hasLength(3));
        expect(externalOffsets.every((o) => o.isEven), isTrue);
        expect(_entryValues(outExternal[0x0117]!, le), [3, 3, 3]);
        final externalDecoded = img.decodeTiff(externalResult.bytes)!;
        expect([externalDecoded.width, externalDecoded.height], [1, 3]);
        expect(_rgbBytes(externalDecoded), rgb3);
      });
    }
    test('複数ページ・複数エントリで共有された外部タグ値を共有オフセットに書き込む', () {
      for (final le in [true, false]) {
        final main1 = _rgb(1, 1);
        final main2 = _rgb(2, 1);
        final icc = ascii.encode('SHARED_ICC_PROFILE_DATA_0123456789');
        final rational = _rational(0x011A, 300, 1, le);
        final input = _buildTiff(le, [
          _TiffPage(
            1,
            1,
            [main1],
            icc: icc,
            iccShareKey: 'shared-icc',
            extraTags: [
              _rational(0x011A, 300, 1, le, 'shared-rational'),
              _rational(0x011B, 300, 1, le, 'shared-rational'),
            ],
          ),
          _TiffPage(2, 1, [main2], icc: icc, iccShareKey: 'shared-icc'),
        ]);
        final inS = _parseTiff(input);
        expect(inS.ifds[0].entries[0x8773]!.valueOffset, isNotNull);
        expect(
          inS.ifds[0].entries[0x8773]!.valueOffset,
          inS.ifds[1].entries[0x8773]!.valueOffset,
        );
        expect(
          inS.ifds[0].entries[0x011A]!.valueOffset,
          inS.ifds[0].entries[0x011B]!.valueOffset,
        );
        final result = _strip(input);
        expect(result.failed, isFalse);
        final outS = _parseTiff(result.bytes);
        expect(outS.ifds, hasLength(2));
        final out0 = outS.ifds[0].entries;
        final out1 = outS.ifds[1].entries;
        expect(out0[0x8773]!.valueOffset, isNotNull);
        expect(out1[0x8773]!.valueOffset, out0[0x8773]!.valueOffset);
        expect(_entryValues(out0[0x8773]!, le), icc.toList());
        expect(_entryValues(out1[0x8773]!, le), icc.toList());
        expect(out0[0x011A]!.valueOffset, isNotNull);
        expect(out0[0x011B]!.valueOffset, out0[0x011A]!.valueOffset);
        expect(_entryValues(out0[0x011A]!, le), rational.data.toList());
        expect(_entryValues(out0[0x011B]!, le), rational.data.toList());
        final decoded = img.decodeTiff(result.bytes)!;
        expect(decoded.numFrames, 2);
        expect(_rgbBytes(decoded), main1);
        expect(decoded.getFrame(1).width, 2);
        expect(_rgbBytes(decoded.getFrame(1)), main2);
      }
    });
    test('奇数長のストリップブロックでも出力オフセットを 2 バイト境界に揃える', () {
      final rgb1 = _rgb(1, 1);
      final rgb2 = _rgb(3, 1);
      final input = _buildTiff(true, [
        _TiffPage(1, 1, [rgb1]),
        _TiffPage(3, 1, [rgb2]),
      ]);
      final inS = _parseTiff(input);
      expect(
        _entryValues(inS.ifds[0].entries[0x0111]!, true).single.isEven,
        isTrue,
      );
      expect(
        _entryValues(inS.ifds[1].entries[0x0111]!, true).single.isOdd,
        isTrue,
      );
      final result = _strip(input);
      expect(result.failed, isFalse);
      _expectIntegrity(result.bytes);
      final outS = _parseTiff(result.bytes);
      expect(
        _entryValues(outS.ifds[0].entries[0x0111]!, true).single.isEven,
        isTrue,
      );
      expect(
        _entryValues(outS.ifds[1].entries[0x0111]!, true).single.isEven,
        isTrue,
      );
      final decoded = img.decodeTiff(result.bytes)!;
      expect(decoded.numFrames, 2);
      expect(_rgbBytes(decoded), rgb1);
      expect(decoded.getFrame(1).width, 3);
      expect(_rgbBytes(decoded.getFrame(1)), rgb2);
    });
    test('出力 TIFF の IFD・外部値・画素オフセットと BE SHORT パディングが整合する', () {
      final rgb = _rgb(4, 4);
      final tiles = _tiles(rgb, 4, 4, 2, 2);
      for (final le in [true, false]) {
        final input = _buildTiff(le, [
          _TiffPage(
            4,
            4,
            tiles,
            tiled: true,
            orientation: 6,
            icc: ascii.encode('INTEGRITY_ICC_PROFILE_DATA_123456'),
            shortPixelTags: true,
            extraTags: [
              _short(0x0142, [2], le),
              _short(0x0143, [2], le),
              _ascii(0x0131, 'SecretIntegrityTag'),
            ],
          ),
        ]);
        final result = _strip(input);
        expect(result.failed, isFalse);
        final s = _parseTiff(result.bytes);
        expect(s.firstIfdOffset, 8);
        final ifd = s.ifds.single;
        final orientation = ifd.entries[0x0112]!;
        expect(orientation.type, 3);
        expect(orientation.valueOffset, isNull);
        expect(orientation.byteLength, 2);
        expect(_entryValues(orientation, le), [6]);
        if (!le) {
          expect(result.bytes[orientation.entryOffset + 10], 0);
          expect(result.bytes[orientation.entryOffset + 11], 0);
        }
        final offsets = ifd.entries[0x0144]!;
        final counts = ifd.entries[0x0145]!;
        expect(offsets.type, 4);
        expect(counts.type, 4);
        final offsetValues = _entryValues(offsets, le);
        expect(_entryValues(counts, le), [for (final t in tiles) t.length]);
        for (final offset in offsetValues) {
          expect(offset.isEven, isTrue);
        }
        expect(_rgbBytes(img.decodeTiff(result.bytes)!), rgb);
      }
    });
  });
  group('TIFF 安全ガード', () {
    Uint8List simpleTiff({
      List<_TiffTag> extraTags = const [],
      int w = 1,
      int h = 1,
      List<Uint8List>? blocks,
      bool includePixelTags = true,
      int? stripOffsetOverride,
      List<int>? stripOffsetDeltas,
      int? stripOffsetTargetTag,
      bool duplicateStripOffsets = false,
      bool circular = false,
    }) => _buildTiff(true, [
      _TiffPage(
        w,
        h,
        blocks ?? [_rgb(w, h)],
        extraTags: extraTags,
        includePixelTags: includePixelTags,
        stripOffsetOverride: stripOffsetOverride,
        stripOffsetDeltas: stripOffsetDeltas,
        stripOffsetTargetTag: stripOffsetTargetTag,
        duplicateStripOffsets: duplicateStripOffsets,
      ),
    ], circular: circular);

    test('BigTIFF は failed=true で元バイトを返す', () {
      _expectFailed(_hex('49 49 2B 00 08 00 00 00 00 00 00 00 00 00 00 00'));
      _expectFailed(_hex('4D 4D 00 2B 00 00 00 00 00 00 00 00 00 00 00 00'));
    });

    test('CR2 ヘッダ / DNGVersion / SubIFDs は failed=true', () {
      final cr2 = simpleTiff();
      cr2.setRange(8, 12, const [0x43, 0x52, 0x02, 0x00]);
      _expectFailed(cr2);
      _expectFailed(
        simpleTiff(
          extraTags: [
            _bytes(0xC612, 1, [1, 4, 0, 0]),
          ],
        ),
      );
      _expectFailed(
        simpleTiff(
          extraTags: [
            _long(0x014A, [0], true),
          ],
        ),
      );
    });

    test('Compression=6 / JPEGInterchangeFormat は failed=true', () {
      _expectFailed(
        simpleTiff(
          extraTags: [
            _short(0x0103, [6], true),
          ],
        ),
      );
      _expectFailed(
        simpleTiff(
          extraTags: [
            _long(0x0201, [0], true),
          ],
        ),
      );
    });

    test('画素オフセット欠落・境界外・重複参照・循環 IFD は failed=true', () {
      _expectFailed(simpleTiff(includePixelTags: false));
      _expectFailed(simpleTiff(stripOffsetOverride: 0x7FFFFFFF));
      _expectFailed(
        simpleTiff(
          w: 2,
          h: 2,
          blocks: [Uint8List(6), Uint8List(6)],
          duplicateStripOffsets: true,
        ),
      );
      _expectFailed(simpleTiff(circular: true));
    });

    test('部分重複する画素範囲・メタデータに重なる画素範囲は failed=true', () {
      _expectFailed(
        simpleTiff(
          w: 2,
          h: 2,
          blocks: [Uint8List(6), Uint8List(6)],
          stripOffsetDeltas: [0, -3],
        ),
      );
      _expectFailed(simpleTiff(stripOffsetOverride: 8));
      _expectFailed(
        simpleTiff(
          extraTags: [_ascii(0x0131, 'SecretSoftwareValue')],
          stripOffsetTargetTag: 0x0131,
        ),
      );
    });

    test('部分的に重複する外部タグ値範囲は failed=true', () {
      _expectFailed(
        simpleTiff(
          extraTags: [
            _bytes(0x010D, 7, ascii.encode('ABCDEFGHIJK'), 'ov'),
            _bytes(0x0131, 7, ascii.encode('1234567'), 'ov', 4),
          ],
        ),
      );
    });

    test('異常なエントリ数・破損 TIFF は failed=true', () {
      _expectFailed(
        _hex(
          '49 49 2A 00 08 00 00 00 FF FF 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00',
        ),
      );
      _expectFailed(_hex('49 49 2A 00'));
      _expectFailed(_hex('49 49 2A 00 FF FF FF FF 00 00 00 00'));
      _expectFailed(_hex('4D 4D 00 2A 00 00 00 10 00 01'));
    });
  });
}
