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

class _TestTiffTag {
  _TestTiffTag(
    this.tag,
    this.type,
    this.count,
    this.data, {
    this.shareKey,
    this.shareDelta = 0,
  });

  final int tag;
  final int type;
  final int count;
  Uint8List data;
  final Object? shareKey;
  final int shareDelta;
}

void _writeU16(Uint8List b, int o, int v, bool le) {
  if (le) {
    b[o] = v & 0xFF;
    b[o + 1] = (v >> 8) & 0xFF;
  } else {
    b[o] = (v >> 8) & 0xFF;
    b[o + 1] = v & 0xFF;
  }
}

void _writeU32(Uint8List b, int o, int v, bool le) {
  if (le) {
    b[o] = v & 0xFF;
    b[o + 1] = (v >> 8) & 0xFF;
    b[o + 2] = (v >> 16) & 0xFF;
    b[o + 3] = (v >> 24) & 0xFF;
  } else {
    b[o] = (v >> 24) & 0xFF;
    b[o + 1] = (v >> 16) & 0xFF;
    b[o + 2] = (v >> 8) & 0xFF;
    b[o + 3] = v & 0xFF;
  }
}

int _readU16(Uint8List b, int o, bool le) =>
    le ? b[o] | (b[o + 1] << 8) : (b[o] << 8) | b[o + 1];

int _readU32(Uint8List b, int o, bool le) => le
    ? b[o] | (b[o + 1] << 8) | (b[o + 2] << 16) | (b[o + 3] << 24)
    : (b[o] << 24) | (b[o + 1] << 16) | (b[o + 2] << 8) | b[o + 3];

_TestTiffTag _tiffShortTag(int tag, List<int> values, bool le) {
  final data = Uint8List(values.length * 2);
  for (var i = 0; i < values.length; i++) {
    _writeU16(data, i * 2, values[i], le);
  }
  return _TestTiffTag(tag, 3, values.length, data);
}

_TestTiffTag _tiffLongTag(int tag, List<int> values, bool le) {
  final data = Uint8List(values.length * 4);
  for (var i = 0; i < values.length; i++) {
    _writeU32(data, i * 4, values[i], le);
  }
  return _TestTiffTag(tag, 4, values.length, data);
}

_TestTiffTag _tiffRationalTag(
  int tag,
  int numerator,
  int denominator,
  bool le, {
  Object? shareKey,
}) {
  final data = Uint8List(8);
  _writeU32(data, 0, numerator, le);
  _writeU32(data, 4, denominator, le);
  return _TestTiffTag(tag, 5, 1, data, shareKey: shareKey);
}

_TestTiffTag _tiffAsciiTag(int tag, String value) {
  final bytes = [...ascii.encode(value), 0];
  return _TestTiffTag(tag, 2, bytes.length, Uint8List.fromList(bytes));
}

_TestTiffTag _tiffBytesTag(
  int tag,
  int type,
  List<int> bytes, {
  Object? shareKey,
  int shareDelta = 0,
}) => _TestTiffTag(
  tag,
  type,
  bytes.length,
  Uint8List.fromList(bytes),
  shareKey: shareKey,
  shareDelta: shareDelta,
);

class _TestTiffPage {
  _TestTiffPage({
    required this.width,
    required this.height,
    required this.blocks,
    this.tiled = false,
    this.tileWidth = 0,
    this.tileHeight = 0,
    this.orientation,
    this.icc,
    this.iccShareKey,
    this.extraTags = const [],
    this.newSubfileType,
    this.subfileType,
    this.compression = 1,
    this.rowsPerStrip,
    this.shortPixelTags = false,
    this.includePixelTags = true,
    this.stripOffsetOverride,
    this.stripOffsetDeltas,
    this.stripOffsetTargetTag,
    this.duplicateStripOffsets = false,
  });

  final int width;
  final int height;
  final List<Uint8List> blocks;
  final bool tiled;
  final int tileWidth;
  final int tileHeight;
  final int? orientation;
  final List<int>? icc;
  final Object? iccShareKey;
  final List<_TestTiffTag> extraTags;
  final int? newSubfileType;
  final int? subfileType;
  final int compression;
  final int? rowsPerStrip;
  final bool shortPixelTags;
  final bool includePixelTags;
  final int? stripOffsetOverride;
  final List<int>? stripOffsetDeltas;
  final int? stripOffsetTargetTag;
  final bool duplicateStripOffsets;
}

Uint8List _buildTestTiff({
  required bool littleEndian,
  required List<_TestTiffPage> pages,
  int headerSize = 8,
  bool cr2 = false,
  bool circularIfd = false,
}) {
  final le = littleEndian;
  final entriesPerPage = <List<_TestTiffTag>>[];
  final blocksPerPage = <List<Uint8List>>[];
  for (final page in pages) {
    final entries = <_TestTiffTag>[
      _tiffShortTag(0x0100, [page.width], le),
      _tiffShortTag(0x0101, [page.height], le),
      _tiffShortTag(0x0102, [8, 8, 8], le),
      _tiffShortTag(0x0103, [page.compression], le),
      _tiffShortTag(0x0106, [2], le),
      _tiffShortTag(0x0115, [3], le),
    ];
    if (page.orientation != null) {
      entries.add(_tiffShortTag(0x0112, [page.orientation!], le));
    }
    if (page.icc != null) {
      entries.add(
        _tiffBytesTag(0x8773, 7, page.icc!, shareKey: page.iccShareKey),
      );
    }
    if (page.newSubfileType != null) {
      entries.add(_tiffLongTag(0x00FE, [page.newSubfileType!], le));
    }
    if (page.subfileType != null) {
      entries.add(_tiffShortTag(0x00FF, [page.subfileType!], le));
    }
    if (page.tiled) {
      entries
        ..add(_tiffShortTag(0x0142, [page.tileWidth], le))
        ..add(_tiffShortTag(0x0143, [page.tileHeight], le));
    } else {
      entries.add(_tiffLongTag(0x0116, [page.rowsPerStrip ?? page.height], le));
    }
    entries.addAll(page.extraTags);
    if (page.includePixelTags) {
      final offsetsTag = page.tiled ? 0x0144 : 0x0111;
      final countsTag = page.tiled ? 0x0145 : 0x0117;
      final offsetsTagData = page.shortPixelTags
          ? _tiffShortTag(
              offsetsTag,
              List<int>.filled(page.blocks.length, 0),
              le,
            )
          : _tiffLongTag(
              offsetsTag,
              List<int>.filled(page.blocks.length, 0),
              le,
            );
      final countsTagData = page.shortPixelTags
          ? _tiffShortTag(countsTag, [
              for (final block in page.blocks) block.length,
            ], le)
          : _tiffLongTag(countsTag, [
              for (final block in page.blocks) block.length,
            ], le);
      entries
        ..add(offsetsTagData)
        ..add(countsTagData);
    }
    entries.sort((a, b) => a.tag.compareTo(b.tag));
    entriesPerPage.add(entries);
    blocksPerPage.add(page.blocks);
  }

  var position = headerSize;
  final ifdOffsets = <int>[];
  for (final entries in entriesPerPage) {
    ifdOffsets.add(position);
    position += 2 + entries.length * 12 + 4;
  }
  final valueOffsets = <Map<_TestTiffTag, int>>[];
  final sharedValueOffsets = <Object, int>{};
  for (final entries in entriesPerPage) {
    final offsets = <_TestTiffTag, int>{};
    for (final entry in entries) {
      if (entry.data.length > 4) {
        final shareKey = entry.shareKey;
        final shared = shareKey != null ? sharedValueOffsets[shareKey] : null;
        if (shared != null) {
          offsets[entry] = shared + entry.shareDelta;
        } else {
          position = (position + 1) & ~1;
          offsets[entry] = position;
          if (shareKey != null) sharedValueOffsets[shareKey] = position;
          position += entry.data.length;
        }
      }
    }
    valueOffsets.add(offsets);
  }
  position = (position + 1) & ~1;
  final blockOffsets = <List<int>>[];
  for (final blocks in blocksPerPage) {
    final offsets = <int>[];
    for (final block in blocks) {
      offsets.add(position);
      position += block.length;
    }
    blockOffsets.add(offsets);
  }

  for (var i = 0; i < pages.length; i++) {
    final page = pages[i];
    if (!page.includePixelTags) continue;
    final offsetsTag = page.tiled ? 0x0144 : 0x0111;
    final entries = entriesPerPage[i];
    final offsetsEntry = entries.firstWhere((e) => e.tag == offsetsTag);
    final offsets = List<int>.from(blockOffsets[i]);
    if (page.duplicateStripOffsets && offsets.length > 1) {
      for (var j = 1; j < offsets.length; j++) {
        offsets[j] = offsets[0];
      }
    }
    if (page.stripOffsetOverride != null) {
      for (var j = 0; j < offsets.length; j++) {
        offsets[j] = page.stripOffsetOverride!;
      }
    }
    if (page.stripOffsetDeltas != null) {
      for (var j = 0; j < offsets.length; j++) {
        if (j < page.stripOffsetDeltas!.length) {
          offsets[j] += page.stripOffsetDeltas![j];
        }
      }
    }
    if (page.stripOffsetTargetTag != null) {
      final target = entries.firstWhere(
        (e) => e.tag == page.stripOffsetTargetTag,
      );
      final targetOffset = valueOffsets[i][target];
      if (targetOffset == null) {
        throw StateError('target tag must have external value data');
      }
      for (var j = 0; j < offsets.length; j++) {
        offsets[j] = targetOffset;
      }
    }
    if (page.shortPixelTags) {
      final data = Uint8List(offsets.length * 2);
      for (var j = 0; j < offsets.length; j++) {
        _writeU16(data, j * 2, offsets[j], le);
      }
      offsetsEntry.data = data;
    } else {
      final data = Uint8List(offsets.length * 4);
      for (var j = 0; j < offsets.length; j++) {
        _writeU32(data, j * 4, offsets[j], le);
      }
      offsetsEntry.data = data;
    }
  }

  final out = Uint8List(position);
  if (le) {
    out[0] = 0x49;
    out[1] = 0x49;
    _writeU16(out, 2, 42, le);
    _writeU32(out, 4, headerSize, le);
  } else {
    out[0] = 0x4D;
    out[1] = 0x4D;
    _writeU16(out, 2, 42, le);
    _writeU32(out, 4, headerSize, le);
  }
  if (cr2) {
    out[8] = 0x43;
    out[9] = 0x52;
    out[10] = 0x02;
    out[11] = 0x00;
  }
  for (var i = 0; i < entriesPerPage.length; i++) {
    final entries = entriesPerPage[i];
    final base = ifdOffsets[i];
    _writeU16(out, base, entries.length, le);
    var entryOffset = base + 2;
    for (final entry in entries) {
      _writeU16(out, entryOffset, entry.tag, le);
      _writeU16(out, entryOffset + 2, entry.type, le);
      _writeU32(out, entryOffset + 4, entry.count, le);
      if (entry.data.length > 4) {
        _writeU32(out, entryOffset + 8, valueOffsets[i][entry]!, le);
      } else {
        out.setRange(
          entryOffset + 8,
          entryOffset + 8 + entry.data.length,
          entry.data,
        );
      }
      entryOffset += 12;
    }
    final next = circularIfd
        ? ifdOffsets[0]
        : (i + 1 < entriesPerPage.length ? ifdOffsets[i + 1] : 0);
    _writeU32(out, entryOffset, next, le);
  }
  for (var i = 0; i < entriesPerPage.length; i++) {
    for (final entry in entriesPerPage[i]) {
      if (entry.data.length > 4) {
        out.setRange(
          valueOffsets[i][entry]!,
          valueOffsets[i][entry]! + entry.data.length,
          entry.data,
        );
      }
    }
    for (var j = 0; j < blocksPerPage[i].length; j++) {
      final block = blocksPerPage[i][j];
      out.setRange(
        blockOffsets[i][j],
        blockOffsets[i][j] + block.length,
        block,
      );
    }
  }
  return out;
}

Map<int, List<int>> _readTestTiffTags(Uint8List bytes) {
  final le = bytes[0] == 0x49;
  const typeSizes = <int, int>{
    1: 1,
    2: 1,
    3: 2,
    4: 4,
    5: 8,
    6: 1,
    7: 1,
    8: 2,
    9: 4,
    10: 8,
    11: 4,
    12: 8,
    13: 4,
  };
  final ifd = _readU32(bytes, 4, le);
  final count = _readU16(bytes, ifd, le);
  final tags = <int, List<int>>{};
  var entryOffset = ifd + 2;
  for (var i = 0; i < count; i++) {
    final tag = _readU16(bytes, entryOffset, le);
    final type = _readU16(bytes, entryOffset + 2, le);
    final valueCount = _readU32(bytes, entryOffset + 4, le);
    final size = typeSizes[type]!;
    final byteLength = valueCount * size;
    final data = byteLength > 4
        ? Uint8List.sublistView(
            bytes,
            _readU32(bytes, entryOffset + 8, le),
            _readU32(bytes, entryOffset + 8, le) + byteLength,
          )
        : Uint8List.sublistView(
            bytes,
            entryOffset + 8,
            entryOffset + 8 + byteLength,
          );
    final values = <int>[];
    if (type == 3) {
      for (var j = 0; j < valueCount; j++) {
        values.add(_readU16(data, j * 2, le));
      }
    } else if (type == 4) {
      for (var j = 0; j < valueCount; j++) {
        values.add(_readU32(data, j * 4, le));
      }
    } else {
      values.addAll(data);
    }
    tags[tag] = values;
    entryOffset += 12;
  }
  return tags;
}

const _testTiffTypeSizes = <int, int>{
  1: 1,
  2: 1,
  3: 2,
  4: 4,
  5: 8,
  6: 1,
  7: 1,
  8: 2,
  9: 4,
  10: 8,
  11: 4,
  12: 8,
  13: 4,
};

class _TestTiffEntryInfo {
  _TestTiffEntryInfo({
    required this.tag,
    required this.type,
    required this.count,
    required this.entryOffset,
    required this.byteLength,
    required this.valueOffset,
    required this.data,
  });

  final int tag;
  final int type;
  final int count;
  final int entryOffset;
  final int byteLength;
  final int? valueOffset;
  final Uint8List data;
}

class _TestTiffIfdInfo {
  _TestTiffIfdInfo({
    required this.offset,
    required this.entries,
    required this.nextOffset,
  });

  final int offset;
  final Map<int, _TestTiffEntryInfo> entries;
  final int nextOffset;
}

class _TestTiffStructure {
  _TestTiffStructure({
    required this.littleEndian,
    required this.firstIfdOffset,
    required this.ifds,
  });

  final bool littleEndian;
  final int firstIfdOffset;
  final List<_TestTiffIfdInfo> ifds;
}

_TestTiffStructure _parseTestTiffStructure(Uint8List bytes) {
  expect(bytes.length >= 8, isTrue);
  final le = bytes[0] == 0x49;
  expect(le || bytes[0] == 0x4D, isTrue);
  expect(_readU16(bytes, 2, le), 42);
  final firstIfdOffset = _readU32(bytes, 4, le);
  expect(firstIfdOffset >= 8 && firstIfdOffset <= bytes.length - 2, isTrue);
  final ifds = <_TestTiffIfdInfo>[];
  final visited = <int>{};
  var offset = firstIfdOffset;
  while (offset != 0) {
    expect(offset >= 8 && offset <= bytes.length - 2, isTrue);
    expect(visited.add(offset), isTrue);
    final entryCount = _readU16(bytes, offset, le);
    final tableEnd = offset + 2 + entryCount * 12;
    expect(tableEnd + 4 <= bytes.length, isTrue);
    final entries = <int, _TestTiffEntryInfo>{};
    var entryOffset = offset + 2;
    for (var i = 0; i < entryCount; i++) {
      final tag = _readU16(bytes, entryOffset, le);
      final type = _readU16(bytes, entryOffset + 2, le);
      final count = _readU32(bytes, entryOffset + 4, le);
      final typeSize = _testTiffTypeSizes[type];
      expect(typeSize, isNotNull);
      final byteLength = count * typeSize!;
      int? valueOffset;
      final Uint8List data;
      if (byteLength > 4) {
        valueOffset = _readU32(bytes, entryOffset + 8, le);
        expect(valueOffset + byteLength <= bytes.length, isTrue);
        data = Uint8List.sublistView(
          bytes,
          valueOffset,
          valueOffset + byteLength,
        );
      } else {
        data = Uint8List.sublistView(
          bytes,
          entryOffset + 8,
          entryOffset + 8 + byteLength,
        );
      }
      entries[tag] = _TestTiffEntryInfo(
        tag: tag,
        type: type,
        count: count,
        entryOffset: entryOffset,
        byteLength: byteLength,
        valueOffset: valueOffset,
        data: data,
      );
      entryOffset += 12;
    }
    final nextOffset = _readU32(bytes, tableEnd, le);
    expect(
      nextOffset == 0 || (nextOffset >= 8 && nextOffset <= bytes.length - 2),
      isTrue,
    );
    ifds.add(
      _TestTiffIfdInfo(
        offset: offset,
        entries: entries,
        nextOffset: nextOffset,
      ),
    );
    offset = nextOffset;
  }
  return _TestTiffStructure(
    littleEndian: le,
    firstIfdOffset: firstIfdOffset,
    ifds: ifds,
  );
}

List<int> _testTiffEntryValues(_TestTiffEntryInfo entry, bool le) {
  if (entry.type == 3) {
    final values = <int>[];
    for (var i = 0; i < entry.count; i++) {
      values.add(_readU16(entry.data, i * 2, le));
    }
    return values;
  }
  if (entry.type == 4) {
    final values = <int>[];
    for (var i = 0; i < entry.count; i++) {
      values.add(_readU32(entry.data, i * 4, le));
    }
    return values;
  }
  return entry.data.toList();
}

void _expectTestTiffIntegrity(Uint8List bytes) {
  final structure = _parseTestTiffStructure(bytes);
  final le = structure.littleEndian;
  expect(structure.firstIfdOffset, 8);
  expect(structure.ifds, isNotEmpty);
  for (final ifd in structure.ifds) {
    for (final entry in ifd.entries.values) {
      if (entry.valueOffset != null) {
        expect(
          entry.valueOffset!.isEven,
          isTrue,
          reason:
              'external value offset for tag 0x${entry.tag.toRadixString(16)}',
        );
        expect(entry.valueOffset! >= 8, isTrue);
        expect(entry.valueOffset! + entry.byteLength <= bytes.length, isTrue);
      } else if (!le && entry.type == 3 && entry.byteLength < 4) {
        for (var i = entry.byteLength; i < 4; i++) {
          expect(
            bytes[entry.entryOffset + 8 + i],
            0,
            reason:
                'inline BE SHORT padding for tag 0x${entry.tag.toRadixString(16)}',
          );
        }
      }
    }
    for (final offsetsTag in const [0x0111, 0x0144]) {
      final offsetsEntry = ifd.entries[offsetsTag];
      if (offsetsEntry == null) continue;
      final countsEntry = ifd.entries[offsetsTag == 0x0111 ? 0x0117 : 0x0145];
      expect(countsEntry, isNotNull);
      expect(offsetsEntry.type, 4);
      expect(countsEntry!.type, 4);
      final offsets = _testTiffEntryValues(offsetsEntry, le);
      final counts = _testTiffEntryValues(countsEntry, le);
      expect(offsets.length, counts.length);
      for (var i = 0; i < offsets.length; i++) {
        final offset = offsets[i];
        final count = counts[i];
        expect(offset.isEven, isTrue);
        expect(offset <= bytes.length, isTrue);
        expect(offset + count <= bytes.length, isTrue);
      }
    }
  }
}

img.Image _testRgbImage(int width, int height) {
  final image = img.Image(width: width, height: height);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      image.setPixelRgb(
        x,
        y,
        (x * 53 + y * 17 + 10) & 0xFF,
        (x * 31 + y * 67 + 80) & 0xFF,
        (x * 97 + y * 23 + 140) & 0xFF,
      );
    }
  }
  return image;
}

Uint8List _testRgbBytes(img.Image image) =>
    image.getBytes(order: img.ChannelOrder.rgb);

List<Uint8List> _splitTestTiles(
  Uint8List rgb,
  int width,
  int height,
  int tileWidth,
  int tileHeight,
) {
  final tiles = <Uint8List>[];
  for (var ty = 0; ty < height; ty += tileHeight) {
    for (var tx = 0; tx < width; tx += tileWidth) {
      final tile = Uint8List(tileWidth * tileHeight * 3);
      var out = 0;
      for (var y = 0; y < tileHeight; y++) {
        for (var x = 0; x < tileWidth; x++) {
          final src = ((ty + y) * width + (tx + x)) * 3;
          tile[out++] = rgb[src];
          tile[out++] = rgb[src + 1];
          tile[out++] = rgb[src + 2];
        }
      }
      tiles.add(tile);
    }
  }
  return tiles;
}

Uint8List _svgBytes(String source) => Uint8List.fromList(utf8.encode(source));

Uint8List _svgUtf16Bytes(
  String source, {
  required bool bigEndian,
  bool bom = true,
}) {
  final bytes = <int>[];
  if (bom) {
    bytes.addAll(bigEndian ? const [0xFE, 0xFF] : const [0xFF, 0xFE]);
  }
  for (final unit in source.codeUnits) {
    if (bigEndian) {
      bytes
        ..add((unit >> 8) & 0xFF)
        ..add(unit & 0xFF);
    } else {
      bytes
        ..add(unit & 0xFF)
        ..add((unit >> 8) & 0xFF);
    }
  }
  return Uint8List.fromList(bytes);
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

  group('TIFF メタデータ除去', () {
    for (final littleEndian in [true, false]) {
      final endianName = littleEndian ? 'LE' : 'BE';
      test('$endianName で EXIF/GPS/XMP/Software 等を除去し画素と ICC を保持する', () {
        final image = _testRgbImage(2, 2);
        final rgb = _testRgbBytes(image);
        final icc = ascii.encode('FAKE_ICC_PROFILE_DATA_1234');
        final page = _TestTiffPage(
          width: 2,
          height: 2,
          blocks: [rgb],
          orientation: 6,
          icc: icc,
          extraTags: [
            _tiffAsciiTag(0x010D, 'SecretDocumentName'),
            _tiffAsciiTag(0x010E, 'SecretImageDescription'),
            _tiffAsciiTag(0x010F, 'SardryCam'),
            _tiffAsciiTag(0x0110, 'Model-X'),
            _tiffAsciiTag(0x0131, 'SecretSoftware'),
            _tiffAsciiTag(0x0132, '2024:05:06 12:34:56'),
            _tiffAsciiTag(0x013B, 'SecretArtist'),
            _tiffAsciiTag(0x013C, 'SecretHostComputer'),
            _tiffAsciiTag(0x8298, 'SecretCopyright'),
            _tiffLongTag(0x8769, [0], littleEndian),
            _tiffLongTag(0x8825, [0], littleEndian),
            _tiffBytesTag(
              0x02BC,
              7,
              utf8.encode('<x:xmpmeta>SecretXMP</x:xmpmeta>'),
            ),
            _tiffBytesTag(0x83BB, 7, ascii.encode('SecretIPTC')),
            _tiffBytesTag(0x8649, 7, ascii.encode('Photoshop 3.0 SecretIRB')),
            _tiffBytesTag(0x927C, 7, ascii.encode('SecretMakerNote')),
            _tiffRationalTag(0x011A, 72, 1, littleEndian),
          ],
        );
        final input = _buildTestTiff(littleEndian: littleEndian, pages: [page]);
        final result = stripImageMetadataKeepingOrientationWithResult(input);
        expect(result.failed, isFalse);
        final text = latin1.decode(result.bytes, allowInvalid: true);
        for (final secret in [
          'SecretDocumentName',
          'SecretImageDescription',
          'SardryCam',
          'Model-X',
          'SecretSoftware',
          '2024:05:06',
          'SecretArtist',
          'SecretHostComputer',
          'SecretCopyright',
          'SecretXMP',
          'SecretIPTC',
          'SecretIRB',
          'SecretMakerNote',
        ]) {
          expect(text, isNot(contains(secret)));
        }
        final decoded = img.decodeTiff(result.bytes);
        expect(decoded, isNotNull);
        expect(decoded!.width, 2);
        expect(decoded.height, 2);
        expect(_testRgbBytes(decoded), rgb);

        final tags = _readTestTiffTags(result.bytes);
        expect(tags[0x0112], [6]);
        expect(tags[0x8773], icc);
        expect(tags[0x011A], isNotNull);
        expect(tags.containsKey(0x010F), isFalse);
        expect(tags.containsKey(0x02BC), isFalse);
        expect(tags.containsKey(0x8769), isFalse);
        expect(tags.containsKey(0x8825), isFalse);
        final keys = tags.keys.toList();
        final sorted = [...keys]..sort();
        expect(keys, orderedEquals(sorted));
      });
    }

    test('Orientation 2..8 と ICC プロファイルを保持する', () {
      final icc = [0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07];
      for (final littleEndian in [true, false]) {
        for (var orientation = 2; orientation <= 8; orientation++) {
          final image = _testRgbImage(1, 1);
          final input = _buildTestTiff(
            littleEndian: littleEndian,
            pages: [
              _TestTiffPage(
                width: 1,
                height: 1,
                blocks: [_testRgbBytes(image)],
                orientation: orientation,
                icc: icc,
              ),
            ],
          );
          final result = stripImageMetadataKeepingOrientationWithResult(input);
          expect(result.failed, isFalse);
          final tags = _readTestTiffTags(result.bytes);
          expect(tags[0x0112], [orientation]);
          expect(tags[0x8773], icc);
          expect(img.decodeTiff(result.bytes)!.width, 1);
        }
      }
    });

    test('マルチページ TIFF は通常ページを保持しサムネイル IFD を除外する', () {
      final main1 = _testRgbImage(2, 2);
      final thumb = _testRgbImage(1, 1);
      final main2 = _testRgbImage(3, 2);
      final input = _buildTestTiff(
        littleEndian: true,
        pages: [
          _TestTiffPage(
            width: 2,
            height: 2,
            blocks: [_testRgbBytes(main1)],
            extraTags: [_tiffAsciiTag(0x0131, 'SecretPage0')],
          ),
          _TestTiffPage(
            width: 1,
            height: 1,
            blocks: [_testRgbBytes(thumb)],
            newSubfileType: 1,
            extraTags: [_tiffAsciiTag(0x0131, 'SecretThumbnail')],
          ),
          _TestTiffPage(
            width: 3,
            height: 2,
            blocks: [_testRgbBytes(main2)],
            extraTags: [_tiffAsciiTag(0x0131, 'SecretPage2')],
          ),
        ],
      );
      final result = stripImageMetadataKeepingOrientationWithResult(input);
      expect(result.failed, isFalse);
      final text = latin1.decode(result.bytes, allowInvalid: true);
      expect(text, isNot(contains('SecretPage0')));
      expect(text, isNot(contains('SecretThumbnail')));
      expect(text, isNot(contains('SecretPage2')));

      final decoded = img.decodeTiff(result.bytes);
      expect(decoded, isNotNull);
      expect(decoded!.width, 2);
      expect(decoded.height, 2);
      expect(decoded.numFrames, 2);
      expect(decoded.getFrame(1).width, 3);
      expect(decoded.getFrame(1).height, 2);
    });

    test('タイル TIFF のタイルデータとオフセットを再構成する', () {
      final image = _testRgbImage(4, 4);
      final rgb = _testRgbBytes(image);
      final tiles = _splitTestTiles(rgb, 4, 4, 2, 2);
      final input = _buildTestTiff(
        littleEndian: false,
        pages: [
          _TestTiffPage(
            width: 4,
            height: 4,
            blocks: tiles,
            tiled: true,
            tileWidth: 2,
            tileHeight: 2,
            extraTags: [_tiffAsciiTag(0x0131, 'SecretTileSoftware')],
          ),
        ],
      );
      final result = stripImageMetadataKeepingOrientationWithResult(input);
      expect(result.failed, isFalse);
      final text = latin1.decode(result.bytes, allowInvalid: true);
      expect(text, isNot(contains('SecretTileSoftware')));
      final decoded = img.decodeTiff(result.bytes);
      expect(decoded, isNotNull);
      expect(decoded!.width, 4);
      expect(decoded.height, 4);
      expect(_testRgbBytes(decoded), rgb);
      final tags = _readTestTiffTags(result.bytes);
      expect(tags.containsKey(0x0144), isTrue);
      expect(tags.containsKey(0x0145), isTrue);
      expect(tags.containsKey(0x0111), isFalse);
      expect(tags.containsKey(0x0117), isFalse);
    });

    for (final littleEndian in [true, false]) {
      final endianName = littleEndian ? 'LE' : 'BE';
      test(
        '$endianName で SHORT 1 要素インラインの StripOffsets/ByteCounts を LONG に書き換える',
        () {
          final image = _testRgbImage(1, 1);
          final rgb = _testRgbBytes(image);
          final input = _buildTestTiff(
            littleEndian: littleEndian,
            pages: [
              _TestTiffPage(
                width: 1,
                height: 1,
                blocks: [rgb],
                shortPixelTags: true,
              ),
            ],
          );
          final inputEntries = _parseTestTiffStructure(input)
              .ifds
              .single
              .entries;
          expect(inputEntries[0x0111]!.type, 3);
          expect(inputEntries[0x0111]!.valueOffset, isNull);
          expect(inputEntries[0x0117]!.type, 3);
          expect(inputEntries[0x0117]!.valueOffset, isNull);

          final result = stripImageMetadataKeepingOrientationWithResult(input);
          expect(result.failed, isFalse);
          _expectTestTiffIntegrity(result.bytes);
          final outputEntries = _parseTestTiffStructure(result.bytes)
              .ifds
              .single
              .entries;
          expect(outputEntries[0x0111]!.type, 4);
          expect(outputEntries[0x0117]!.type, 4);
          expect(outputEntries[0x0111]!.count, 1);
          expect(outputEntries[0x0117]!.count, 1);
          final offsets = _testTiffEntryValues(
            outputEntries[0x0111]!,
            littleEndian,
          );
          final counts = _testTiffEntryValues(
            outputEntries[0x0117]!,
            littleEndian,
          );
          expect(offsets, hasLength(1));
          expect(offsets.single.isEven, isTrue);
          expect(offsets.single + rgb.length <= result.bytes.length, isTrue);
          expect(counts, [rgb.length]);

          final decoded = img.decodeTiff(result.bytes);
          expect(decoded, isNotNull);
          expect(decoded!.width, 1);
          expect(decoded.height, 1);
          expect(_testRgbBytes(decoded), rgb);
        },
      );

      test(
        '$endianName で SHORT 複数要素外部の StripOffsets/ByteCounts を LONG に書き換える',
        () {
          final image = _testRgbImage(1, 3);
          final rgb = _testRgbBytes(image);
          final blocks = [
            for (var row = 0; row < 3; row++)
              Uint8List.fromList(rgb.sublist(row * 3, row * 3 + 3)),
          ];
          final input = _buildTestTiff(
            littleEndian: littleEndian,
            pages: [
              _TestTiffPage(
                width: 1,
                height: 3,
                rowsPerStrip: 1,
                blocks: blocks,
                shortPixelTags: true,
              ),
            ],
          );
          final inputEntries = _parseTestTiffStructure(input)
              .ifds
              .single
              .entries;
          expect(inputEntries[0x0111]!.type, 3);
          expect(inputEntries[0x0111]!.count, 3);
          expect(inputEntries[0x0111]!.valueOffset, isNotNull);
          expect(inputEntries[0x0117]!.type, 3);
          expect(inputEntries[0x0117]!.count, 3);
          expect(inputEntries[0x0117]!.valueOffset, isNotNull);

          final result = stripImageMetadataKeepingOrientationWithResult(input);
          expect(result.failed, isFalse);
          _expectTestTiffIntegrity(result.bytes);
          final outputEntries = _parseTestTiffStructure(result.bytes)
              .ifds
              .single
              .entries;
          expect(outputEntries[0x0111]!.type, 4);
          expect(outputEntries[0x0111]!.count, 3);
          expect(outputEntries[0x0111]!.valueOffset, isNotNull);
          expect(outputEntries[0x0117]!.type, 4);
          expect(outputEntries[0x0117]!.count, 3);
          expect(outputEntries[0x0117]!.valueOffset, isNotNull);
          final offsets = _testTiffEntryValues(
            outputEntries[0x0111]!,
            littleEndian,
          );
          final counts = _testTiffEntryValues(
            outputEntries[0x0117]!,
            littleEndian,
          );
          expect(offsets, hasLength(3));
          expect(counts, [3, 3, 3]);
          for (final offset in offsets) {
            expect(offset.isEven, isTrue);
          }

          final decoded = img.decodeTiff(result.bytes);
          expect(decoded, isNotNull);
          expect(decoded!.width, 1);
          expect(decoded.height, 3);
          expect(_testRgbBytes(decoded), rgb);
        },
      );
    }

    test('複数ページ・複数エントリで共有された外部タグ値を保持し共有オフセットに書き込む', () {
      for (final littleEndian in [true, false]) {
        final main1 = _testRgbImage(1, 1);
        final main2 = _testRgbImage(2, 1);
        final icc = ascii.encode('SHARED_ICC_PROFILE_DATA_0123456789');
        final rational = _tiffRationalTag(0x011A, 300, 1, littleEndian);
        final input = _buildTestTiff(
          littleEndian: littleEndian,
          pages: [
            _TestTiffPage(
              width: 1,
              height: 1,
              blocks: [_testRgbBytes(main1)],
              icc: icc,
              iccShareKey: 'shared-icc',
              extraTags: [
                _tiffRationalTag(
                  0x011A,
                  300,
                  1,
                  littleEndian,
                  shareKey: 'shared-rational',
                ),
                _tiffRationalTag(
                  0x011B,
                  300,
                  1,
                  littleEndian,
                  shareKey: 'shared-rational',
                ),
              ],
            ),
            _TestTiffPage(
              width: 2,
              height: 1,
              blocks: [_testRgbBytes(main2)],
              icc: icc,
              iccShareKey: 'shared-icc',
            ),
          ],
        );
        final inputStructure = _parseTestTiffStructure(input);
        final inPage0 = inputStructure.ifds[0].entries;
        final inPage1 = inputStructure.ifds[1].entries;
        expect(inPage0[0x8773]!.valueOffset, isNotNull);
        expect(inPage0[0x8773]!.valueOffset, inPage1[0x8773]!.valueOffset);
        expect(inPage0[0x011A]!.valueOffset, isNotNull);
        expect(inPage0[0x011A]!.valueOffset, inPage0[0x011B]!.valueOffset);

        final result = stripImageMetadataKeepingOrientationWithResult(input);
        expect(result.failed, isFalse);
        _expectTestTiffIntegrity(result.bytes);
        final outputStructure = _parseTestTiffStructure(result.bytes);
        expect(outputStructure.ifds, hasLength(2));
        final outPage0 = outputStructure.ifds[0].entries;
        final outPage1 = outputStructure.ifds[1].entries;
        final icc0 = outPage0[0x8773]!;
        final icc1 = outPage1[0x8773]!;
        expect(icc0.valueOffset, isNotNull);
        expect(icc1.valueOffset, icc0.valueOffset);
        expect(_testTiffEntryValues(icc0, littleEndian), icc.toList());
        expect(_testTiffEntryValues(icc1, littleEndian), icc.toList());
        final xRes = outPage0[0x011A]!;
        final yRes = outPage0[0x011B]!;
        expect(xRes.valueOffset, isNotNull);
        expect(yRes.valueOffset, xRes.valueOffset);
        expect(
          _testTiffEntryValues(xRes, littleEndian),
          rational.data.toList(),
        );
        expect(
          _testTiffEntryValues(yRes, littleEndian),
          rational.data.toList(),
        );

        final decoded = img.decodeTiff(result.bytes);
        expect(decoded, isNotNull);
        expect(decoded!.numFrames, 2);
        expect(_testRgbBytes(decoded), _testRgbBytes(main1));
        expect(decoded.getFrame(1).width, 2);
        expect(_testRgbBytes(decoded.getFrame(1)), _testRgbBytes(main2));
      }
    });

    test('奇数長のストリップブロックでも出力オフセットを 2 バイト境界に揃える', () {
      final image1 = _testRgbImage(1, 1);
      final image2 = _testRgbImage(3, 1);
      final rgb1 = _testRgbBytes(image1);
      final rgb2 = _testRgbBytes(image2);
      expect(rgb1.length.isOdd, isTrue);
      expect(rgb2.length.isOdd, isTrue);
      final input = _buildTestTiff(
        littleEndian: true,
        pages: [
          _TestTiffPage(width: 1, height: 1, blocks: [rgb1]),
          _TestTiffPage(width: 3, height: 1, blocks: [rgb2]),
        ],
      );
      final inputStructure = _parseTestTiffStructure(input);
      final inOffsets0 = _testTiffEntryValues(
        inputStructure.ifds[0].entries[0x0111]!,
        true,
      );
      final inOffsets1 = _testTiffEntryValues(
        inputStructure.ifds[1].entries[0x0111]!,
        true,
      );
      expect(inOffsets0.single.isEven, isTrue);
      expect(inOffsets1.single.isOdd, isTrue);

      final result = stripImageMetadataKeepingOrientationWithResult(input);
      expect(result.failed, isFalse);
      _expectTestTiffIntegrity(result.bytes);
      final outputStructure = _parseTestTiffStructure(result.bytes);
      final outOffsets0 = _testTiffEntryValues(
        outputStructure.ifds[0].entries[0x0111]!,
        true,
      );
      final outOffsets1 = _testTiffEntryValues(
        outputStructure.ifds[1].entries[0x0111]!,
        true,
      );
      expect(outOffsets0.single.isEven, isTrue);
      expect(outOffsets1.single.isEven, isTrue);

      final decoded = img.decodeTiff(result.bytes);
      expect(decoded, isNotNull);
      expect(decoded!.numFrames, 2);
      expect(_testRgbBytes(decoded), rgb1);
      expect(decoded.getFrame(1).width, 3);
      expect(_testRgbBytes(decoded.getFrame(1)), rgb2);
    });

    test('旧式 SubfileType=2 のサムネイルとページ 0 の縮小サムネイルを除外する', () {
      final main1 = _testRgbImage(2, 2);
      final thumb = _testRgbImage(1, 1);
      final main2 = _testRgbImage(3, 2);
      final oldStyle = _buildTestTiff(
        littleEndian: true,
        pages: [
          _TestTiffPage(width: 2, height: 2, blocks: [_testRgbBytes(main1)]),
          _TestTiffPage(
            width: 1,
            height: 1,
            blocks: [_testRgbBytes(thumb)],
            subfileType: 2,
            extraTags: [_tiffAsciiTag(0x0131, 'SecretOldThumbnail')],
          ),
          _TestTiffPage(width: 3, height: 2, blocks: [_testRgbBytes(main2)]),
        ],
      );
      final oldStyleResult = stripImageMetadataKeepingOrientationWithResult(
        oldStyle,
      );
      expect(oldStyleResult.failed, isFalse);
      _expectTestTiffIntegrity(oldStyleResult.bytes);
      final oldStyleText = latin1.decode(
        oldStyleResult.bytes,
        allowInvalid: true,
      );
      expect(oldStyleText, isNot(contains('SecretOldThumbnail')));
      final oldStyleDecoded = img.decodeTiff(oldStyleResult.bytes);
      expect(oldStyleDecoded, isNotNull);
      expect(oldStyleDecoded!.numFrames, 2);
      expect(oldStyleDecoded.width, 2);
      expect(oldStyleDecoded.getFrame(1).width, 3);

      final page0Reduced = _buildTestTiff(
        littleEndian: true,
        pages: [
          _TestTiffPage(
            width: 1,
            height: 1,
            blocks: [_testRgbBytes(thumb)],
            newSubfileType: 1,
            extraTags: [_tiffAsciiTag(0x0131, 'SecretPage0Thumbnail')],
          ),
          _TestTiffPage(width: 2, height: 2, blocks: [_testRgbBytes(main1)]),
        ],
      );
      final page0Result = stripImageMetadataKeepingOrientationWithResult(
        page0Reduced,
      );
      expect(page0Result.failed, isFalse);
      _expectTestTiffIntegrity(page0Result.bytes);
      expect(
        latin1.decode(page0Result.bytes, allowInvalid: true),
        isNot(contains('SecretPage0Thumbnail')),
      );
      final page0Decoded = img.decodeTiff(page0Result.bytes);
      expect(page0Decoded, isNotNull);
      expect(page0Decoded!.numFrames, 1);
      expect(page0Decoded.width, 2);
      expect(page0Decoded.height, 2);

      final allReduced = _buildTestTiff(
        littleEndian: true,
        pages: [
          _TestTiffPage(
            width: 1,
            height: 1,
            blocks: [_testRgbBytes(thumb)],
            newSubfileType: 1,
          ),
          _TestTiffPage(
            width: 2,
            height: 2,
            blocks: [_testRgbBytes(main1)],
            newSubfileType: 1,
          ),
        ],
      );
      final allReducedResult = stripImageMetadataKeepingOrientationWithResult(
        allReduced,
      );
      expect(allReducedResult.failed, isFalse);
      _expectTestTiffIntegrity(allReducedResult.bytes);
      final allReducedDecoded = img.decodeTiff(allReducedResult.bytes);
      expect(allReducedDecoded, isNotNull);
      expect(allReducedDecoded!.numFrames, 1);
      expect(allReducedDecoded.width, 1);
    });

    test('出力 TIFF の IFD・外部値・画素オフセットと BE SHORT パディングが整合する', () {
      final image = _testRgbImage(4, 4);
      final rgb = _testRgbBytes(image);
      final tiles = _splitTestTiles(rgb, 4, 4, 2, 2);
      for (final littleEndian in [true, false]) {
        final input = _buildTestTiff(
          littleEndian: littleEndian,
          pages: [
            _TestTiffPage(
              width: 4,
              height: 4,
              blocks: tiles,
              tiled: true,
              tileWidth: 2,
              tileHeight: 2,
              orientation: 6,
              icc: ascii.encode('INTEGRITY_ICC_PROFILE_DATA_123456'),
              shortPixelTags: true,
              extraTags: [_tiffAsciiTag(0x0131, 'SecretIntegrityTag')],
            ),
          ],
        );
        final result = stripImageMetadataKeepingOrientationWithResult(input);
        expect(result.failed, isFalse);
        _expectTestTiffIntegrity(result.bytes);
        final structure = _parseTestTiffStructure(result.bytes);
        expect(structure.firstIfdOffset, 8);
        final ifd = structure.ifds.single;
        final orientation = ifd.entries[0x0112]!;
        expect(orientation.type, 3);
        expect(orientation.valueOffset, isNull);
        expect(orientation.byteLength, 2);
        expect(_testTiffEntryValues(orientation, littleEndian), [6]);
        if (!littleEndian) {
          expect(result.bytes[orientation.entryOffset + 8 + 2], 0);
          expect(result.bytes[orientation.entryOffset + 8 + 3], 0);
        }
        final offsets = ifd.entries[0x0144]!;
        final counts = ifd.entries[0x0145]!;
        expect(offsets.type, 4);
        expect(counts.type, 4);
        final offsetValues = _testTiffEntryValues(offsets, littleEndian);
        final countValues = _testTiffEntryValues(counts, littleEndian);
        expect(offsetValues, hasLength(tiles.length));
        expect(countValues, [for (final tile in tiles) tile.length]);
        for (final offset in offsetValues) {
          expect(offset.isEven, isTrue);
        }
        final decoded = img.decodeTiff(result.bytes);
        expect(decoded, isNotNull);
        expect(_testRgbBytes(decoded!), rgb);
      }
    });
  });

  group('TIFF 安全ガード', () {
    Uint8List simpleTiff({List<_TestTiffTag> extraTags = const []}) {
      return _buildTestTiff(
        littleEndian: true,
        pages: [
          _TestTiffPage(
            width: 1,
            height: 1,
            blocks: [_testRgbBytes(_testRgbImage(1, 1))],
            extraTags: extraTags,
          ),
        ],
      );
    }

    void expectFailed(Uint8List input) {
      final result = stripImageMetadataKeepingOrientationWithResult(input);
      expect(result.failed, isTrue);
      expect(result.bytes, input);
    }

    test('BigTIFF は failed=true で元バイトを返す', () {
      expectFailed(
        Uint8List.fromList([
          0x49,
          0x49,
          0x2B,
          0x00,
          0x08,
          0x00,
          0x00,
          0x00,
          0x00,
          0x00,
          0x00,
          0x00,
          0x00,
          0x00,
          0x00,
          0x00,
        ]),
      );
      expectFailed(
        Uint8List.fromList([
          0x4D,
          0x4D,
          0x00,
          0x2B,
          0x00,
          0x00,
          0x00,
          0x00,
          0x00,
          0x00,
          0x00,
          0x00,
          0x00,
          0x00,
          0x00,
          0x00,
        ]),
      );
    });

    test('CR2 ヘッダ / DNGVersion / SubIFDs は failed=true', () {
      final cr2 = _buildTestTiff(
        littleEndian: true,
        headerSize: 16,
        cr2: true,
        pages: [
          _TestTiffPage(
            width: 1,
            height: 1,
            blocks: [_testRgbBytes(_testRgbImage(1, 1))],
          ),
        ],
      );
      expectFailed(cr2);
      expectFailed(
        simpleTiff(
          extraTags: [
            _tiffBytesTag(0xC612, 1, [1, 4, 0, 0]),
          ],
        ),
      );
      expectFailed(
        simpleTiff(
          extraTags: [
            _tiffLongTag(0x014A, [0], true),
          ],
        ),
      );
    });

    test('Compression=6 / JPEGInterchangeFormat は failed=true', () {
      final jpegCompression = _buildTestTiff(
        littleEndian: true,
        pages: [
          _TestTiffPage(
            width: 1,
            height: 1,
            blocks: [_testRgbBytes(_testRgbImage(1, 1))],
            compression: 6,
          ),
        ],
      );
      expectFailed(jpegCompression);
      expectFailed(
        simpleTiff(
          extraTags: [
            _tiffLongTag(0x0201, [0], true),
          ],
        ),
      );
    });

    test('画素オフセット欠落・境界外・重複参照・循環 IFD は failed=true', () {
      final noOffsets = _buildTestTiff(
        littleEndian: true,
        pages: [
          _TestTiffPage(
            width: 1,
            height: 1,
            blocks: [_testRgbBytes(_testRgbImage(1, 1))],
            includePixelTags: false,
          ),
        ],
      );
      expectFailed(noOffsets);

      final outOfBounds = _buildTestTiff(
        littleEndian: true,
        pages: [
          _TestTiffPage(
            width: 1,
            height: 1,
            blocks: [_testRgbBytes(_testRgbImage(1, 1))],
            stripOffsetOverride: 0x7FFFFFFF,
          ),
        ],
      );
      expectFailed(outOfBounds);

      final duplicate = _buildTestTiff(
        littleEndian: true,
        pages: [
          _TestTiffPage(
            width: 2,
            height: 2,
            blocks: [Uint8List(6), Uint8List(6)],
            duplicateStripOffsets: true,
          ),
        ],
      );
      expectFailed(duplicate);

      final circular = _buildTestTiff(
        littleEndian: true,
        circularIfd: true,
        pages: [
          _TestTiffPage(
            width: 1,
            height: 1,
            blocks: [_testRgbBytes(_testRgbImage(1, 1))],
          ),
        ],
      );
      expectFailed(circular);
    });

    test('部分重複する画素範囲・メタデータに重なる画素範囲は failed=true', () {
      final partialOverlap = _buildTestTiff(
        littleEndian: true,
        pages: [
          _TestTiffPage(
            width: 2,
            height: 2,
            blocks: [Uint8List(6), Uint8List(6)],
            stripOffsetDeltas: [0, -3],
          ),
        ],
      );
      expectFailed(partialOverlap);

      final ifdOverlap = _buildTestTiff(
        littleEndian: true,
        pages: [
          _TestTiffPage(
            width: 1,
            height: 1,
            blocks: [_testRgbBytes(_testRgbImage(1, 1))],
            stripOffsetOverride: 8,
          ),
        ],
      );
      expectFailed(ifdOverlap);

      final metadataOverlap = _buildTestTiff(
        littleEndian: true,
        pages: [
          _TestTiffPage(
            width: 1,
            height: 1,
            blocks: [_testRgbBytes(_testRgbImage(1, 1))],
            extraTags: [_tiffAsciiTag(0x0131, 'SecretSoftwareValue')],
            stripOffsetTargetTag: 0x0131,
          ),
        ],
      );
      expectFailed(metadataOverlap);
    });

    test('部分的に重複する外部タグ値範囲は failed=true', () {
      final overlappingValues = _buildTestTiff(
        littleEndian: true,
        pages: [
          _TestTiffPage(
            width: 1,
            height: 1,
            blocks: [_testRgbBytes(_testRgbImage(1, 1))],
            extraTags: [
              _tiffBytesTag(
                0x010D,
                7,
                ascii.encode('ABCDEFGHIJK'),
                shareKey: 'overlapping-values',
              ),
              _tiffBytesTag(
                0x0131,
                7,
                ascii.encode('1234567'),
                shareKey: 'overlapping-values',
                shareDelta: 4,
              ),
            ],
          ),
        ],
      );
      expectFailed(overlappingValues);
    });

    test('異常なエントリ数・破損 TIFF は failed=true', () {
      final hugeEntryCount = Uint8List.fromList([
        0x49,
        0x49,
        0x2A,
        0x00,
        0x08,
        0x00,
        0x00,
        0x00,
        0xFF,
        0xFF,
        ...List<int>.filled(32, 0),
      ]);
      expectFailed(hugeEntryCount);
      expectFailed(Uint8List.fromList([0x49, 0x49, 0x2A, 0x00]));
      expectFailed(
        Uint8List.fromList([
          0x49,
          0x49,
          0x2A,
          0x00,
          0xFF,
          0xFF,
          0xFF,
          0xFF,
          0x00,
          0x00,
          0x00,
          0x00,
        ]),
      );
      expectFailed(
        Uint8List.fromList([
          0x4D,
          0x4D,
          0x00,
          0x2A,
          0x00,
          0x00,
          0x00,
          0x10,
          0x00,
          0x01,
        ]),
      );
    });
  });

  group('SVG メタデータ除去', () {
    test('metadata/RDF/コメント/namedview/title/desc/属性を除去し描画を保持する', () {
      final source = '''<?xml version="1.0" encoding="UTF-8"?>
<svg xmlns="http://www.w3.org/2000/svg"
     xmlns:xlink="http://www.w3.org/1999/xlink"
     xmlns:inkscape="http://www.inkscape.org/namespaces/inkscape"
     xmlns:sodipodi="http://sodipodi.sourceforge.net/DTD/sodipodi-0.dtd"
     xmlns:dc="http://purl.org/dc/elements/1.1/"
     xmlns:cc="http://creativecommons.org/ns#"
     xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"
     xmlns:xmp="http://ns.adobe.com/xap/1.0/"
     inkscape:version="1.2.3"
     sodipodi:docname="secret-file-name.svg"
     width="10" height="10" viewBox="0 0 10 10">
  <!-- secret comment -->
  <title>Secret Title</title>
  <desc>Secret Description</desc>
  <metadata>
    <rdf:RDF><rdf:Description>Secret XMP</rdf:Description></rdf:RDF>
    <x:xmpmeta xmlns:x="adobe:ns:meta/">Secret XMP2</x:xmpmeta>
  </metadata>
  <svg:metadata>Secret metadata prefix</svg:metadata>
  <sodipodi:namedview pagecolor="#ffffff" inkscape:zoom="1" />
  <i:pgf xmlns:i="http://ns.adobe.com/AdobeIllustrator/10.0/">Secret PGF</i:pgf>
  <i:pgfRef xmlns:i="http://ns.adobe.com/AdobeIllustrator/10.0/">Secret PGF Ref</i:pgfRef>
  <g id="layer1" inkscape:label="Secret Label" sodipodi:nodetypes="cc">
    <rect x="1" y="1" width="8" height="8" fill="#ff0000"/>
  </g>
</svg>''';
      final result = stripImageMetadataKeepingOrientationWithResult(
        _svgBytes(source),
      );
      expect(result.failed, isFalse);
      final output = utf8.decode(result.bytes);
      for (final secret in [
        'secret comment',
        'Secret Title',
        'Secret Description',
        'Secret XMP',
        'Secret XMP2',
        'Secret metadata prefix',
        'Secret PGF',
        'Secret PGF Ref',
        'Secret Label',
        'secret-file-name.svg',
      ]) {
        expect(output, isNot(contains(secret)));
      }
      expect(output, isNot(contains('<metadata')));
      expect(output, isNot(contains('rdf:RDF')));
      expect(output, isNot(contains('namedview')));
      expect(output, isNot(contains('i:pgf')));
      expect(output, isNot(contains('<title')));
      expect(output, isNot(contains('<desc')));
      expect(output, isNot(contains('inkscape:')));
      expect(output, isNot(contains('sodipodi:')));
      expect(output, isNot(contains('xmlns:inkscape')));
      expect(output, isNot(contains('xmlns:sodipodi')));
      expect(output, isNot(contains('xmlns:dc')));
      expect(output, isNot(contains('xmlns:cc')));
      expect(output, isNot(contains('xmlns:rdf')));
      expect(output, isNot(contains('xmlns:xmp')));
      expect(output, contains('<svg'));
      expect(output, contains('width="10"'));
      expect(output, contains('height="10"'));
      expect(output, contains('viewBox="0 0 10 10"'));
      expect(output, contains('id="layer1"'));
      expect(output, contains('fill="#ff0000"'));
    });

    test('href と xlink:href の埋め込み JPEG/PNG を再帰的に除去する', () {
      final jpeg = _fixture('sample_exif_gps_orient6.jpg');
      final png = _fixture('sample_exif_orient3.png');
      final expectedJpeg = stripImageMetadataKeepingOrientation(jpeg);
      final expectedPng = stripImageMetadataKeepingOrientation(png);
      final source =
          '<svg xmlns="http://www.w3.org/2000/svg" '
          'xmlns:xlink="http://www.w3.org/1999/xlink">'
          '<image id="jpg" width="24" height="32" '
          'href="data:image/jpeg;base64,${base64.encode(jpeg)}"/>'
          '<image id="png" width="32" height="32" '
          'xlink:href=" data:image/png;base64,${base64.encode(png)}"/>'
          '</svg>';
      final result = stripImageMetadataKeepingOrientationWithResult(
        _svgBytes(source),
      );
      expect(result.failed, isFalse);
      final output = utf8.decode(result.bytes);
      expect(output, contains('id="jpg"'));
      expect(output, contains('id="png"'));
      final matches = RegExp(r'data:image/(jpeg|png);base64,([A-Za-z0-9+/=]+)')
          .allMatches(output)
          .toList();
      expect(matches, hasLength(2));
      expect(matches[0].group(1), 'jpeg');
      expect(base64.decode(matches[0].group(2)!), expectedJpeg);
      expect(matches[1].group(1), 'png');
      expect(base64.decode(matches[1].group(2)!), expectedPng);
      expect(
        latin1.decode(base64.decode(matches[0].group(2)!), allowInvalid: true),
        isNot(contains('SardryCam')),
      );
      expect(
        latin1.decode(base64.decode(matches[1].group(2)!), allowInvalid: true),
        isNot(contains('SardryCam')),
      );
    });

    test('BOM / XML 宣言 / DOCTYPE / CDATA を扱える', () {
      final source =
          '\uFEFF<?xml version="1.0" encoding="UTF-8"?>\n'
          '<!DOCTYPE svg PUBLIC "-//W3C//DTD SVG 1.1//EN" '
          '"http://www.w3.org/Graphics/SVG/1.1/DTD/svg11.dtd" [\n'
          '<!ENTITY foo "bar">\n]>\n'
          '<!-- remove me -->\n'
          '<svg xmlns="http://www.w3.org/2000/svg">'
          '<style><![CDATA[.a { fill: red; } <metadata>not real</metadata>]]></style>'
          '<rect width="5" height="5"/>'
          '</svg>';
      final result = stripImageMetadataKeepingOrientationWithResult(
        _svgBytes(source),
      );
      expect(result.failed, isFalse);
      final output = utf8.decode(result.bytes);
      expect(output, contains('<?xml version="1.0" encoding="UTF-8"?>'));
      expect(output, contains('<!DOCTYPE svg'));
      expect(
        output,
        contains('<![CDATA[.a { fill: red; } <metadata>not real</metadata>]]>'),
      );
      expect(output, contains('<rect width="5" height="5"/>'));
      expect(output, isNot(contains('remove me')));
    });

    test('HTML・一般 XML・NUL 入りバイナリを誤判定しない', () {
      final inputs = <Uint8List>[
        _svgBytes('<!DOCTYPE html><html><body><svg></svg></body></html>'),
        _svgBytes('<?xml version="1.0"?><root><svg/></root>'),
        _svgBytes('<html><svg/></html>'),
        _svgBytes('<svgfoo></svgfoo>'),
        _svgBytes('<svg:metadata/>'),
        _svgBytes('plain text'),
        Uint8List.fromList([
          ...utf8.encode('<svg>'),
          0,
          ...utf8.encode('</svg>'),
        ]),
      ];
      for (final input in inputs) {
        final result = stripImageMetadataKeepingOrientationWithResult(input);
        expect(result.failed, isFalse);
        expect(result.bytes, input);
      }
    });

    test('非対応 GIF の埋め込みは保持し、破損 Base64 は failed=true にする', () {
      final gif = Uint8List.fromList(ascii.encode('GIF89a....'));
      final valid = _svgBytes(
        '<svg xmlns="http://www.w3.org/2000/svg">'
        '<image href="data:image/gif;base64,${base64.encode(gif)}"/>'
        '</svg>',
      );
      final result = stripImageMetadataKeepingOrientationWithResult(valid);
      expect(result.failed, isFalse);
      expect(utf8.decode(result.bytes), contains(base64.encode(gif)));

      final corrupt = _svgBytes(
        '<svg xmlns="http://www.w3.org/2000/svg">'
        '<image href="data:image/gif;base64,@@@"/>'
        '</svg>',
      );
      final corruptResult = stripImageMetadataKeepingOrientationWithResult(
        corrupt,
      );
      expect(corruptResult.failed, isTrue);
      expect(corruptResult.bytes, corrupt);
    });

    test('不正 XML や破損・深度超過の埋め込み画像は failed=true', () {
      final jpeg = _fixture('sample_exif_gps_orient6.jpg');
      final brokenJpeg = Uint8List.sublistView(jpeg, 0, 3);
      final invalidInputs = <Uint8List>[
        _svgBytes('<svg><g></svg>'),
        _svgBytes('<svg><rect width="1">'),
        _svgBytes('<svg><!-- secret </svg>'),
        _svgBytes('<svg><![CDATA[secret</svg>'),
        _svgBytes('<svg><?pi secret</svg>'),
        _svgBytes('<svg><rect width="10/></svg>'),
        _svgBytes('<svg><image href="data:image/jpeg;base64,@@@"/></svg>'),
        _svgBytes(
          '<svg><image href="data:image/jpeg;base64,'
          '${base64.encode(brokenJpeg)}"/></svg>',
        ),
        Uint8List.fromList([
          0x3C,
          0x73,
          0x76,
          0x67,
          0x3E,
          0xFF,
          0x3C,
          0x2F,
          0x73,
          0x76,
          0x67,
          0x3E,
        ]),
      ];
      for (final input in invalidInputs) {
        final result = stripImageMetadataKeepingOrientationWithResult(input);
        expect(result.failed, isTrue);
        expect(result.bytes, input);
      }

      var nested = _svgBytes(
        '<svg xmlns="http://www.w3.org/2000/svg"><rect width="1" height="1"/></svg>',
      );
      for (var i = 0; i < 5; i++) {
        nested = _svgBytes(
          '<svg xmlns="http://www.w3.org/2000/svg">'
          '<image href="data:image/svg+xml;base64,${base64.encode(nested)}"/>'
          '</svg>',
        );
      }
      final tooDeep = stripImageMetadataKeepingOrientationWithResult(nested);
      expect(tooDeep.failed, isTrue);
      expect(tooDeep.bytes, nested);
    });

    test('非 UTF-8 宣言や UTF-16/UTF-32 BOM の SVG は failed=true で元バイトを返す', () {
      for (final encoding in ['ISO-8859-1', 'UTF-16']) {
        final input = _svgBytes(
          '<?xml version="1.0" encoding="$encoding"?>'
          '<svg xmlns="http://www.w3.org/2000/svg">'
          '<metadata>Secret Non UTF8</metadata></svg>',
        );
        final result = stripImageMetadataKeepingOrientationWithResult(input);
        expect(result.failed, isTrue, reason: encoding);
        expect(result.bytes, input);
      }

      final lowercase = _svgBytes(
        "<?xml version='1.0' encoding = 'utf-8'?>"
        '<svg xmlns="http://www.w3.org/2000/svg">'
        '<rect width="1" height="1"/></svg>',
      );
      final lowercaseResult = stripImageMetadataKeepingOrientationWithResult(
        lowercase,
      );
      expect(lowercaseResult.failed, isFalse);
      expect(utf8.decode(lowercaseResult.bytes), contains('width="1"'));

      final utf16Source =
          '<?xml version="1.0" encoding="UTF-16"?>'
          '<svg xmlns="http://www.w3.org/2000/svg">'
          '<metadata>Secret UTF16</metadata></svg>';
      final utf16LeBom = _svgUtf16Bytes(utf16Source, bigEndian: false);
      final utf16BeBom = _svgUtf16Bytes(utf16Source, bigEndian: true);
      final utf16LeNoBom = _svgUtf16Bytes(
        utf16Source,
        bigEndian: false,
        bom: false,
      );
      final utf16BeNoBom = _svgUtf16Bytes(
        utf16Source,
        bigEndian: true,
        bom: false,
      );
      for (final input in [
        utf16LeBom,
        utf16BeBom,
        utf16LeNoBom,
        utf16BeNoBom,
      ]) {
        final result = stripImageMetadataKeepingOrientationWithResult(input);
        expect(result.failed, isTrue);
        expect(result.bytes, input);
      }

      final utf32Le = Uint8List.fromList([
        0xFF,
        0xFE,
        0x00,
        0x00,
        for (final unit in utf16Source.codeUnits) ...[
          unit & 0xFF,
          (unit >> 8) & 0xFF,
          0,
          0,
        ],
      ]);
      final utf32Result = stripImageMetadataKeepingOrientationWithResult(
        utf32Le,
      );
      expect(utf32Result.failed, isTrue);
      expect(utf32Result.bytes, utf32Le);

      final nonSvgUtf16 = _svgUtf16Bytes(
        '<html><body>not svg</body></html>',
        bigEndian: false,
      );
      final nonSvgResult = stripImageMetadataKeepingOrientationWithResult(
        nonSvgUtf16,
      );
      expect(nonSvgResult.failed, isFalse);
      expect(nonSvgResult.bytes, nonSvgUtf16);
    });

    test('Base64 Data URI のパラメータ・大文字・パーセントエンコード・base64url を処理する', () {
      final embedded = _svgBytes(
        '<svg xmlns="http://www.w3.org/2000/svg">'
        '<metadata>Secret Embedded</metadata>'
        '<rect width="2" height="2"/></svg>',
      );
      final encoded = base64.encode(embedded);
      final withWhitespace = encoded.replaceAllMapped(
        RegExp(r'.{8}'),
        (match) => '${match[0]}\n',
      );
      final percentEncoded = withWhitespace
          .replaceAll('+', '%2B')
          .replaceAll('/', '%2F')
          .replaceAll('=', '%3D')
          .replaceAll('\n', '%0A');
      final percentEncodedSpaces = percentEncoded.replaceAll('%0A', '%20');
      final base64UrlUnpadded = base64Url.encode(embedded).replaceAll('=', '');
      final payloads = <String>[
        'data:image/svg+xml;charset=utf-8;base64,$encoded',
        'DATA:IMAGE/SVG+XML;BASE64,$encoded',
        'data:image/svg+xml;base64, $percentEncoded ',
        'data:image/svg+xml;base64,$percentEncodedSpaces',
        'data:image/svg+xml;base64,$base64UrlUnpadded',
      ];
      for (var i = 0; i < payloads.length; i++) {
        final source = _svgBytes(
          '<svg xmlns="http://www.w3.org/2000/svg">'
          '<image href="${payloads[i]}"/></svg>',
        );
        final result = stripImageMetadataKeepingOrientationWithResult(source);
        expect(result.failed, isFalse, reason: 'payload $i');
        final output = utf8.decode(result.bytes);
        expect(
          output,
          isNot(contains('Secret Embedded')),
          reason: 'payload $i',
        );
        final match = RegExp(r'data:image/svg\+xml;base64,([A-Za-z0-9+/=]+)')
            .firstMatch(output);
        expect(match, isNotNull, reason: 'payload $i');
        final decoded = utf8.decode(base64.decode(match!.group(1)!));
        expect(decoded, contains('width="2"'));
        expect(decoded, isNot(contains('Secret Embedded')));
      }

      final invalidPayloads = [
        'data:image/svg+xml;base64,%ZZ',
        'data:image/svg+xml;base64,abc%2',
        'data:image/svg+xml;base64,@@@',
      ];
      for (final payload in invalidPayloads) {
        final input = _svgBytes(
          '<svg xmlns="http://www.w3.org/2000/svg">'
          '<image href="$payload"/></svg>',
        );
        final result = stripImageMetadataKeepingOrientationWithResult(input);
        expect(result.failed, isTrue, reason: payload);
        expect(result.bytes, input);
      }
    });

    test('非 Base64 Data URI の SVG と XML エンティティ表現をサニタイズする', () {
      const inner =
          '<svg xmlns="http://www.w3.org/2000/svg">'
          '<metadata>Secret Inline</metadata>'
          '<circle r="3"/></svg>';
      final percentSource = _svgBytes(
        '<svg xmlns="http://www.w3.org/2000/svg">'
        '<image href="data:image/svg+xml;charset=utf-8,'
        '${Uri.encodeComponent(inner)}"/></svg>',
      );
      final percentResult = stripImageMetadataKeepingOrientationWithResult(
        percentSource,
      );
      expect(percentResult.failed, isFalse);
      final percentOutput = utf8.decode(percentResult.bytes);
      expect(percentOutput, isNot(contains('Secret Inline')));
      final percentMatch = RegExp(
        r'data:image/svg\+xml;base64,([A-Za-z0-9+/=]+)',
      ).firstMatch(percentOutput);
      expect(percentMatch, isNotNull);
      final percentDecoded = utf8.decode(
        base64.decode(percentMatch!.group(1)!),
      );
      expect(percentDecoded, contains('circle'));
      expect(percentDecoded, isNot(contains('Secret Inline')));

      final entityPayload = inner
          .replaceAll('&', '&amp;')
          .replaceAll('<', '&lt;')
          .replaceAll('>', '&gt;')
          .replaceAll('"', '&quot;');
      final entitySource = _svgBytes(
        '<svg xmlns="http://www.w3.org/2000/svg">'
        '<image href="data:image/svg+xml,$entityPayload"/></svg>',
      );
      final entityResult = stripImageMetadataKeepingOrientationWithResult(
        entitySource,
      );
      expect(entityResult.failed, isFalse);
      final entityOutput = utf8.decode(entityResult.bytes);
      expect(entityOutput, isNot(contains('Secret Inline')));
      final entityMatch = RegExp(
        r'data:image/svg\+xml;base64,([A-Za-z0-9+/=]+)',
      ).firstMatch(entityOutput);
      expect(entityMatch, isNotNull);
      final entityDecoded = utf8.decode(base64.decode(entityMatch!.group(1)!));
      expect(entityDecoded, contains('circle'));
      expect(entityDecoded, isNot(contains('Secret Inline')));

      final gifInput = _svgBytes(
        '<svg xmlns="http://www.w3.org/2000/svg">'
        '<image href="data:image/gif,GIF89a%00"/></svg>',
      );
      final gifResult = stripImageMetadataKeepingOrientationWithResult(
        gifInput,
      );
      expect(gifResult.failed, isFalse);
      expect(
        utf8.decode(gifResult.bytes),
        contains('href="data:image/gif,GIF89a%00"'),
      );

      for (final payload in [
        'data:image/png;base64,${base64.encode(utf8.encode('not png'))}',
        'data:image/png,not-a-png',
      ]) {
        final input = _svgBytes(
          '<svg xmlns="http://www.w3.org/2000/svg">'
          '<image href="$payload"/></svg>',
        );
        final result = stripImageMetadataKeepingOrientationWithResult(input);
        expect(result.failed, isTrue, reason: payload);
        expect(result.bytes, input);
      }
    });

    test('XML エンティティで難読化された Data URI をサニタイズし通常 URL は保持する', () {
      final embedded = _svgBytes(
        '<svg xmlns="http://www.w3.org/2000/svg">'
        '<metadata>Secret Entity</metadata>'
        '<rect width="1" height="1"/></svg>',
      );
      final encoded = base64.encode(embedded);
      final input = _svgBytes(
        '<svg xmlns="http://www.w3.org/2000/svg">'
        '<image href="&#100;ata:image/svg+xml;base64,$encoded"/>'
        '<image href="&#x64;ata:image/svg+xml;base64,$encoded"/>'
        '<image href="a.png?x=1&amp;y=2"/>'
        '</svg>',
      );
      final result = stripImageMetadataKeepingOrientationWithResult(input);
      expect(result.failed, isFalse);
      final output = utf8.decode(result.bytes);
      expect(output, isNot(contains('Secret Entity')));
      expect(output, contains('href="a.png?x=1&amp;y=2"'));
      final matches = RegExp(
        r'href="data:image/svg\+xml;base64,([A-Za-z0-9+/=]+)"',
      ).allMatches(output).toList();
      expect(matches, hasLength(2));
      for (final match in matches) {
        final decoded = utf8.decode(base64.decode(match.group(1)!));
        expect(decoded, contains('width="1"'));
        expect(decoded, isNot(contains('Secret Entity')));
      }
    });

    test('任意プレフィックスのメタデータ名前空間と xlink 名前空間を解決する', () {
      final source = _svgBytes('''
<svg xmlns="http://www.w3.org/2000/svg"
     xmlns:xl="http://www.w3.org/1999/xlink"
     xmlns:ink="http://www.inkscape.org/namespaces/inkscape"
     xmlns:sod="http://sodipodi.sourceforge.net/DTD/sodipodi-0.dtd"
     xmlns:meta="adobe:ns:meta/"
     xmlns:ai="http://ns.adobe.com/AdobeIllustrator/10.0/"
     xmlns:rdf2="http://www.w3.org/1999/02/22-rdf-syntax-ns#"
     xmlns:dc2="http://purl.org/dc/elements/1.1/"
     xmlns:cc2="http://creativecommons.org/ns#"
     xmlns:xmp2="http://ns.adobe.com/xap/1.0/"
     ink:label="Secret Ink Attr">
  <g id="keep" sod:role="Secret Sod Attr" ai:private="Secret AI Attr">
    <rect width="3" height="4" fill="blue" xl:href="#keep"/>
  </g>
  <sod:namedview pagecolor="#000">Secret Namedview</sod:namedview>
  <meta:xmpmeta>Secret Xmpmeta Outside</meta:xmpmeta>
  <ai:pgf>Secret AI PGF</ai:pgf>
  <rdf2:RDF>Secret RDF</rdf2:RDF>
  <dc2:creator>Secret DC</dc2:creator>
  <cc2:License>Secret CC</cc2:License>
  <xmp2:note>Secret XMP</xmp2:note>
</svg>''');
      final result = stripImageMetadataKeepingOrientationWithResult(source);
      expect(result.failed, isFalse);
      final output = utf8.decode(result.bytes);
      for (final secret in [
        'Secret Ink Attr',
        'Secret Sod Attr',
        'Secret AI Attr',
        'Secret Namedview',
        'Secret Xmpmeta Outside',
        'Secret AI PGF',
        'Secret RDF',
        'Secret DC',
        'Secret CC',
        'Secret XMP',
      ]) {
        expect(output, isNot(contains(secret)), reason: secret);
      }
      for (final declaration in [
        'xmlns:ink',
        'xmlns:sod',
        'xmlns:meta',
        'xmlns:ai',
        'xmlns:rdf2',
        'xmlns:dc2',
        'xmlns:cc2',
        'xmlns:xmp2',
      ]) {
        expect(output, isNot(contains(declaration)), reason: declaration);
      }
      expect(output, contains('xmlns:xl="http://www.w3.org/1999/xlink"'));
      expect(output, contains('id="keep"'));
      expect(output, contains('fill="blue"'));
      expect(output, contains('xl:href="#keep"'));

      final jpeg = _fixture('sample_exif_gps_orient6.jpg');
      final expectedJpeg = stripImageMetadataKeepingOrientation(jpeg);
      final xlinkSource = _svgBytes(
        '<svg xmlns="http://www.w3.org/2000/svg" '
        'xmlns:xl="http://www.w3.org/1999/xlink">'
        '<image xl:href="data:image/jpeg;base64,${base64.encode(jpeg)}"/>'
        '</svg>',
      );
      final xlinkResult = stripImageMetadataKeepingOrientationWithResult(
        xlinkSource,
      );
      expect(xlinkResult.failed, isFalse);
      final xlinkOutput = utf8.decode(xlinkResult.bytes);
      expect(xlinkOutput, contains('xmlns:xl="http://www.w3.org/1999/xlink"'));
      expect(xlinkOutput, isNot(contains('SardryCam')));
      final match = RegExp(
        r'xl:href="data:image/jpeg;base64,([A-Za-z0-9+/=]+)"',
      ).firstMatch(xlinkOutput);
      expect(match, isNotNull);
      expect(base64.decode(match!.group(1)!), expectedJpeg);
    });

    test('大量の & を含む属性値でも線形時間で処理し生の値を保持する', () {
      final payload = '${'&' * 20000};';
      final input = _svgBytes(
        '<svg xmlns="http://www.w3.org/2000/svg">'
        '<image href="$payload"/></svg>',
      );
      final result = stripImageMetadataKeepingOrientationWithResult(input);
      expect(result.failed, isFalse);
      expect(utf8.decode(result.bytes), contains('href="$payload"'));

      final embedded = _svgBytes(
        '<svg xmlns="http://www.w3.org/2000/svg">'
        '<metadata>Secret Entity Still Decodes</metadata>'
        '<rect width="1" height="1"/></svg>',
      );
      final entityInput = _svgBytes(
        '<svg xmlns="http://www.w3.org/2000/svg">'
        '<image href="&#100;ata:image/svg+xml;base64,'
        '${base64.encode(embedded)}"/></svg>',
      );
      final entityResult = stripImageMetadataKeepingOrientationWithResult(
        entityInput,
      );
      expect(entityResult.failed, isFalse);
      expect(
        utf8.decode(entityResult.bytes),
        isNot(contains('Secret Entity Still Decodes')),
      );
    });

    test('メタデータ用プレフィックスが非メタデータ URI に束縛されても未解決プレフィックスを残さない', () {
      for (final prefix in ['inkscape', 'sodipodi', 'dc', 'cc', 'rdf', 'xmp']) {
        final source = _svgBytes(
          '<svg xmlns="http://www.w3.org/2000/svg" '
          'xmlns:$prefix="http://example.com/$prefix" '
          'xmlns:custom="http://example.com/custom">'
          '<$prefix:foo>Secret</$prefix:foo>'
          '<rect width="1" height="1" custom:bar="keep"/>'
          '</svg>',
        );
        final result = stripImageMetadataKeepingOrientationWithResult(source);
        expect(result.failed, isFalse, reason: prefix);
        final output = utf8.decode(result.bytes);
        expect(output, isNot(contains('$prefix:')), reason: prefix);
        expect(output, isNot(contains('xmlns:$prefix')), reason: prefix);
        expect(output, isNot(contains('Secret')), reason: prefix);
        expect(
          output,
          contains('xmlns:custom="http://example.com/custom"'),
          reason: prefix,
        );
        expect(output, contains('custom:bar="keep"'), reason: prefix);
        expect(output, contains('<rect width="1" height="1"'), reason: prefix);
      }
    });

    test('DOCTYPE 内部サブセットのコメント/PI 内の ] や引用符を無視する', () {
      final source = _svgBytes(
        '<?xml version="1.0"?>'
        '<!DOCTYPE svg [\n'
        '  <!-- comment with ] and > and "quote" -->\n'
        "  <?pi with ] and > and 'quote' ?>\n"
        '  <!ENTITY foo "bar]baz">\n'
        ']>\n'
        '<svg xmlns="http://www.w3.org/2000/svg">'
        '<metadata>Secret Doctype</metadata>'
        '<rect width="1" height="1"/></svg>',
      );
      final result = stripImageMetadataKeepingOrientationWithResult(source);
      expect(result.failed, isFalse);
      final output = utf8.decode(result.bytes);
      expect(output, isNot(contains('Secret Doctype')));
      expect(output, contains('<!DOCTYPE svg'));
      expect(output, contains('<rect width="1" height="1"/>'));

      final invalid = _svgBytes(
        '<!DOCTYPEfoo><svg xmlns="http://www.w3.org/2000/svg">'
        '<metadata>Secret Invalid Doctype</metadata></svg>',
      );
      final invalidResult = stripImageMetadataKeepingOrientationWithResult(
        invalid,
      );
      expect(invalidResult.failed, isFalse);
      expect(invalidResult.bytes, invalid);
    });

    test('属性値の > と &amp; を保持し、生の < は失敗にする', () {
      final source = _svgBytes(
        '<svg xmlns="http://www.w3.org/2000/svg">'
        '<a href="a.png?x=1&amp;y=2" data-note="1 > 0">ok</a>'
        '</svg>',
      );
      final result = stripImageMetadataKeepingOrientationWithResult(source);
      expect(result.failed, isFalse);
      final output = utf8.decode(result.bytes);
      expect(output, contains('href="a.png?x=1&amp;y=2"'));
      expect(output, contains('data-note="1 > 0"'));

      final bad = _svgBytes(
        '<svg xmlns="http://www.w3.org/2000/svg">'
        '<rect data-x="a<b"/></svg>',
      );
      final badResult = stripImageMetadataKeepingOrientationWithResult(bad);
      expect(badResult.failed, isTrue);
      expect(badResult.bytes, bad);
    });

    test('要素ネスト深度の上限超過は失敗、空の SVG は成功する', () {
      final tooDeep = _svgBytes(
        '<svg xmlns="http://www.w3.org/2000/svg">'
        '${'<g>' * 1024}${'</g>' * 1024}</svg>',
      );
      final tooDeepResult = stripImageMetadataKeepingOrientationWithResult(
        tooDeep,
      );
      expect(tooDeepResult.failed, isTrue);
      expect(tooDeepResult.bytes, tooDeep);

      final allowed = _svgBytes(
        '<svg xmlns="http://www.w3.org/2000/svg">'
        '${'<g>' * 1023}${'</g>' * 1023}</svg>',
      );
      final allowedResult = stripImageMetadataKeepingOrientationWithResult(
        allowed,
      );
      expect(allowedResult.failed, isFalse);

      for (final empty in [
        '<svg/>',
        '<svg></svg>',
        '<svg xmlns="http://www.w3.org/2000/svg"/>',
        '<svg xmlns="http://www.w3.org/2000/svg"></svg>',
      ]) {
        final input = _svgBytes(empty);
        final result = stripImageMetadataKeepingOrientationWithResult(input);
        expect(result.failed, isFalse, reason: empty);
        expect(result.bytes, input);
      }
    });
  });
}
