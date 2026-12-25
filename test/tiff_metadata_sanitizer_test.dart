import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:sardry_image_tools/sardry_image_tools.dart';

const _typeSizes = [0, 1, 1, 2, 4, 8, 1, 1, 2, 4, 8, 4, 8, 4];
Uint8List _hex(String hex) => Uint8List.fromList([
  for (final t in hex.split(' ')) int.parse(t, radix: 16),
]);

class _Tag {
  _Tag(this.tag, this.type, this.data, [this.k, this.d = 0]);
  final int tag, type, d;
  final Object? k;
  Uint8List data;
  int? offset;
  int get count => data.length ~/ _typeSizes[type];
}

Uint8List _intData(List<int> values, int size, bool le) => Uint8List.fromList([
  for (final v in values)
    for (var j = 0; j < size; j++) (v >> (8 * (le ? j : size - 1 - j))) & 0xFF,
]);
void _w16(Uint8List b, int o, int v, bool le) =>
    b.setRange(o, o + 2, _intData([v], 2, le));
void _w32(Uint8List b, int o, int v, bool le) =>
    b.setRange(o, o + 4, _intData([v], 4, le));
int _r16(Uint8List b, int o, bool le) =>
    le ? b[o] | (b[o + 1] << 8) : (b[o] << 8) | b[o + 1];
int _r32(Uint8List b, int o, bool le) => le
    ? b[o] | (b[o + 1] << 8) | (b[o + 2] << 16) | (b[o + 3] << 24)
    : (b[o] << 24) | (b[o + 1] << 16) | (b[o + 2] << 8) | b[o + 3];
_Tag _short(int tag, List<int> v, bool le) => _Tag(tag, 3, _intData(v, 2, le));
_Tag _long(int tag, List<int> v, bool le) => _Tag(tag, 4, _intData(v, 4, le));
_Tag _rational(int tag, int n, int d, bool le, [Object? k]) =>
    _Tag(tag, 5, _intData([n, d], 4, le), k);
_Tag _ascii(int tag, String v) =>
    _Tag(tag, 2, Uint8List.fromList([...ascii.encode(v), 0]));
_Tag _bytes(int tag, int type, List<int> b, [Object? k, int d = 0]) =>
    _Tag(tag, type, Uint8List.fromList(b), k, d);

class _Page {
  _Page(
    this.w,
    this.h,
    this.blocks, {
    this.tiled = false,
    this.o,
    this.icc,
    this.iccKey,
    this.tags = const [],
    this.short = false,
    this.pixels = true,
  });
  final int w, h;
  final List<Uint8List> blocks;
  final bool tiled, short, pixels;
  final int? o;
  final List<int>? icc;
  final Object? iccKey;
  final List<_Tag> tags;
}

Uint8List _tiff(bool le, List<_Page> pages, {bool circular = false}) {
  final perPage = <List<_Tag>>[];
  for (final p in pages) {
    final byTag = <int, _Tag>{
      0x0100: _short(0x0100, [p.w], le),
      0x0101: _short(0x0101, [p.h], le),
      0x0102: _short(0x0102, [8, 8, 8], le),
      0x0103: _short(0x0103, [1], le),
      0x0106: _short(0x0106, [2], le),
      0x0115: _short(0x0115, [3], le),
      if (!p.tiled) 0x0116: _long(0x0116, [p.h], le),
      if (p.o != null) 0x0112: _short(0x0112, [p.o!], le),
      if (p.icc != null) 0x8773: _bytes(0x8773, 7, p.icc!, p.iccKey),
      for (final e in p.tags) e.tag: e,
    };
    if (p.pixels) {
      final ot = p.tiled ? 0x0144 : 0x0111, ct = p.tiled ? 0x0145 : 0x0117;
      final z = List<int>.filled(p.blocks.length, 0);
      final cs = [for (final b in p.blocks) b.length];
      byTag[ot] = p.short ? _short(ot, z, le) : _long(ot, z, le);
      byTag[ct] = p.short ? _short(ct, cs, le) : _long(ct, cs, le);
    }
    perPage.add(byTag.values.toList()..sort((a, b) => a.tag.compareTo(b.tag)));
  }
  var pos = 8;
  final ifdOffsets = <int>[];
  for (final es in perPage) {
    ifdOffsets.add(pos);
    pos += 2 + es.length * 12 + 4;
  }
  final shared = <Object, int>{};
  for (final es in perPage) {
    for (final e in es) {
      if (e.data.length <= 4) continue;
      final key = e.k, prev = key != null ? shared[key] : null;
      if (prev != null) {
        e.offset = prev + e.d;
      } else {
        pos = (pos + 1) & ~1;
        e.offset = pos;
        if (key != null) shared[key] = pos;
        pos += e.data.length;
      }
    }
  }
  pos = (pos + 1) & ~1;
  final blockOffsets = <List<int>>[];
  for (var i = 0; i < pages.length; i++) {
    final p = pages[i], os = <int>[];
    for (final b in p.blocks) {
      os.add(pos);
      pos += b.length;
    }
    blockOffsets.add(os);
    if (p.pixels) {
      final e = perPage[i].firstWhere(
        (x) => x.tag == (p.tiled ? 0x0144 : 0x0111),
      );
      e.data = _intData(os, p.short ? 2 : 4, le);
    }
  }
  final out = Uint8List(pos);
  out[0] = out[1] = le ? 0x49 : 0x4D;
  _w16(out, 2, 42, le);
  _w32(out, 4, 8, le);
  for (var i = 0; i < perPage.length; i++) {
    final es = perPage[i];
    _w16(out, ifdOffsets[i], es.length, le);
    var eo = ifdOffsets[i] + 2;
    for (final e in es) {
      _w16(out, eo, e.tag, le);
      _w16(out, eo + 2, e.type, le);
      _w32(out, eo + 4, e.count, le);
      if (e.data.length > 4) {
        _w32(out, eo + 8, e.offset!, le);
      } else {
        out.setRange(eo + 8, eo + 8 + e.data.length, e.data);
      }
      eo += 12;
    }
    final next = circular
        ? ifdOffsets[0]
        : (i + 1 < perPage.length ? ifdOffsets[i + 1] : 0);
    _w32(out, eo, next, le);
  }
  for (var i = 0; i < perPage.length; i++) {
    for (final e in perPage[i]) {
      if (e.offset != null) {
        out.setRange(e.offset!, e.offset! + e.data.length, e.data);
      }
    }
    for (var j = 0; j < pages[i].blocks.length; j++) {
      final b = pages[i].blocks[j], off = blockOffsets[i][j];
      out.setRange(off, off + b.length, b);
    }
  }
  return out;
}

typedef _Entry = ({int t, int n, int o, int l, int? v, Uint8List d});
typedef _Tiff = ({bool le, List<Map<int, _Entry>> ifds});
_Tiff _parse(Uint8List b) {
  final le = b[0] == 0x49, ifds = <Map<int, _Entry>>[], seen = <int>{};
  var off = _r32(b, 4, le);
  while (off != 0) {
    expect(off >= 8 && off <= b.length - 2 && seen.add(off), isTrue);
    final n = _r16(b, off, le), end = off + 2 + n * 12;
    expect(end + 4 <= b.length, isTrue);
    final es = <int, _Entry>{};
    for (var i = 0, eo = off + 2; i < n; i++, eo += 12) {
      final tag = _r16(b, eo, le), type = _r16(b, eo + 2, le);
      final sz = _typeSizes[type], len = _r32(b, eo + 4, le) * sz;
      int? vo;
      final Uint8List d;
      if (len > 4) {
        vo = _r32(b, eo + 8, le);
        expect(vo + len <= b.length, isTrue);
        d = Uint8List.sublistView(b, vo, vo + len);
      } else {
        d = Uint8List.sublistView(b, eo + 8, eo + 8 + len);
      }
      es[tag] = (t: type, n: len ~/ sz, o: eo, l: len, v: vo, d: d);
    }
    final next = _r32(b, end, le);
    expect(next == 0 || (next >= 8 && next <= b.length - 2), isTrue);
    ifds.add(es);
    off = next;
  }
  return (le: le, ifds: ifds);
}

List<int> _vals(_Entry e, bool le) {
  if (e.t == 3) return [for (var i = 0; i < e.l; i += 2) _r16(e.d, i, le)];
  if (e.t == 4) return [for (var i = 0; i < e.l; i += 4) _r32(e.d, i, le)];
  return e.d.toList();
}

Map<int, List<int>> _tags(Uint8List bytes) {
  final s = _parse(bytes);
  return {for (final e in s.ifds.first.entries) e.key: _vals(e.value, s.le)};
}

void _check(Uint8List bytes) {
  final s = _parse(bytes);
  for (final ifd in s.ifds) {
    for (final e in ifd.values) {
      if (e.v != null) {
        expect(e.v!.isEven && e.v! >= 8 && e.v! + e.l <= bytes.length, isTrue);
      } else if (!s.le && e.t == 3 && e.l < 4) {
        expect(
          bytes.sublist(e.o + 8 + e.l, e.o + 12).every((x) => x == 0),
          isTrue,
        );
      }
    }
    for (final (ot, ct) in const [(0x0111, 0x0117), (0x0144, 0x0145)]) {
      final off = ifd[ot];
      if (off == null) continue;
      final cnt = ifd[ct]!;
      expect([off.t, cnt.t], [4, 4]);
      final os = _vals(off, s.le), cs = _vals(cnt, s.le);
      expect(os.length, cs.length);
      for (var i = 0; i < os.length; i++) {
        expect(os[i].isEven && os[i] + cs[i] <= bytes.length, isTrue);
      }
    }
  }
}

Uint8List _rgb(int w, int h) => Uint8List.fromList([
  for (var i = 0; i < w * h * 3; i++) (i * 37 + 11) & 0xFF,
]);
Uint8List _pix(img.Image image) => image.getBytes(order: img.ChannelOrder.rgb);
String _latin(Uint8List b) => latin1.decode(b, allowInvalid: true);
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
SanitizeResult _run(bool le, List<_Page> pages) => _strip(_tiff(le, pages));
void _fail(Uint8List input) {
  final r = _strip(input);
  expect([r.failed, r.bytes], [true, input]);
}

void _noSecret(Uint8List bytes, String token) {
  expect(_latin(bytes), isNot(contains(token)));
}

void main() {
  group('TIFF メタデータ除去', () {
    for (final le in [true, false]) {
      final endian = le ? 'LE' : 'BE';
      test('$endian で EXIF/GPS/XMP/Software 等を除去し画素と ICC を保持する', () {
        final rgb = _rgb(2, 2),
            icc = ascii.encode('FAKE_ICC_PROFILE_DATA_1234');
        final tags = [
          _ascii(0x010D, 'SecretDocumentName'),
          _ascii(0x010F, 'SardryCam'),
          _ascii(0x0131, 'SecretSoftware'),
          _ascii(0x013B, 'SecretArtist'),
          _ascii(0x8298, 'SecretCopyright'),
          _long(0x8769, [0], le),
          _long(0x8825, [0], le),
          _bytes(0x02BC, 7, utf8.encode('<x:xmpmeta>SecretXMP</x:xmpmeta>')),
          _bytes(0x83BB, 7, ascii.encode('SecretIPTC')),
          _bytes(0x8649, 7, ascii.encode('Photoshop 3.0 SecretIRB')),
          _bytes(0x927C, 7, ascii.encode('SecretMakerNote')),
          _rational(0x011A, 72, 1, le),
        ];
        final page = _Page(2, 2, [rgb], o: 6, icc: icc, tags: tags);
        final r = _run(le, [page]);
        expect(r.failed, isFalse);
        _check(r.bytes);
        final text = _latin(r.bytes);
        for (final s
            in 'SecretDocumentName|SardryCam|SecretSoftware|SecretArtist|SecretCopyright|SecretXMP|SecretIPTC|SecretIRB|SecretMakerNote'
                .split('|')) {
          expect(text, isNot(contains(s)));
        }
        final d = img.decodeTiff(r.bytes)!;
        expect([d.width, d.height], [2, 2]);
        expect(_pix(d), rgb);
        final outTags = _tags(r.bytes);
        expect(outTags[0x0112], [6]);
        expect(outTags[0x8773], icc);
        expect(outTags[0x011A], isNotNull);
        expect(
          [0x010F, 0x02BC, 0x8769, 0x8825].where(outTags.containsKey),
          isEmpty,
        );
        expect(outTags.keys.toList(), orderedEquals([...outTags.keys]..sort()));
      });
    }
    test('Orientation と ICC プロファイルを代表値で保持する', () {
      final icc = [0, 1, 2, 3, 4, 5, 6, 7];
      for (final (le, o) in [(true, 2), (false, 8)]) {
        final page = _Page(1, 1, [_rgb(1, 1)], o: o, icc: icc);
        final r = _run(le, [page]);
        expect(r.failed, isFalse);
        final tags = _tags(r.bytes);
        expect(tags[0x0112], [o]);
        expect(tags[0x8773], icc);
        expect(img.decodeTiff(r.bytes)!.width, 1);
      }
    });
    test('マルチページと縮小サムネイル IFD を除外する', () {
      final main1 = _rgb(2, 2), thumb = _rgb(1, 1), main2 = _rgb(3, 2);
      final reduced = _long(0x00FE, [1], true);
      final thumbTags = [reduced, _ascii(0x0131, 'SecretThumbnail')];
      final pages = _run(true, [
        _Page(2, 2, [main1], tags: [_ascii(0x0131, 'SecretPage0')]),
        _Page(1, 1, [thumb], tags: thumbTags),
        _Page(3, 2, [main2], tags: [_ascii(0x0131, 'SecretPage2')]),
      ]);
      expect(pages.failed, isFalse);
      final text = _latin(pages.bytes);
      for (final s in 'SecretPage0|SecretThumbnail|SecretPage2'.split('|')) {
        expect(text, isNot(contains(s)));
      }
      final d = img.decodeTiff(pages.bytes)!;
      expect(d.numFrames, 2);
      final f1 = d.getFrame(1);
      expect([d.width, d.height, f1.width, f1.height], [2, 2, 3, 2]);
      final oldTags = [
        _short(0x00FF, [2], true),
        _ascii(0x0131, 'SecretOldThumbnail'),
      ];
      final old = _run(true, [
        _Page(2, 2, [main1]),
        _Page(1, 1, [thumb], tags: oldTags),
        _Page(3, 2, [main2]),
      ]);
      expect(old.failed, isFalse);
      _check(old.bytes);
      _noSecret(old.bytes, 'SecretOldThumbnail');
      final od = img.decodeTiff(old.bytes)!;
      expect([od.numFrames, od.width, od.getFrame(1).width], [2, 2, 3]);
      final p0Tags = [reduced, _ascii(0x0131, 'SecretPage0Thumbnail')];
      final page0 = _run(true, [
        _Page(1, 1, [thumb], tags: p0Tags),
        _Page(2, 2, [main1]),
      ]);
      expect(page0.failed, isFalse);
      _noSecret(page0.bytes, 'SecretPage0Thumbnail');
      final p0 = img.decodeTiff(page0.bytes)!;
      expect([p0.numFrames, p0.width, p0.height], [1, 2, 2]);
      final all = _run(true, [
        _Page(1, 1, [thumb], tags: [reduced]),
        _Page(2, 2, [main1], tags: [reduced]),
      ]);
      expect(all.failed, isFalse);
      final ad = img.decodeTiff(all.bytes)!;
      expect([ad.numFrames, ad.width], [1, 1]);
    });
    test('タイル TIFF のタイルデータとオフセットを再構成する', () {
      final rgb = _rgb(4, 4), tiles = _tiles(rgb, 4, 4, 2, 2);
      final tags = [
        _short(0x0142, [2], false),
        _short(0x0143, [2], false),
        _ascii(0x0131, 'SecretTileSoftware'),
      ];
      final r = _run(false, [_Page(4, 4, tiles, tiled: true, tags: tags)]);
      expect(r.failed, isFalse);
      expect(_latin(r.bytes), isNot(contains('SecretTileSoftware')));
      final d = img.decodeTiff(r.bytes)!;
      expect([d.width, d.height], [4, 4]);
      expect(_pix(d), rgb);
      final outTags = _tags(r.bytes);
      expect(outTags.containsKey(0x0144), isTrue);
      expect(outTags.containsKey(0x0145), isTrue);
      expect(outTags.containsKey(0x0111), isFalse);
      expect(outTags.containsKey(0x0117), isFalse);
    });
    for (final le in [true, false]) {
      final endian = le ? 'LE' : 'BE';
      test('$endian で SHORT オフセットを LONG に書き換え境界と整合性を保つ', () {
        final rgb1 = _rgb(1, 1);
        final in1 = _tiff(le, [
          _Page(1, 1, [rgb1], short: true),
        ]);
        final ie = _parse(in1).ifds.single;
        final ia = ie[0x0111]!, ib = ie[0x0117]!;
        expect([ia.t, ia.v, ib.t, ib.v], [3, null, 3, null]);
        final r1 = _strip(in1);
        expect(r1.failed, isFalse);
        _check(r1.bytes);
        final oe = _parse(r1.bytes).ifds.single;
        final oa = oe[0x0111]!, ob = oe[0x0117]!;
        expect([oa.t, ob.t, oa.n, ob.n], [4, 4, 1, 1]);
        final o1 = _vals(oa, le);
        expect(o1, hasLength(1));
        final s1 = o1.single;
        expect(s1.isEven && s1 + rgb1.length <= r1.bytes.length, isTrue);
        expect(_vals(ob, le), [rgb1.length]);
        expect(_pix(img.decodeTiff(r1.bytes)!), rgb1);
        final rgb3 = _rgb(1, 3);
        final blocks = List.generate(
          3,
          (r) => Uint8List.fromList(rgb3.sublist(r * 3, r * 3 + 3)),
        );
        final tag3 = _long(0x0116, [1], le);
        final page3 = _Page(1, 3, blocks, short: true, tags: [tag3]);
        final in3 = _tiff(le, [page3]);
        final ie3 = _parse(in3).ifds.single;
        final ia3 = ie3[0x0111]!, ib3 = ie3[0x0117]!;
        expect([ia3.t, ia3.n, ia3.v != null], [3, 3, true]);
        expect([ib3.t, ib3.n, ib3.v != null], [3, 3, true]);
        final r3 = _strip(in3);
        expect(r3.failed, isFalse);
        _check(r3.bytes);
        final oe3 = _parse(r3.bytes).ifds.single;
        final oa3 = oe3[0x0111]!, ob3 = oe3[0x0117]!;
        expect([oa3.t, oa3.n, oa3.v != null], [4, 3, true]);
        expect([ob3.t, ob3.n, ob3.v != null], [4, 3, true]);
        final o3 = _vals(oa3, le);
        expect(o3, hasLength(3));
        expect(o3.every((o) => o.isEven), isTrue);
        expect(_vals(ob3, le), [3, 3, 3]);
        final d3 = img.decodeTiff(r3.bytes)!;
        expect([d3.width, d3.height], [1, 3]);
        expect(_pix(d3), rgb3);
      });
    }
    test('複数ページ・複数エントリで共有された外部タグ値を共有オフセットに書き込む', () {
      for (final le in [true, false]) {
        final main1 = _rgb(1, 1), main2 = _rgb(2, 1);
        final icc = ascii.encode('SHARED_ICC_PROFILE_DATA_0123456789');
        final rational = _rational(0x011A, 300, 1, le);
        final tags = [
          _rational(0x011A, 300, 1, le, 'r'),
          _rational(0x011B, 300, 1, le, 'r'),
        ];
        final page1 = _Page(1, 1, [main1], icc: icc, iccKey: 'i', tags: tags);
        final page2 = _Page(2, 1, [main2], icc: icc, iccKey: 'i');
        final input = _tiff(le, [page1, page2]);
        final inS = _parse(input).ifds;
        expect(inS[0][0x8773]!.v, isNotNull);
        expect(inS[0][0x8773]!.v, inS[1][0x8773]!.v);
        expect(inS[0][0x011A]!.v, inS[0][0x011B]!.v);
        final r = _strip(input);
        expect(r.failed, isFalse);
        _check(r.bytes);
        final out = _parse(r.bytes).ifds;
        expect(out, hasLength(2));
        final o0 = out[0], o1 = out[1];
        expect(o0[0x8773]!.v, isNotNull);
        expect(o1[0x8773]!.v, o0[0x8773]!.v);
        expect(_vals(o0[0x8773]!, le), icc.toList());
        expect(_vals(o1[0x8773]!, le), icc.toList());
        expect(o0[0x011A]!.v, isNotNull);
        expect(o0[0x011B]!.v, o0[0x011A]!.v);
        expect(_vals(o0[0x011A]!, le), rational.data.toList());
        expect(_vals(o0[0x011B]!, le), rational.data.toList());
        final d = img.decodeTiff(r.bytes)!;
        expect([d.numFrames, d.getFrame(1).width], [2, 2]);
        expect(_pix(d), main1);
        expect(_pix(d.getFrame(1)), main2);
      }
    });
  });
  group('TIFF 安全ガード', () {
    Uint8List simpleTiff({
      List<_Tag> tags = const [],
      List<Uint8List>? blocks,
      bool pixels = true,
      bool circular = false,
    }) => _tiff(true, [
      _Page(1, 1, blocks ?? [_rgb(1, 1)], tags: tags, pixels: pixels),
    ], circular: circular);
    void patchOffsets(Uint8List bytes, List<int> values) {
      final e = _parse(bytes).ifds.first[0x0111]!;
      final at = e.v ?? e.o + 8;
      for (var i = 0; i < values.length; i++) {
        _w32(bytes, at + i * 4, values[i], true);
      }
    }

    test('BigTIFF / CR2 / DNG / SubIFDs / Compression=6・7 / JPEGInterchange・JPEGTables は失敗する', () {
      _fail(_hex('49 49 2B 00 08 00 00 00 00 00 00 00 00 00 00 00'));
      _fail(_hex('4D 4D 00 2B 00 00 00 00 00 00 00 00 00 00 00 00'));
      final cr2 = simpleTiff();
      cr2.setRange(8, 12, const [0x43, 0x52, 0x02, 0x00]);
      _fail(cr2);
      _fail(
        simpleTiff(
          tags: [
            _bytes(0xC612, 1, [1, 4, 0, 0]),
          ],
        ),
      );
      _fail(
        simpleTiff(
          tags: [
            _long(0x014A, [0], true),
          ],
        ),
      );
      _fail(
        simpleTiff(
          tags: [
            _short(0x0103, [6], true),
          ],
        ),
      );
      _fail(
        simpleTiff(
          tags: [
            _short(0x0103, [7], true),
          ],
        ),
      );
      _fail(
        simpleTiff(
          tags: [
            _long(0x0201, [0], true),
          ],
        ),
      );
      _fail(
        simpleTiff(
          tags: [
            _bytes(0x015B, 7, [0xFF, 0xD8, 0xFF, 0xD9]),
          ],
        ),
      );
    });
    test('画素オフセット欠落・境界外・重複・部分重複・メタデータ重複は失敗する', () {
      _fail(simpleTiff(pixels: false));
      final oob = simpleTiff();
      patchOffsets(oob, [0x7FFFFFFF]);
      _fail(oob);
      final dup = simpleTiff(blocks: [Uint8List(6), Uint8List(6)]);
      final os = _vals(_parse(dup).ifds.first[0x0111]!, true);
      patchOffsets(dup, [os[0], os[0]]);
      _fail(dup);
      final overlap = simpleTiff(blocks: [Uint8List(6), Uint8List(6)]);
      final oo = _vals(_parse(overlap).ifds.first[0x0111]!, true);
      patchOffsets(overlap, [oo[0], oo[1] - 3]);
      _fail(overlap);
      final meta = simpleTiff();
      patchOffsets(meta, [8]);
      _fail(meta);
      final ext = simpleTiff(tags: [_ascii(0x0131, 'SecretSoftwareValue')]);
      patchOffsets(ext, [_parse(ext).ifds.first[0x0131]!.v!]);
      _fail(ext);
      _fail(simpleTiff(circular: true));
    });
    test('部分的に重複する外部タグ値範囲は failed=true', () {
      final tags = [
        _bytes(0x010D, 7, ascii.encode('ABCDEFGHIJK'), 'ov'),
        _bytes(0x0131, 7, ascii.encode('1234567'), 'ov', 4),
      ];
      _fail(simpleTiff(tags: tags));
    });
    test('異常なエントリ数・破損 TIFF は failed=true', () {
      const bad =
          '49 49 2A 00 08 00 00 00 FF FF 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00';
      _fail(_hex(bad));
      _fail(_hex('49 49 2A 00'));
      _fail(_hex('49 49 2A 00 FF FF FF FF 00 00 00 00'));
      _fail(_hex('4D 4D 00 2A 00 00 00 10 00 01'));
    });
  });
}
