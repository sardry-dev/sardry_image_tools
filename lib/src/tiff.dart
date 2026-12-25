part of 'image_tools.dart';

// ---- TIFF (Classic TIFF / IFD ホワイトリスト再構成) ----

const _tiffWhitelist = <int>{
  0x00FE, // NewSubfileType
  0x00FF, // SubfileType
  0x0100, // ImageWidth
  0x0101, // ImageLength
  0x0102, // BitsPerSample
  0x0103, // Compression
  0x0106, // PhotometricInterpretation
  0x0107, // Threshholding
  0x0108, // CellWidth
  0x0109, // CellLength
  0x010A, // FillOrder
  0x0111, // StripOffsets
  0x0112, // Orientation
  0x0115, // SamplesPerPixel
  0x0116, // RowsPerStrip
  0x0117, // StripByteCounts
  0x0118, // MinSampleValue
  0x0119, // MaxSampleValue
  0x011A, // XResolution
  0x011B, // YResolution
  0x011C, // PlanarConfiguration
  0x0122, // GrayResponseUnit
  0x0123, // GrayResponseCurve
  0x0124, // T4Options
  0x0125, // T6Options
  0x0128, // ResolutionUnit
  0x0129, // PageNumber
  0x012D, // TransferFunction
  0x013D, // Predictor
  0x013E, // WhitePoint
  0x013F, // PrimaryChromaticities
  0x0140, // ColorMap
  0x0141, // HalftoneHints
  0x0142, // TileWidth
  0x0143, // TileLength
  0x0144, // TileOffsets
  0x0145, // TileByteCounts
  0x014C, // InkSet
  0x014E, // NumberOfInks
  0x0150, // DotRange
  0x0152, // ExtraSamples
  0x0153, // SampleFormat
  0x0154, // SMinSampleValue
  0x0155, // SMaxSampleValue
  0x0156, // TransferRange
  0x0211, // YCbCrCoefficients
  0x0212, // YCbCrSubSampling
  0x0213, // YCbCrPositioning
  0x0214, // ReferenceBlackWhite
  0x8773, // InterColorProfile (ICC)
};
const _tiffPixelTags = {0x0111, 0x0117, 0x0144, 0x0145};
const _tiffTypeSizes = [0, 1, 1, 2, 4, 8, 1, 1, 2, 4, 8, 4, 8, 4];
const _maxTiffPages = 256, _maxTiffEntriesPerIfd = 1024;

class _RawTiffEntry {
  _RawTiffEntry(
    this.tag,
    this.type,
    this.count,
    this.valueBytes, [
    this.sourceOffset,
  ]);
  final int tag, type, count;
  final Uint8List valueBytes;
  final int? sourceOffset;
}

class _TiffPixelBlock {
  _TiffPixelBlock(this.sourceOffset, this.length);
  final int sourceOffset, length;
  int newOffset = 0;
}

class _TiffOutEntry {
  _TiffOutEntry.raw(
    this.tag,
    this.type,
    this.count,
    this.rawBytes, {
    this.valueKey,
  }) : longValues = null;
  _TiffOutEntry.longList(this.tag, this.count)
    : type = 4,
      rawBytes = null,
      longValues = List<int>.filled(count, 0),
      valueKey = null;
  final int tag, type, count;
  final Uint8List? rawBytes;
  final List<int>? longValues;
  final String? valueKey;
  int? dataOffset;
  int get byteLength =>
      longValues != null ? longValues!.length * 4 : rawBytes!.length;
}

class _TiffRange {
  _TiffRange(this.start, this.end);
  final int start, end;
}

int _compareTiffRanges(_TiffRange a, _TiffRange b) =>
    a.start.compareTo(b.start);

void _validateTiffExternalValueRanges(List<_TiffRange> ranges) {
  ranges.sort(_compareTiffRanges);
  for (var i = 1; i < ranges.length; i++) {
    final prev = ranges[i - 1], cur = ranges[i];
    if (cur.start < prev.end &&
        (cur.start != prev.start || cur.end != prev.end)) {
      throw const FormatException('overlapping TIFF value ranges');
    }
  }
}

bool _isReducedTiffIfd(_TiffIfd p) =>
    ((p.newSubfileType ?? 0) & 1) != 0 || p.subfileType == 2;

class _TiffPixelGroup {
  _TiffPixelGroup(this.offsetsEntry, this.blocks);
  final _TiffOutEntry offsetsEntry;
  final List<_TiffPixelBlock> blocks;
}

class _KeptTiffIfd {
  _KeptTiffIfd(this.entries, this.pixelGroups);
  final List<_TiffOutEntry> entries;
  final List<_TiffPixelGroup> pixelGroups;
}

int _alignTiff2(int value) => (value + 1) & ~1;

int _tiffU16(Uint8List b, int o, bool bigEndian) =>
    bigEndian ? _readU16BE(b, o) : _readU16LE(b, o);

int _tiffU32(Uint8List b, int o, bool bigEndian) =>
    bigEndian ? _readU32BE(b, o) : _readU32LE(b, o);

int? _tiffScalar(Map<int, _RawTiffEntry> entries, int tag, bool be) {
  final e = entries[tag];
  if (e == null) return null;
  if (e.count < 1) throw const FormatException('invalid TIFF scalar count');
  if (e.type == 3) return _tiffU16(e.valueBytes, 0, be);
  if (e.type == 4) return _tiffU32(e.valueBytes, 0, be);
  throw const FormatException('invalid TIFF scalar type');
}

List<int> _tiffArray(_RawTiffEntry e, bool be, String name) {
  if (e.type != 3 && e.type != 4) {
    throw FormatException('invalid TIFF $name type');
  }
  return [
    for (var i = 0; i < e.count; i++)
      e.type == 3
          ? _tiffU16(e.valueBytes, i * 2, be)
          : _tiffU32(e.valueBytes, i * 4, be),
  ];
}

Uint8List _sanitizeTiff(Uint8List bytes) {
  if (bytes.length < 8) throw const FormatException('truncated TIFF');
  final bigEndian = bytes[0] == 0x4D && bytes[1] == 0x4D;
  if (!bigEndian && !(bytes[0] == 0x49 && bytes[1] == 0x49)) {
    throw const FormatException('invalid TIFF byte order');
  }
  final version = _tiffU16(bytes, 2, bigEndian);
  if (version == 43) throw const FormatException('BigTIFF is not supported');
  if (version != 42) throw const FormatException('invalid TIFF version');
  // CR2 は TIFF ヘッダ直後（オフセット 8）に "CR\x02\x00" を持つ。
  if (bytes.length >= 12 &&
      bytes[8] == 0x43 &&
      bytes[9] == 0x52 &&
      bytes[10] == 0x02 &&
      bytes[11] == 0x00) {
    throw const FormatException('Canon CR2 is not supported');
  }

  final visited = <int>{};
  final parsedIfds = <_TiffIfd>[];
  final metadataRanges = <_TiffRange>[_TiffRange(0, 8)];
  final externalValueRanges = <_TiffRange>[];
  var offset = _tiffU32(bytes, 4, bigEndian);

  while (offset != 0) {
    if (parsedIfds.length >= _maxTiffPages) {
      throw const FormatException('too many TIFF pages');
    }
    if (offset < 8 || offset > bytes.length - 2) {
      throw const FormatException('invalid TIFF IFD offset');
    }
    if (!visited.add(offset)) {
      throw const FormatException('circular TIFF IFD chain');
    }
    final entryCount = _tiffU16(bytes, offset, bigEndian);
    if (entryCount > _maxTiffEntriesPerIfd) {
      throw const FormatException('too many TIFF IFD entries');
    }
    final tableEnd = offset + 2 + entryCount * 12;
    if (tableEnd + 4 > bytes.length) {
      throw const FormatException('truncated TIFF IFD');
    }
    metadataRanges.add(_TiffRange(offset, tableEnd + 4));

    final entryMap = <int, _RawTiffEntry>{};
    var entryOffset = offset + 2;
    for (var i = 0; i < entryCount; i++) {
      final tag = _tiffU16(bytes, entryOffset, bigEndian);
      final type = _tiffU16(bytes, entryOffset + 2, bigEndian);
      final count = _tiffU32(bytes, entryOffset + 4, bigEndian);
      if (type == 0 || type >= _tiffTypeSizes.length) {
        throw const FormatException('invalid TIFF entry type');
      }
      if (count > bytes.length + 4) {
        throw const FormatException('invalid TIFF entry count');
      }
      final byteLength = count * _tiffTypeSizes[type];
      final Uint8List valueBytes;
      int? sourceOffset;
      if (byteLength > 4) {
        final valueOffset = _tiffU32(bytes, entryOffset + 8, bigEndian);
        if (valueOffset > bytes.length ||
            byteLength > bytes.length - valueOffset) {
          throw const FormatException('TIFF entry value out of bounds');
        }
        sourceOffset = valueOffset;
        valueBytes = Uint8List.sublistView(
          bytes,
          valueOffset,
          valueOffset + byteLength,
        );
        final range = _TiffRange(valueOffset, valueOffset + byteLength);
        externalValueRanges.add(range);
        metadataRanges.add(range);
      } else {
        valueBytes = Uint8List.fromList(
          bytes.sublist(entryOffset + 8, entryOffset + 8 + byteLength),
        );
      }
      if (entryMap.containsKey(tag)) {
        throw const FormatException('duplicate TIFF tag');
      }
      entryMap[tag] = _RawTiffEntry(tag, type, count, valueBytes, sourceOffset);
      entryOffset += 12;
    }

    if (entryMap.containsKey(0xC612) || entryMap.containsKey(0x014A)) {
      throw const FormatException('camera RAW TIFF is not supported');
    }
    if (entryMap.containsKey(0x0201) || entryMap.containsKey(0x015B)) {
      throw const FormatException('JPEG TIFF is not supported');
    }
    final compression = _tiffScalar(entryMap, 0x0103, bigEndian);
    if (compression == 6 || compression == 7) {
      throw const FormatException('JPEG compression TIFF is not supported');
    }
    final newSubfileType = _tiffScalar(entryMap, 0x00FE, bigEndian);
    final subfileType = _tiffScalar(entryMap, 0x00FF, bigEndian);

    final hasStripOffsets = entryMap.containsKey(0x0111);
    final hasStripCounts = entryMap.containsKey(0x0117);
    final hasTileOffsets = entryMap.containsKey(0x0144);
    final hasTileCounts = entryMap.containsKey(0x0145);
    if (hasStripOffsets != hasStripCounts) {
      throw const FormatException('TIFF strip offsets/counts mismatch');
    }
    if (hasTileOffsets != hasTileCounts) {
      throw const FormatException('TIFF tile offsets/counts mismatch');
    }
    if (!hasStripOffsets && !hasTileOffsets) {
      throw const FormatException('TIFF IFD has no pixel offsets');
    }

    List<_TiffPixelBlock> read(int oTag, int cTag, String name) {
      final offsets = _tiffArray(entryMap[oTag]!, bigEndian, '$name offsets');
      final counts = _tiffArray(entryMap[cTag]!, bigEndian, '$name counts');
      if (offsets.isEmpty || offsets.length != counts.length) {
        throw FormatException('invalid TIFF $name offsets/counts');
      }
      final blocks = <_TiffPixelBlock>[];
      for (var i = 0; i < offsets.length; i++) {
        final o = offsets[i], n = counts[i];
        if (o > bytes.length || n > bytes.length - o) {
          throw FormatException('TIFF $name data out of bounds');
        }
        if (n > 0 && o < 8) {
          throw FormatException('TIFF $name data overlaps header');
        }
        blocks.add(_TiffPixelBlock(o, n));
      }
      return blocks;
    }

    final stripBlocks = hasStripOffsets
        ? read(0x0111, 0x0117, 'strip')
        : const <_TiffPixelBlock>[];
    final tileBlocks = hasTileOffsets
        ? read(0x0144, 0x0145, 'tile')
        : const <_TiffPixelBlock>[];
    parsedIfds.add(
      _TiffIfd(newSubfileType, subfileType, entryMap, stripBlocks, tileBlocks),
    );
    offset = _tiffU32(bytes, tableEnd, bigEndian);
  }

  if (parsedIfds.isEmpty) throw const FormatException('TIFF has no IFD');
  _validateTiffExternalValueRanges(externalValueRanges);

  metadataRanges.sort(_compareTiffRanges);
  final sortedPixelBlocks = <_TiffPixelBlock>[];
  for (final parsed in parsedIfds) {
    sortedPixelBlocks
      ..addAll(parsed.stripBlocks)
      ..addAll(parsed.tileBlocks);
  }
  sortedPixelBlocks.removeWhere((b) => b.length == 0);
  sortedPixelBlocks.sort((a, b) => a.sourceOffset.compareTo(b.sourceOffset));
  var metadataIndex = 0;
  for (var i = 0; i < sortedPixelBlocks.length; i++) {
    final block = sortedPixelBlocks[i];
    final start = block.sourceOffset, end = start + block.length;
    while (metadataIndex < metadataRanges.length &&
        metadataRanges[metadataIndex].end <= start) {
      metadataIndex++;
    }
    if (metadataIndex < metadataRanges.length &&
        metadataRanges[metadataIndex].start < end) {
      throw const FormatException('TIFF pixel data overlaps metadata');
    }
    if (i > 0) {
      final prev = sortedPixelBlocks[i - 1];
      if (start < prev.sourceOffset + prev.length) {
        throw const FormatException('overlapping TIFF pixel data ranges');
      }
    }
  }

  final keptIfds = <_KeptTiffIfd>[];
  final hasNonReduced = parsedIfds.any((p) => !_isReducedTiffIfd(p));
  for (var i = 0; i < parsedIfds.length; i++) {
    final parsed = parsedIfds[i];
    if (_isReducedTiffIfd(parsed) && (hasNonReduced || i > 0)) continue;

    final entries = <_TiffOutEntry>[];
    for (final e in parsed.entries.values) {
      if (!_tiffWhitelist.contains(e.tag) || _tiffPixelTags.contains(e.tag)) {
        continue;
      }
      final sourceOffset = e.sourceOffset;
      final valueKey = sourceOffset != null
          ? '$sourceOffset:${e.valueBytes.length}'
          : null;
      entries.add(
        _TiffOutEntry.raw(
          e.tag,
          e.type,
          e.count,
          e.valueBytes,
          valueKey: valueKey,
        ),
      );
    }

    final groups = <_TiffPixelGroup>[];
    void addGroup(int ot, int ct, List<_TiffPixelBlock> blocks) {
      if (blocks.isEmpty) return;
      final oe = _TiffOutEntry.longList(ot, blocks.length);
      final ce = _TiffOutEntry.longList(ct, blocks.length);
      for (var j = 0; j < blocks.length; j++) {
        ce.longValues![j] = blocks[j].length;
      }
      entries
        ..add(oe)
        ..add(ce);
      groups.add(_TiffPixelGroup(oe, blocks));
    }

    addGroup(0x0111, 0x0117, parsed.stripBlocks);
    addGroup(0x0144, 0x0145, parsed.tileBlocks);
    entries.sort((a, b) => a.tag.compareTo(b.tag));
    keptIfds.add(_KeptTiffIfd(entries, groups));
  }

  if (keptIfds.isEmpty) {
    throw const FormatException('TIFF has no pages to keep');
  }

  var position = 8;
  final ifdOffsets = <int>[];
  for (final ifd in keptIfds) {
    ifdOffsets.add(position);
    position += 2 + 12 * ifd.entries.length + 4;
  }
  final sharedDataOffsets = <String, int>{};
  for (final ifd in keptIfds) {
    for (final e in ifd.entries) {
      final length = e.byteLength;
      if (length <= 4) continue;
      final key = e.valueKey;
      final existing = key != null ? sharedDataOffsets[key] : null;
      if (existing != null) {
        e.dataOffset = existing;
      } else {
        position = _alignTiff2(position);
        e.dataOffset = position;
        if (key != null) sharedDataOffsets[key] = position;
        position += length;
      }
    }
  }
  position = _alignTiff2(position);
  final copiedBlocks = <_TiffPixelBlock>[];
  for (final ifd in keptIfds) {
    for (final group in ifd.pixelGroups) {
      for (final block in group.blocks) {
        position = _alignTiff2(position);
        block.newOffset = position;
        position += block.length;
        copiedBlocks.add(block);
      }
    }
  }

  var totalCopiedBytes = 0;
  for (final block in copiedBlocks) {
    totalCopiedBytes += block.length;
  }
  final countedValueKeys = <String>{};
  for (final ifd in keptIfds) {
    for (final e in ifd.entries) {
      if (e.longValues == null && e.byteLength > 4) {
        final key = e.valueKey;
        if (key != null && !countedValueKeys.add(key)) continue;
        totalCopiedBytes += e.byteLength;
      }
    }
  }
  if (totalCopiedBytes > bytes.length) {
    throw const FormatException('TIFF copy amplification');
  }
  final outputSize = position;
  if (outputSize > bytes.length * 4 + 65536) {
    throw const FormatException('TIFF output size amplification');
  }

  for (final ifd in keptIfds) {
    for (final group in ifd.pixelGroups) {
      for (var i = 0; i < group.blocks.length; i++) {
        group.offsetsEntry.longValues![i] = group.blocks[i].newOffset;
      }
    }
  }

  final out = Uint8List(outputSize);
  void w16(int o, int v) =>
      bigEndian ? _writeU16BE(out, o, v) : _writeU16LE(out, o, v);
  void w32(int o, int v) =>
      bigEndian ? _writeU32BE(out, o, v) : _writeU32LE(out, o, v);
  out[0] = out[1] = bigEndian ? 0x4D : 0x49;
  w16(2, 42);
  w32(4, ifdOffsets.first);

  for (var i = 0; i < keptIfds.length; i++) {
    final ifd = keptIfds[i];
    final base = ifdOffsets[i];
    w16(base, ifd.entries.length);
    var entryOffset = base + 2;
    for (final e in ifd.entries) {
      w16(entryOffset, e.tag);
      w16(entryOffset + 2, e.type);
      w32(entryOffset + 4, e.count);
      final length = e.byteLength;
      if (length <= 4) {
        final longValues = e.longValues;
        if (longValues != null) {
          if (longValues.isNotEmpty) w32(entryOffset + 8, longValues[0]);
        } else if (length > 0) {
          out.setRange(entryOffset + 8, entryOffset + 8 + length, e.rawBytes!);
        }
      } else {
        w32(entryOffset + 8, e.dataOffset!);
      }
      entryOffset += 12;
    }
    w32(entryOffset, i + 1 < keptIfds.length ? ifdOffsets[i + 1] : 0);
  }

  for (final ifd in keptIfds) {
    for (final e in ifd.entries) {
      final dataOffset = e.dataOffset;
      if (dataOffset == null) continue;
      final longValues = e.longValues;
      if (longValues != null) {
        for (var j = 0; j < longValues.length; j++) {
          w32(dataOffset + j * 4, longValues[j]);
        }
      } else {
        out.setRange(dataOffset, dataOffset + e.rawBytes!.length, e.rawBytes!);
      }
    }
  }

  for (final block in copiedBlocks) {
    if (block.length > 0) {
      out.setRange(
        block.newOffset,
        block.newOffset + block.length,
        bytes,
        block.sourceOffset,
      );
    }
  }
  return out;
}

class _TiffIfd {
  _TiffIfd(
    this.newSubfileType,
    this.subfileType,
    this.entries,
    this.stripBlocks,
    this.tileBlocks,
  );
  final int? newSubfileType, subfileType;
  final Map<int, _RawTiffEntry> entries;
  final List<_TiffPixelBlock> stripBlocks, tileBlocks;
}
