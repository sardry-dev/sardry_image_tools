import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sardry_image_tools/sardry_image_tools.dart';

Uint8List _fixture(String name) =>
    File('test/fixtures/$name').readAsBytesSync();
Uint8List _svg(String source) => Uint8List.fromList(utf8.encode(source));
Uint8List _svgUtf16(String source, {required bool bigEndian, bool bom = true}) {
  return Uint8List.fromList([
    if (bom) ...(bigEndian ? const [0xFE, 0xFF] : const [0xFF, 0xFE]),
    for (final u in source.codeUnits)
      ...(bigEndian
          ? [(u >> 8) & 0xFF, u & 0xFF]
          : [u & 0xFF, (u >> 8) & 0xFF]),
  ]);
}

Uint8List _svgUtf32(String source, {required bool bigEndian, bool bom = true}) {
  return Uint8List.fromList([
    if (bom)
      ...(bigEndian
          ? const [0x00, 0x00, 0xFE, 0xFF]
          : const [0xFF, 0xFE, 0x00, 0x00]),
    for (final u in source.codeUnits)
      ...(bigEndian
          ? [0x00, 0x00, (u >> 8) & 0xFF, u & 0xFF]
          : [u & 0xFF, (u >> 8) & 0xFF, 0x00, 0x00]),
  ]);
}

SanitizeResult _strip(Uint8List input) =>
    stripImageMetadataKeepingOrientationWithResult(input);
String _okSvg(String source) {
  final result = _strip(_svg(source));
  expect(result.failed, isFalse);
  return utf8.decode(result.bytes);
}

void _failSvg(String source) => _expectFailed(_svg(source));

void _expectFailed(Uint8List input, {String? reason}) {
  final result = _strip(input);
  expect(result.failed, isTrue, reason: reason);
  expect(result.bytes, input, reason: reason);
}

void _expectNoTokens(String output, String tokens) {
  for (final token in tokens.split('|')) {
    expect(output, isNot(contains(token)));
  }
}

void _expectContains(String output, String tokens) {
  for (final token in tokens.split('|')) {
    expect(output, contains(token));
  }
}

void main() {
  group('SVG メタデータ除去', () {
    test('metadata/RDF/コメント/namedview/title/desc/属性を除去し描画を保持する', () {
      final output = _okSvg(
        '<?xml version="1.0" encoding="UTF-8"?><svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" xmlns:inkscape="http://www.inkscape.org/namespaces/inkscape" xmlns:sodipodi="http://sodipodi.sourceforge.net/DTD/sodipodi-0.dtd" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:cc="http://creativecommons.org/ns#" xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#" xmlns:xmp="http://ns.adobe.com/xap/1.0/" inkscape:version="1.2.3" sodipodi:docname="secret-file-name.svg" width="10" height="10" viewBox="0 0 10 10">'
        '<!-- secret comment --><title>Secret Title</title><desc>Secret Description</desc><metadata><rdf:RDF><rdf:Description>Secret XMP</rdf:Description></rdf:RDF><x:xmpmeta xmlns:x="adobe:ns:meta/">Secret XMP2</x:xmpmeta></metadata><svg:metadata>Secret metadata prefix</svg:metadata>'
        '<sodipodi:namedview pagecolor="#ffffff" inkscape:zoom="1"/><i:pgf xmlns:i="http://ns.adobe.com/AdobeIllustrator/10.0/">Secret PGF</i:pgf><i:pgfRef xmlns:i="http://ns.adobe.com/AdobeIllustrator/10.0/">Secret PGF Ref</i:pgfRef><g id="layer1" inkscape:label="Secret Label" sodipodi:nodetypes="cc"><rect x="1" y="1" width="8" height="8" fill="#ff0000"/></g></svg>',
      );
      _expectNoTokens(
        output,
        'secret comment|Secret Title|Secret Description|Secret XMP|Secret XMP2|Secret metadata prefix|Secret PGF|Secret PGF Ref|Secret Label|secret-file-name.svg|<metadata|rdf:RDF|namedview|i:pgf|<title|<desc|inkscape:|sodipodi:|xmlns:inkscape|xmlns:sodipodi|xmlns:dc|xmlns:cc|xmlns:rdf|xmlns:xmp',
      );
      _expectContains(
        output,
        '<svg|width="10"|height="10"|viewBox="0 0 10 10"|id="layer1"|fill="#ff0000"',
      );
    });
    test('任意プレフィックスの名前空間 URI を解決し未解決プレフィックスを残さない', () {
      final output = _okSvg(
        '<svg xmlns="http://www.w3.org/2000/svg" xmlns:xl="http://www.w3.org/1999/xlink" xmlns:ink="http://www.inkscape.org/namespaces/inkscape" xmlns:sod="http://sodipodi.sourceforge.net/DTD/sodipodi-0.dtd" xmlns:meta="adobe:ns:meta/" xmlns:ai="http://ns.adobe.com/AdobeIllustrator/10.0/" xmlns:rdf2="http://www.w3.org/1999/02/22-rdf-syntax-ns#" xmlns:dc2="http://purl.org/dc/elements/1.1/" xmlns:cc2="http://creativecommons.org/ns#" xmlns:xmp2="http://ns.adobe.com/xap/1.0/" ink:label="Secret Ink Attr">'
        '<g id="keep" sod:role="Secret Sod Attr" ai:private="Secret AI Attr"><rect width="3" height="4" fill="blue" xl:href="#keep"/></g><sod:namedview>Secret Namedview</sod:namedview><meta:xmpmeta>Secret Xmpmeta</meta:xmpmeta><ai:pgf>Secret AI PGF</ai:pgf><rdf2:RDF>Secret RDF</rdf2:RDF><dc2:creator>Secret DC</dc2:creator><cc2:License>Secret CC</cc2:License><xmp2:note>Secret XMP</xmp2:note></svg>',
      );
      _expectNoTokens(
        output,
        'Secret Ink Attr|Secret Sod Attr|Secret AI Attr|Secret Namedview|Secret Xmpmeta|Secret AI PGF|Secret RDF|Secret DC|Secret CC|Secret XMP|xmlns:ink|xmlns:sod|xmlns:meta|xmlns:ai|xmlns:rdf2|xmlns:dc2|xmlns:cc2|xmlns:xmp2',
      );
      _expectContains(
        output,
        'xmlns:xl="http://www.w3.org/1999/xlink"|id="keep"|fill="blue"|xl:href="#keep"',
      );
      for (final prefix in 'inkscape sodipodi dc cc rdf xmp'.split(' ')) {
        final prefixed = _okSvg(
          '<svg xmlns="http://www.w3.org/2000/svg" xmlns:$prefix="http://example.com/$prefix" xmlns:custom="http://example.com/custom"><$prefix:foo>Secret</$prefix:foo><rect width="1" height="1" custom:bar="keep"/></svg>',
        );
        _expectNoTokens(prefixed, '$prefix:|xmlns:$prefix|Secret');
        _expectContains(
          prefixed,
          'xmlns:custom="http://example.com/custom"|custom:bar="keep"',
        );
      }
    });
    test('前後空白付き名前空間 URI でもメタデータと XLink を正しく処理する', () {
      final metadataOutput = _okSvg(
        '<svg xmlns="http://www.w3.org/2000/svg" xmlns:ink=" http://www.inkscape.org/namespaces/inkscape " ink:label="Secret Ink Attr" id="keep">'
        '<ink:foo>Secret Ink Element</ink:foo><rect width="1" height="1" fill="blue"/></svg>',
      );
      _expectNoTokens(
        metadataOutput,
        'Secret Ink Attr|Secret Ink Element|xmlns:ink|ink:|<ink:foo',
      );
      _expectContains(
        metadataOutput,
        'id="keep"|width="1"|height="1"|fill="blue"',
      );
      final jpeg = _fixture('sample_exif_gps_orient6.jpg');
      final expectedJpeg = stripImageMetadataKeepingOrientation(jpeg);
      const inner =
          '<svg xmlns="http://www.w3.org/2000/svg"><metadata>Secret XLink Svg</metadata><rect width="2" height="2"/></svg>';
      final xlinkOutput = _okSvg(
        '<svg xmlns="http://www.w3.org/2000/svg" xmlns:xl=" http://www.w3.org/1999/xlink ">'
        '<image id="jpg" xl:href="data:image/jpeg;base64,${base64.encode(jpeg)}"/>'
        '<image id="svg" xl:href="data:image/svg+xml;base64,${base64.encode(_svg(inner))}"/></svg>',
      );
      expect(xlinkOutput, isNot(contains('Secret XLink Svg')));
      final matches = RegExp(
        r'data:image/(jpeg|svg\+xml);base64,([A-Za-z0-9+/=]+)',
      ).allMatches(xlinkOutput).toList();
      expect(matches, hasLength(2));
      expect(base64.decode(matches[0].group(2)!), expectedJpeg);
      final decodedSvg = utf8.decode(base64.decode(matches[1].group(2)!));
      _expectContains(decodedSvg, 'width="2"');
      expect(decodedSvg, isNot(contains('Secret XLink Svg')));
      expect(
        latin1.decode(base64.decode(matches[0].group(2)!), allowInvalid: true),
        isNot(contains('SardryCam')),
      );
    });
    test('href と任意 xlink 名前空間の埋め込み JPEG/PNG を再帰的に除去する', () {
      final jpeg = _fixture('sample_exif_gps_orient6.jpg');
      final png = _fixture('sample_exif_orient3.png');
      final expectedJpeg = stripImageMetadataKeepingOrientation(jpeg);
      final expectedPng = stripImageMetadataKeepingOrientation(png);
      final output = _okSvg(
        '<svg xmlns="http://www.w3.org/2000/svg" xmlns:xl="http://www.w3.org/1999/xlink"><image id="jpg" href="data:image/jpeg;base64,${base64.encode(jpeg)}"/><image id="png" xl:href=" data:image/png;base64,${base64.encode(png)}"/></svg>',
      );
      _expectContains(
        output,
        'id="jpg"|id="png"|xmlns:xl="http://www.w3.org/1999/xlink"',
      );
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
    });
    test('Base64 Data URI のパラメータ・大文字・パーセント・base64url を処理する', () {
      final embedded = _svg(
        '<svg xmlns="http://www.w3.org/2000/svg"><metadata>Secret Embedded</metadata><rect width="2" height="2"/></svg>',
      );
      final encoded = base64.encode(embedded);
      final withWhitespace = encoded.replaceAllMapped(
        RegExp(r'.{8}'),
        (match) => '${match[0]}\n',
      );
      final percent = withWhitespace
          .replaceAll('+', '%2B')
          .replaceAll('/', '%2F')
          .replaceAll('=', '%3D')
          .replaceAll('\n', '%0A');
      final percentSpaces = percent.replaceAll('%0A', '%20');
      final base64UrlUnpadded = base64Url.encode(embedded).replaceAll('=', '');
      final payloads = [
        'data:image/svg+xml;charset=utf-8;base64,$encoded',
        'DATA:IMAGE/SVG+XML;BASE64,$encoded',
        'data:image/svg+xml;base64, $percent ',
        'data:image/svg+xml;base64,$percentSpaces',
        'data:image/svg+xml;base64,$base64UrlUnpadded',
      ];
      for (final payload in payloads) {
        final output = _okSvg(
          '<svg xmlns="http://www.w3.org/2000/svg"><image href="$payload"/></svg>',
        );
        expect(output, isNot(contains('Secret Embedded')));
        final match = RegExp(r'data:image/svg\+xml;base64,([A-Za-z0-9+/=]+)')
            .firstMatch(output);
        expect(match, isNotNull);
        final decoded = utf8.decode(base64.decode(match!.group(1)!));
        _expectContains(decoded, 'width="2"');
        expect(decoded, isNot(contains('Secret Embedded')));
      }
      for (final payload in [
        'data:image/svg+xml;base64,%ZZ',
        'data:image/svg+xml;base64,abc%2',
        'data:image/svg+xml;base64,@@@',
      ]) {
        _failSvg(
          '<svg xmlns="http://www.w3.org/2000/svg"><image href="$payload"/></svg>',
        );
      }
    });
    test('非 Base64・エンティティ表現の Data URI を再帰除去し通常 URL と GIF を保持する', () {
      const inner =
          '<svg xmlns="http://www.w3.org/2000/svg"><metadata>Secret Inline</metadata><circle r="3"/></svg>';
      final percentOutput = _okSvg(
        '<svg xmlns="http://www.w3.org/2000/svg"><image href="data:image/svg+xml;charset=utf-8,${Uri.encodeComponent(inner)}"/></svg>',
      );
      final entityPayload = inner
          .replaceAll('&', '&amp;')
          .replaceAll('<', '&lt;')
          .replaceAll('>', '&gt;')
          .replaceAll('"', '&quot;');
      final entityOutput = _okSvg(
        '<svg xmlns="http://www.w3.org/2000/svg"><image href="data:image/svg+xml,$entityPayload"/><image href="&#100;ata:image/svg+xml;base64,${base64.encode(_svg(inner))}"/><image href="&#x64;ata:image/svg+xml;base64,${base64.encode(_svg(inner))}"/><image href="a.png?x=1&amp;y=2"/></svg>',
      );
      for (final output in [percentOutput, entityOutput]) {
        expect(output, isNot(contains('Secret Inline')));
        final matches = RegExp(r'data:image/svg\+xml;base64,([A-Za-z0-9+/=]+)')
            .allMatches(output)
            .toList();
        expect(matches, isNotEmpty);
        for (final match in matches) {
          final decoded = utf8.decode(base64.decode(match.group(1)!));
          _expectContains(decoded, 'circle');
          expect(decoded, isNot(contains('Secret Inline')));
        }
      }
      _expectContains(entityOutput, 'href="a.png?x=1&amp;y=2"');
      final gif = Uint8List.fromList(ascii.encode('GIF89a....'));
      final gifOutput = _okSvg(
        '<svg xmlns="http://www.w3.org/2000/svg"><image href="data:image/gif;base64,${base64.encode(gif)}"/><image href="data:image/gif,GIF89a%00"/></svg>',
      );
      _expectContains(
        gifOutput,
        '${base64.encode(gif)}|href="data:image/gif,GIF89a%00"',
      );
    });
    test('空白入りの不正な MIME subtype の Data URI は supported 扱いしない', () {
      final jpeg = _fixture('sample_exif_gps_orient6.jpg');
      final encoded = base64.encode(jpeg);
      for (final subtype in ['jpeg jpg', 'jpg png']) {
        final payload = 'data:image/$subtype;base64,$encoded';
        final output = _okSvg(
          '<svg xmlns="http://www.w3.org/2000/svg"><image id="keep" href="$payload"/></svg>',
        );
        _expectContains(output, 'id="keep"|href="$payload"');
      }
    });
    test('破損 Base64・破損埋め込み画像は失敗する', () {
      _failSvg(
        '<svg xmlns="http://www.w3.org/2000/svg"><image href="data:image/gif;base64,@@@"/></svg>',
      );
      final brokenJpeg = Uint8List.sublistView(
        _fixture('sample_exif_gps_orient6.jpg'),
        0,
        3,
      );
      for (final payload in [
        'data:image/png;base64,${base64.encode(utf8.encode('not png'))}',
        'data:image/png,not-a-png',
        'data:image/jpeg;base64,${base64.encode(brokenJpeg)}',
      ]) {
        _failSvg(
          '<svg xmlns="http://www.w3.org/2000/svg"><image href="$payload"/></svg>',
        );
      }
    });
    test('BOM / XML 宣言 / DOCTYPE / CDATA を扱える', () {
      final output = _okSvg(
        '\uFEFF<?xml version="1.0" encoding="UTF-8"?>\n<!DOCTYPE svg PUBLIC "-//W3C//DTD SVG 1.1//EN" "http://www.w3.org/Graphics/SVG/1.1/DTD/svg11.dtd" [\n<!ENTITY foo "bar">\n]>\n<!-- remove me --><svg xmlns="http://www.w3.org/2000/svg"><style><![CDATA[.a { fill: red; } <metadata>not real</metadata>]]></style><rect width="5" height="5"/></svg>',
      );
      _expectContains(
        output,
        '<?xml version="1.0" encoding="UTF-8"?>|<!DOCTYPE svg|<![CDATA[.a { fill: red; } <metadata>not real</metadata>]]>|<rect width="5" height="5"/>',
      );
      expect(output, isNot(contains('remove me')));
      final subsetOutput = _okSvg(
        '<?xml version="1.0"?><!DOCTYPE svg [\n<!-- comment with ] and > and "quote" -->\n<?pi with ] and > and \'quote\' ?>\n<!ENTITY foo "bar]baz">\n]>\n<svg xmlns="http://www.w3.org/2000/svg"><metadata>Secret Doctype</metadata><rect width="1" height="1"/></svg>',
      );
      _expectNoTokens(subsetOutput, 'Secret Doctype');
      _expectContains(
        subsetOutput,
        '<!DOCTYPE svg|<rect width="1" height="1"/>',
      );
    });
    test('非 UTF-8 宣言や UTF-16/UTF-32 の SVG は失敗し元バイトを返す', () {
      for (final encoding in ['ISO-8859-1', 'UTF-16']) {
        _expectFailed(
          _svg(
            '<?xml version="1.0" encoding="$encoding"?><svg xmlns="http://www.w3.org/2000/svg"><metadata>Secret Non UTF8</metadata></svg>',
          ),
          reason: encoding,
        );
      }
      final lowercase = _okSvg(
        "<?xml version='1.0' encoding = 'utf-8'?><svg xmlns=\"http://www.w3.org/2000/svg\"><rect width=\"1\" height=\"1\"/></svg>",
      );
      _expectContains(lowercase, 'width="1"');
      final utf16Source =
          '<?xml version="1.0" encoding="UTF-16"?><svg xmlns="http://www.w3.org/2000/svg"><metadata>Secret UTF16</metadata></svg>';
      for (final input in [
        _svgUtf16(utf16Source, bigEndian: false),
        _svgUtf16(utf16Source, bigEndian: true),
        _svgUtf16(utf16Source, bigEndian: false, bom: false),
        _svgUtf16(utf16Source, bigEndian: true, bom: false),
      ]) {
        _expectFailed(input);
      }
      _expectFailed(
        Uint8List.fromList([
          0xFF,
          0xFE,
          0,
          0,
          for (final unit in utf16Source.codeUnits) ...[
            unit & 0xFF,
            (unit >> 8) & 0xFF,
            0,
            0,
          ],
        ]),
      );
      final utf32Source =
          '<?xml version="1.0" encoding="UTF-32"?><svg xmlns="http://www.w3.org/2000/svg"><metadata>Secret UTF32</metadata></svg>';
      for (final input in [
        _svgUtf32(utf32Source, bigEndian: false),
        _svgUtf32(utf32Source, bigEndian: true),
        _svgUtf32(utf32Source, bigEndian: false, bom: false),
        _svgUtf32(utf32Source, bigEndian: true, bom: false),
      ]) {
        _expectFailed(input);
      }
      final nonSvgUtf16 = _svgUtf16(
        '<html><body>not svg</body></html>',
        bigEndian: false,
      );
      final nonSvgResult = _strip(nonSvgUtf16);
      expect(nonSvgResult.failed, isFalse);
      expect(nonSvgResult.bytes, nonSvgUtf16);
    });
    test('XML 宣言の未クォート属性や = 省略を拒否する', () {
      for (final declaration in [
        '<?xml version="1.0" encoding=ISO-8859-1?>',
        '<?xml version="1.0" encoding="ISO-8859-1" standalone=yes?>',
        '<?xml version="1.0" encoding="UTF-8" standalone=yes?>',
        '<?xml version=1.0?>',
      ]) {
        _expectFailed(
          _svg(
            '$declaration<svg xmlns="http://www.w3.org/2000/svg"><metadata>Secret Invalid Decl</metadata></svg>',
          ),
          reason: declaration,
        );
      }
      for (final declaration in [
        '<?xml version="1.0" encoding="UTF-8"?>',
        "<?xml version='1.0' encoding = 'utf-8'?>",
      ]) {
        final output = _okSvg(
          '$declaration<svg xmlns="http://www.w3.org/2000/svg"><rect width="1" height="1"/></svg>',
        );
        _expectContains(output, 'width="1"');
      }
    });
    test('ルート要素前の非空白テキストや CDATA を SVG と誤判定しない', () {
      for (final source in [
        'junk<svg xmlns="http://www.w3.org/2000/svg"><metadata>Secret</metadata></svg>',
        '<!--comment-->junk<svg xmlns="http://www.w3.org/2000/svg"><metadata>Secret</metadata></svg>',
        '<![CDATA[x]]><svg xmlns="http://www.w3.org/2000/svg"><metadata>Secret</metadata></svg>',
      ]) {
        final input = _svg(source);
        final result = _strip(input);
        expect(result.failed, isFalse, reason: source);
        expect(result.bytes, input, reason: source);
      }
      final whitespaceOutput = _okSvg(
        ' \n\t<svg xmlns="http://www.w3.org/2000/svg"><metadata>Secret</metadata><rect width="1" height="1"/></svg>',
      );
      _expectNoTokens(whitespaceOutput, 'Secret|<metadata');
      _expectContains(whitespaceOutput, 'width="1"');
    });
    test('HTML・一般 XML・NUL 入りバイナリを誤判定しない', () {
      for (final input in <Uint8List>[
        _svg('<!DOCTYPE html><html><body><svg></svg></body></html>'),
        _svg('<?xml version="1.0"?><root><svg/></root>'),
        _svg('<html><svg/></html>'),
        _svg('<svgfoo></svgfoo>'),
        _svg('<svg:metadata/>'),
        _svg('plain text'),
        _svg(
          '<!DOCTYPEfoo><svg xmlns="http://www.w3.org/2000/svg"><metadata>Secret Invalid Doctype</metadata></svg>',
        ),
        Uint8List.fromList([
          ...utf8.encode('<svg>'),
          0,
          ...utf8.encode('</svg>'),
        ]),
      ]) {
        final result = _strip(input);
        expect(result.failed, isFalse);
        expect(result.bytes, input);
      }
    });
    test('不正 XML・破損埋め込み・深度超過の埋め込み画像は失敗する', () {
      final brokenJpeg = Uint8List.sublistView(
        _fixture('sample_exif_gps_orient6.jpg'),
        0,
        3,
      );
      for (final source in [
        '<svg><g></svg>',
        '<svg><rect width="1">',
        '<svg><!-- secret </svg>',
        '<svg><![CDATA[secret</svg>',
        '<svg><?pi secret</svg>',
        '<svg><rect width="10/></svg>',
        '<svg><rect data-x="a<b"/></svg>',
        '<svg foo></svg>',
        '<svg foo bar="1"></svg>',
        '<svg><image href="data:image/jpeg;base64,@@@"/></svg>',
        '<svg><image href="data:image/jpeg;base64,${base64.encode(brokenJpeg)}"/></svg>',
      ]) {
        _failSvg(source);
      }
      _expectFailed(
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
      );
      var nested = _svg(
        '<svg xmlns="http://www.w3.org/2000/svg"><rect width="1" height="1"/></svg>',
      );
      for (var i = 0; i < 5; i++) {
        nested = _svg(
          '<svg xmlns="http://www.w3.org/2000/svg"><image href="data:image/svg+xml;base64,${base64.encode(nested)}"/></svg>',
        );
      }
      _expectFailed(nested);
    });
    test('属性値の > と &amp; を保持し大量の & も線形時間で処理する', () {
      final output = _okSvg(
        '<svg xmlns="http://www.w3.org/2000/svg"><a href="a.png?x=1&amp;y=2" data-note="1 > 0">ok</a></svg>',
      );
      _expectContains(output, 'href="a.png?x=1&amp;y=2"|data-note="1 > 0"');
      final payload = '${'&' * 20000};';
      final huge = _okSvg(
        '<svg xmlns="http://www.w3.org/2000/svg"><image href="$payload"/></svg>',
      );
      _expectContains(huge, 'href="${'&amp;' * 20000};"');
    });
    test('要素ネスト深度の上限超過は失敗し空の SVG は成功する', () {
      _failSvg(
        '<svg xmlns="http://www.w3.org/2000/svg">${'<g>' * 1024}${'</g>' * 1024}</svg>',
      );
      final allowed = _okSvg(
        '<svg xmlns="http://www.w3.org/2000/svg">${'<g>' * 1023}${'</g>' * 1023}</svg>',
      );
      _expectContains(allowed, '<g>');
      for (final empty in [
        '<svg/>',
        '<svg></svg>',
        '<svg xmlns="http://www.w3.org/2000/svg"/>',
        '<svg xmlns="http://www.w3.org/2000/svg"></svg>',
      ]) {
        final input = _svg(empty);
        final result = _strip(input);
        expect(result.failed, isFalse, reason: empty);
        expect(result.bytes, input, reason: empty);
      }
    });
  });
}
