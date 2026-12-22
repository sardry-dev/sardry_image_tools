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
  0x015B, // JPEGTables
  0x0211, // YCbCrCoefficients
  0x0212, // YCbCrSubSampling
  0x0213, // YCbCrPositioning
  0x0214, // ReferenceBlackWhite
  0x8773, // InterColorProfile (ICC)
};

const _tiffTypeSizes = <int, int>{
  1: 1, // BYTE
  2: 1, // ASCII
  3: 2, // SHORT
  4: 4, // LONG
  5: 8, // RATIONAL
  6: 1, // SBYTE
  7: 1, // UNDEFINED
  8: 2, // SSHORT
  9: 4, // SLONG
  10: 8, // SRATIONAL
  11: 4, // FLOAT
  12: 8, // DOUBLE
  13: 4, // IFD
};

const _maxTiffPages = 256;
const _maxTiffEntriesPerIfd = 1024;

class _RawTiffEntry {
  _RawTiffEntry(
    this.tag,
    this.type,
    this.count,
    this.valueBytes, {
    this.sourceOffset,
  });

  final int tag;
  final int type;
  final int count;
  final Uint8List valueBytes;
  final int? sourceOffset;
}

class _TiffPixelBlock {
  _TiffPixelBlock(this.sourceOffset, this.length);

  final int sourceOffset;
  final int length;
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

  final int tag;
  final int type;
  final int count;
  final Uint8List? rawBytes;
  final List<int>? longValues;
  final String? valueKey;
  int? dataOffset;

  int get byteLength =>
      longValues != null ? longValues!.length * 4 : rawBytes!.length;
}

class _TiffRange {
  _TiffRange(this.start, this.end);

  final int start;
  final int end;
}

bool _tiffRangeOverlaps(int start, int end, List<_TiffRange> mergedRanges) {
  var low = 0;
  var high = mergedRanges.length - 1;
  while (low <= high) {
    final mid = (low + high) >> 1;
    final range = mergedRanges[mid];
    if (end <= range.start) {
      high = mid - 1;
    } else if (start >= range.end) {
      low = mid + 1;
    } else {
      return true;
    }
  }
  return false;
}

List<_TiffRange> _mergeTiffRanges(List<_TiffRange> ranges) {
  ranges.sort((a, b) {
    final byStart = a.start.compareTo(b.start);
    return byStart != 0 ? byStart : a.end.compareTo(b.end);
  });
  final merged = <_TiffRange>[];
  for (final range in ranges) {
    if (merged.isEmpty || range.start > merged.last.end) {
      merged.add(range);
    } else if (range.end > merged.last.end) {
      merged[merged.length - 1] = _TiffRange(merged.last.start, range.end);
    }
  }
  return merged;
}

void _validateTiffExternalValueRanges(List<_TiffRange> ranges) {
  if (ranges.length < 2) return;
  ranges.sort((a, b) {
    final byStart = a.start.compareTo(b.start);
    return byStart != 0 ? byStart : a.end.compareTo(b.end);
  });
  for (var i = 1; i < ranges.length; i++) {
    final prev = ranges[i - 1];
    final current = ranges[i];
    if (current.start >= prev.end) continue;
    if (current.start == prev.start && current.end == prev.end) continue;
    throw const FormatException('overlapping TIFF value ranges');
  }
}

bool _isReducedTiffIfd(_ParsedTiffIfd parsed) {
  final newSubfileType = parsed.newSubfileType;
  if (newSubfileType != null && (newSubfileType & 1) != 0) return true;
  return parsed.subfileType == 2;
}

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

int _tiffBytesU16(Uint8List b, int o, bool bigEndian) =>
    bigEndian ? _readU16BE(b, o) : _readU16LE(b, o);

int _tiffBytesU32(Uint8List b, int o, bool bigEndian) =>
    bigEndian ? _readU32BE(b, o) : _readU32LE(b, o);

int? _tiffReadScalar(Map<int, _RawTiffEntry> entries, int tag, bool bigEndian) {
  final entry = entries[tag];
  if (entry == null) return null;
  if (entry.count < 1) {
    throw const FormatException('invalid TIFF scalar count');
  }
  if (entry.type == 3) {
    return _tiffBytesU16(entry.valueBytes, 0, bigEndian);
  }
  if (entry.type == 4) {
    return _tiffBytesU32(entry.valueBytes, 0, bigEndian);
  }
  throw const FormatException('invalid TIFF scalar type');
}

List<int> _tiffReadArray(_RawTiffEntry entry, bool bigEndian, String name) {
  if (entry.type != 3 && entry.type != 4) {
    throw FormatException('invalid TIFF $name type');
  }
  if (entry.count == 0) return const [];
  final values = <int>[];
  if (entry.type == 3) {
    for (var i = 0; i < entry.count; i++) {
      values.add(_tiffBytesU16(entry.valueBytes, i * 2, bigEndian));
    }
  } else {
    for (var i = 0; i < entry.count; i++) {
      values.add(_tiffBytesU32(entry.valueBytes, i * 4, bigEndian));
    }
  }
  return values;
}

Uint8List _sanitizeTiff(Uint8List bytes) {
  if (bytes.length < 8) {
    throw const FormatException('truncated TIFF');
  }
  final bool bigEndian;
  if (bytes[0] == 0x49 && bytes[1] == 0x49) {
    bigEndian = false;
  } else if (bytes[0] == 0x4D && bytes[1] == 0x4D) {
    bigEndian = true;
  } else {
    throw const FormatException('invalid TIFF byte order');
  }
  final version = _tiffU16(bytes, 2, bigEndian);
  if (version == 43) {
    throw const FormatException('BigTIFF is not supported');
  }
  if (version != 42) {
    throw const FormatException('invalid TIFF version');
  }
  // CR2 は TIFF ヘッダ直後（オフセット 8）に "CR\x02\x00" を持つ。
  if (bytes.length >= 12 &&
      bytes[8] == 0x43 &&
      bytes[9] == 0x52 &&
      bytes[10] == 0x02 &&
      bytes[11] == 0x00) {
    throw const FormatException('Canon CR2 is not supported');
  }

  final firstIfdOffset = _tiffU32(bytes, 4, bigEndian);
  if (firstIfdOffset < 8 || firstIfdOffset > bytes.length - 2) {
    throw const FormatException('invalid TIFF IFD offset');
  }

  final visited = <int>{};
  final seenPixelRanges = <String>{};
  final parsedIfds = <_ParsedTiffIfd>[];
  final metadataRanges = <_TiffRange>[_TiffRange(0, 8)];
  final externalValueRanges = <_TiffRange>[];
  var offset = firstIfdOffset;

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
      final typeSize = _tiffTypeSizes[type];
      if (typeSize == null) {
        throw const FormatException('invalid TIFF entry type');
      }
      if (count > bytes.length + 4) {
        throw const FormatException('invalid TIFF entry count');
      }
      final byteLength = count * typeSize;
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
        final valueRange = _TiffRange(valueOffset, valueOffset + byteLength);
        externalValueRanges.add(valueRange);
        metadataRanges.add(valueRange);
      } else {
        valueBytes = Uint8List.fromList(
          bytes.sublist(entryOffset + 8, entryOffset + 8 + byteLength),
        );
      }
      if (entryMap.containsKey(tag)) {
        throw const FormatException('duplicate TIFF tag');
      }
      entryMap[tag] = _RawTiffEntry(
        tag,
        type,
        count,
        valueBytes,
        sourceOffset: sourceOffset,
      );
      entryOffset += 12;
    }

    if (entryMap.containsKey(0xC612) || entryMap.containsKey(0x014A)) {
      throw const FormatException('camera RAW TIFF is not supported');
    }
    if (entryMap.containsKey(0x0201)) {
      throw const FormatException('old-style JPEG TIFF is not supported');
    }
    final compression = _tiffReadScalar(entryMap, 0x0103, bigEndian);
    if (compression == 6) {
      throw const FormatException(
        'old-style JPEG compression is not supported',
      );
    }
    final newSubfileType = _tiffReadScalar(entryMap, 0x00FE, bigEndian);
    final subfileType = _tiffReadScalar(entryMap, 0x00FF, bigEndian);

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

    List<_TiffPixelBlock> readBlocks(
      int offsetsTag,
      int countsTag,
      String name,
    ) {
      final offsets = _tiffReadArray(
        entryMap[offsetsTag]!,
        bigEndian,
        '$name offsets',
      );
      final counts = _tiffReadArray(
        entryMap[countsTag]!,
        bigEndian,
        '$name counts',
      );
      if (offsets.isEmpty || offsets.length != counts.length) {
        throw FormatException('invalid TIFF $name offsets/counts');
      }
      final blocks = <_TiffPixelBlock>[];
      for (var i = 0; i < offsets.length; i++) {
        final sourceOffset = offsets[i];
        final length = counts[i];
        if (sourceOffset < 0 || length < 0) {
          throw FormatException('invalid TIFF $name range');
        }
        if (sourceOffset > bytes.length ||
            length > bytes.length - sourceOffset) {
          throw FormatException('TIFF $name data out of bounds');
        }
        if (length > 0) {
          if (sourceOffset < 8) {
            throw FormatException('TIFF $name data overlaps header');
          }
          if (!seenPixelRanges.add('$sourceOffset:$length')) {
            throw const FormatException('duplicate TIFF pixel data reference');
          }
        }
        blocks.add(_TiffPixelBlock(sourceOffset, length));
      }
      return blocks;
    }

    final stripBlocks = hasStripOffsets
        ? readBlocks(0x0111, 0x0117, 'strip')
        : const <_TiffPixelBlock>[];
    final tileBlocks = hasTileOffsets
        ? readBlocks(0x0144, 0x0145, 'tile')
        : const <_TiffPixelBlock>[];

    final parsed = _ParsedTiffIfd(
      newSubfileType: newSubfileType,
      subfileType: subfileType,
      entries: entryMap,
      stripBlocks: stripBlocks,
      tileBlocks: tileBlocks,
    );
    parsedIfds.add(parsed);

    final nextIfdOffset = _tiffU32(bytes, tableEnd, bigEndian);
    if (nextIfdOffset != 0 &&
        (nextIfdOffset < 8 || nextIfdOffset > bytes.length - 2)) {
      throw const FormatException('invalid TIFF next IFD offset');
    }
    offset = nextIfdOffset;
  }

  if (parsedIfds.isEmpty) {
    throw const FormatException('TIFF has no IFD');
  }

  _validateTiffExternalValueRanges(externalValueRanges);

  final mergedMetadataRanges = _mergeTiffRanges(metadataRanges);
  final sortedPixelBlocks = <_TiffPixelBlock>[];
  for (final parsed in parsedIfds) {
    sortedPixelBlocks
      ..addAll(parsed.stripBlocks)
      ..addAll(parsed.tileBlocks);
  }
  sortedPixelBlocks.removeWhere((block) => block.length == 0);
  sortedPixelBlocks.sort((a, b) {
    final byStart = a.sourceOffset.compareTo(b.sourceOffset);
    return byStart != 0 ? byStart : a.length.compareTo(b.length);
  });
  for (var i = 0; i < sortedPixelBlocks.length; i++) {
    final block = sortedPixelBlocks[i];
    final start = block.sourceOffset;
    final end = start + block.length;
    if (_tiffRangeOverlaps(start, end, mergedMetadataRanges)) {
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
  final hasNonReducedIfd = parsedIfds.any(
    (parsed) => !_isReducedTiffIfd(parsed),
  );
  for (var i = 0; i < parsedIfds.length; i++) {
    final parsed = parsedIfds[i];
    final isReducedThumbnail = _isReducedTiffIfd(parsed);
    if (isReducedThumbnail && (hasNonReducedIfd || i > 0)) continue;

    final entries = <_TiffOutEntry>[];
    for (final entry in parsed.entries.values) {
      if (!_tiffWhitelist.contains(entry.tag)) continue;
      if (entry.tag == 0x0111 ||
          entry.tag == 0x0117 ||
          entry.tag == 0x0144 ||
          entry.tag == 0x0145) {
        continue;
      }
      final sourceOffset = entry.sourceOffset;
      final valueKey = sourceOffset != null
          ? '$sourceOffset:${entry.valueBytes.length}'
          : null;
      entries.add(
        _TiffOutEntry.raw(
          entry.tag,
          entry.type,
          entry.count,
          entry.valueBytes,
          valueKey: valueKey,
        ),
      );
    }

    final groups = <_TiffPixelGroup>[];
    if (parsed.stripBlocks.isNotEmpty) {
      final offsetsEntry = _TiffOutEntry.longList(
        0x0111,
        parsed.stripBlocks.length,
      );
      final countsEntry = _TiffOutEntry.longList(
        0x0117,
        parsed.stripBlocks.length,
      );
      for (var j = 0; j < parsed.stripBlocks.length; j++) {
        countsEntry.longValues![j] = parsed.stripBlocks[j].length;
      }
      entries
        ..add(offsetsEntry)
        ..add(countsEntry);
      groups.add(_TiffPixelGroup(offsetsEntry, parsed.stripBlocks));
    }
    if (parsed.tileBlocks.isNotEmpty) {
      final offsetsEntry = _TiffOutEntry.longList(
        0x0144,
        parsed.tileBlocks.length,
      );
      final countsEntry = _TiffOutEntry.longList(
        0x0145,
        parsed.tileBlocks.length,
      );
      for (var j = 0; j < parsed.tileBlocks.length; j++) {
        countsEntry.longValues![j] = parsed.tileBlocks[j].length;
      }
      entries
        ..add(offsetsEntry)
        ..add(countsEntry);
      groups.add(_TiffPixelGroup(offsetsEntry, parsed.tileBlocks));
    }
    entries.sort((a, b) => a.tag.compareTo(b.tag));
    for (var j = 1; j < entries.length; j++) {
      if (entries[j - 1].tag == entries[j].tag) {
        throw const FormatException('duplicate TIFF output tag');
      }
    }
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
    for (final entry in ifd.entries) {
      final length = entry.byteLength;
      if (length > 4) {
        final key = entry.valueKey;
        final existing = key != null ? sharedDataOffsets[key] : null;
        if (existing != null) {
          entry.dataOffset = existing;
        } else {
          position = _alignTiff2(position);
          entry.dataOffset = position;
          if (key != null) sharedDataOffsets[key] = position;
          position += length;
        }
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
    for (final entry in ifd.entries) {
      if (entry.longValues == null && entry.byteLength > 4) {
        final key = entry.valueKey;
        if (key != null && !countedValueKeys.add(key)) continue;
        totalCopiedBytes += entry.byteLength;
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
  if (bigEndian) {
    out[0] = 0x4D;
    out[1] = 0x4D;
    _writeU16BE(out, 2, 42);
    _writeU32BE(out, 4, ifdOffsets.first);
  } else {
    out[0] = 0x49;
    out[1] = 0x49;
    _writeU16LE(out, 2, 42);
    _writeU32LE(out, 4, ifdOffsets.first);
  }

  for (var i = 0; i < keptIfds.length; i++) {
    final ifd = keptIfds[i];
    final base = ifdOffsets[i];
    if (bigEndian) {
      _writeU16BE(out, base, ifd.entries.length);
    } else {
      _writeU16LE(out, base, ifd.entries.length);
    }
    var entryOffset = base + 2;
    for (final entry in ifd.entries) {
      if (bigEndian) {
        _writeU16BE(out, entryOffset, entry.tag);
        _writeU16BE(out, entryOffset + 2, entry.type);
        _writeU32BE(out, entryOffset + 4, entry.count);
      } else {
        _writeU16LE(out, entryOffset, entry.tag);
        _writeU16LE(out, entryOffset + 2, entry.type);
        _writeU32LE(out, entryOffset + 4, entry.count);
      }
      final length = entry.byteLength;
      if (length <= 4) {
        if (entry.longValues != null) {
          if (entry.longValues!.isNotEmpty) {
            if (bigEndian) {
              _writeU32BE(out, entryOffset + 8, entry.longValues![0]);
            } else {
              _writeU32LE(out, entryOffset + 8, entry.longValues![0]);
            }
          }
        } else if (length > 0) {
          out.setRange(
            entryOffset + 8,
            entryOffset + 8 + length,
            entry.rawBytes!,
          );
        }
      } else {
        final dataOffset = entry.dataOffset!;
        if (bigEndian) {
          _writeU32BE(out, entryOffset + 8, dataOffset);
        } else {
          _writeU32LE(out, entryOffset + 8, dataOffset);
        }
      }
      entryOffset += 12;
    }
    final nextOffset = i + 1 < keptIfds.length ? ifdOffsets[i + 1] : 0;
    if (bigEndian) {
      _writeU32BE(out, entryOffset, nextOffset);
    } else {
      _writeU32LE(out, entryOffset, nextOffset);
    }
  }

  for (final ifd in keptIfds) {
    for (final entry in ifd.entries) {
      final dataOffset = entry.dataOffset;
      if (dataOffset == null) continue;
      if (entry.longValues != null) {
        for (var j = 0; j < entry.longValues!.length; j++) {
          if (bigEndian) {
            _writeU32BE(out, dataOffset + j * 4, entry.longValues![j]);
          } else {
            _writeU32LE(out, dataOffset + j * 4, entry.longValues![j]);
          }
        }
      } else {
        out.setRange(
          dataOffset,
          dataOffset + entry.rawBytes!.length,
          entry.rawBytes!,
        );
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

class _ParsedTiffIfd {
  _ParsedTiffIfd({
    required this.newSubfileType,
    required this.subfileType,
    required this.entries,
    required this.stripBlocks,
    required this.tileBlocks,
  });

  final int? newSubfileType;
  final int? subfileType;
  final Map<int, _RawTiffEntry> entries;
  final List<_TiffPixelBlock> stripBlocks;
  final List<_TiffPixelBlock> tileBlocks;
}
