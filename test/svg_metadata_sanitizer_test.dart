import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sardry_image_tools/sardry_image_tools.dart';
import 'package:xml/xml.dart';

Uint8List _fixture(String name) =>
    File('test/fixtures/$name').readAsBytesSync();
Uint8List _svg(String source) => Uint8List.fromList(utf8.encode(source));
Uint8List _utfBom(String s, List<int> bom, int width, bool be) =>
    Uint8List.fromList([
      ...bom,
      for (final u in s.codeUnits)
        for (var j = 0; j < width; j++)
          (u >> (8 * (be ? width - 1 - j : j))) & 0xFF,
    ]);

SanitizeResult _strip(Uint8List input) =>
    stripImageMetadataKeepingOrientationWithResult(input);
String _okSvg(String source) {
  final result = _strip(_svg(source));
  expect(result.failed, isFalse);
  return utf8.decode(result.bytes);
}

void _expectFailed(Uint8List input) {
  final result = _strip(input);
  expect(result.failed, isTrue);
  expect(result.bytes, input);
}

void _failSvg(String source) => _expectFailed(_svg(source));
void _expectNoTokens(String output, String tokens) =>
    _expectTokens(output, tokens, false);
void _expectContains(String output, String tokens) =>
    _expectTokens(output, tokens, true);
void _expectTokens(String output, String tokens, bool present) {
  for (final t in tokens.split('|')) {
    expect(output, present ? contains(t) : isNot(contains(t)));
  }
}

void main() {
  group('SVG メタデータ除去', () {
    test('metadata/RDF/コメント/namedview/title/desc/属性を除去し描画を保持する', () {
      final output = _okSvg(
        '<?xml version="1.0" encoding="UTF-8"?><svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" xmlns:inkscape="http://www.inkscape.org/namespaces/inkscape" xmlns:sodipodi="http://sodipodi.sourceforge.net/DTD/sodipodi-0.dtd" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:cc="http://creativecommons.org/ns#" xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#" xmlns:xmp="http://ns.adobe.com/xap/1.0/" inkscape:version="1.2.3" sodipodi:docname="secret-file-name.svg" width="10" height="10" viewBox="0 0 10 10">'
        '<!-- secret comment --><title>Secret Title</title><desc>Secret Description</desc><metadata><rdf:RDF><rdf:Description>Secret XMP</rdf:Description></rdf:RDF><x:xmpmeta xmlns:x="adobe:ns:meta/">Secret XMP2</x:xmpmeta></metadata><svg:metadata>Secret metadata prefix</svg:metadata>'
        '<sodipodi:namedview pagecolor="#ffffff" inkscape:zoom="1"/><i:pgf xmlns:i="http://ns.adobe.com/AdobeIllustrator/10.0/">Secret PGF</i:pgf><i:pgfRef xmlns:i="http://ns.adobe.com/AdobeIllustrator/10.0/">Secret PGF Ref</i:pgfRef><g id="layer1" inkscape:label="Secret Label" sodipodi:nodetypes="cc" data-note="1 > 0" data-url="a.png?x=1&amp;y=2"><rect x="1" y="1" width="8" height="8" fill="#ff0000"/></g></svg>',
      );
      _expectNoTokens(
        output,
        'secret comment|Secret Title|Secret Description|Secret XMP|Secret XMP2|Secret metadata prefix|Secret PGF|Secret PGF Ref|Secret Label|secret-file-name.svg|<metadata|rdf:RDF|namedview|i:pgf|<title|<desc|inkscape:|sodipodi:|xmlns:inkscape|xmlns:sodipodi|xmlns:dc|xmlns:cc|xmlns:rdf|xmlns:xmp',
      );
      _expectContains(
        output,
        '<svg|width="10"|height="10"|viewBox="0 0 10 10"|id="layer1"|fill="#ff0000"|data-note="1 > 0"|data-url="a.png?x=1&amp;y=2"',
      );
    });
    test('任意プレフィックスの名前空間 URI を解決し未解決プレフィックスを残さない', () {
      final output = _okSvg(
        '<svg xmlns="http://www.w3.org/2000/svg" xmlns:xl="http://www.w3.org/1999/xlink" xmlns:ink=" http://www.inkscape.org/namespaces/inkscape " xmlns:sod="http://sodipodi.sourceforge.net/DTD/sodipodi-0.dtd" xmlns:meta="adobe:ns:meta/" xmlns:ai="http://ns.adobe.com/AdobeIllustrator/10.0/" xmlns:rdf2="http://www.w3.org/1999/02/22-rdf-syntax-ns#" xmlns:dc2="http://purl.org/dc/elements/1.1/" xmlns:cc2="http://creativecommons.org/ns#" xmlns:xmp2="http://ns.adobe.com/xap/1.0/" ink:label="Secret Ink Attr">'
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
      for (final p in 'inkscape sodipodi dc cc rdf xmp'.split(' ')) {
        final out = _okSvg(
          '<svg xmlns="http://www.w3.org/2000/svg" xmlns:$p="http://example.com/$p"><$p:x>Secret</$p:x><rect width="1" height="1"/></svg>',
        );
        _expectNoTokens(out, '$p:|Secret');
        _expectContains(out, '<rect width="1" height="1"/>');
      }
    });
    test('href/xlink の JPEG/PNG/SVG を再帰除去し Data URI 表現を処理する', () {
      final jpeg = _fixture('sample_exif_gps_orient6.jpg');
      final png = _fixture('sample_exif_orient3.png');
      final inner = _svg(
        '<svg xmlns="http://www.w3.org/2000/svg"><metadata>Secret Embedded</metadata><rect width="2" height="2"/></svg>',
      );
      final encoded = base64.encode(inner);
      final percent = encoded
          .replaceAllMapped(RegExp(r'.{8}'), (m) => '${m[0]}\n')
          .replaceAll('+', '%2B')
          .replaceAll('/', '%2F')
          .replaceAll('=', '%3D')
          .replaceAll('\n', '%0A');
      final payloads = [
        'data:image/svg+xml;charset=utf-8;base64,$encoded',
        'DATA:IMAGE/SVG+XML;BASE64,$encoded',
        'data:image/svg+xml;base64, $percent ',
        'data:image/svg+xml;base64,${percent.replaceAll('%0A', '%20')}',
        'data:image/svg+xml;base64,${base64Url.encode(inner).replaceAll('=', '')}',
      ];
      for (final payload in payloads) {
        final out = _okSvg(
          '<svg xmlns="http://www.w3.org/2000/svg"><image href="$payload"/></svg>',
        );
        final m = RegExp(r'data:image/svg\+xml;base64,([A-Za-z0-9+/=]+)')
            .firstMatch(out)!;
        final decoded = utf8.decode(base64.decode(m.group(1)!));
        _expectContains(decoded, 'width="2"');
        expect(decoded, isNot(contains('Secret Embedded')));
      }
      final out = _okSvg(
        '<svg xmlns="http://www.w3.org/2000/svg" xmlns:xl=" http://www.w3.org/1999/xlink "><image id="jpg" href="data:image/jpeg;base64,${base64.encode(jpeg)}"/><image id="png" xl:href=" data:image/png;base64,${base64.encode(png)}"/></svg>',
      );
      final matches = RegExp(r'data:image/(jpeg|png);base64,([A-Za-z0-9+/=]+)')
          .allMatches(out)
          .toList();
      expect(matches, hasLength(2));
      expect(base64.decode(matches[0].group(2)!), _strip(jpeg).bytes);
      expect(base64.decode(matches[1].group(2)!), _strip(png).bytes);
      expect(
        latin1.decode(base64.decode(matches[0].group(2)!), allowInvalid: true),
        isNot(contains('SardryCam')),
      );
    });
    test('非 Base64・エンティティ表現の Data URI を再帰除去し通常 URL と GIF を保持する', () {
      const inner =
          '<svg xmlns="http://www.w3.org/2000/svg"><metadata>Secret Inline</metadata><circle r="3"/></svg>';
      final entity = inner
          .replaceAll('&', '&amp;')
          .replaceAll('<', '&lt;')
          .replaceAll('>', '&gt;')
          .replaceAll('"', '&quot;');
      final out = _okSvg(
        '<svg xmlns="http://www.w3.org/2000/svg"><image href="data:image/svg+xml;charset=utf-8,${Uri.encodeComponent(inner)}"/><image href="data:image/svg+xml,$entity"/><image href="&#100;ata:image/svg+xml;base64,${base64.encode(_svg(inner))}"/><image href="&#x64;ata:image/svg+xml;base64,${base64.encode(_svg(inner))}"/><image href="a.png?x=1&amp;y=2"/></svg>',
      );
      expect(out, isNot(contains('Secret Inline')));
      final matches = RegExp(r'data:image/svg\+xml;base64,([A-Za-z0-9+/=]+)')
          .allMatches(out)
          .toList();
      expect(matches, hasLength(4));
      for (final m in matches) {
        final decoded = utf8.decode(base64.decode(m.group(1)!));
        _expectContains(decoded, 'circle');
        expect(decoded, isNot(contains('Secret Inline')));
      }
      _expectContains(out, 'href="a.png?x=1&amp;y=2"');
      final gif = Uint8List.fromList(ascii.encode('GIF89a....'));
      final gifOut = _okSvg(
        '<svg xmlns="http://www.w3.org/2000/svg"><image href="data:image/gif;base64,${base64.encode(gif)}"/><image href="data:image/gif,GIF89a%00"/></svg>',
      );
      _expectContains(
        gifOut,
        '${base64.encode(gif)}|href="data:image/gif,GIF89a%00"',
      );
    });
    test('破損 Base64・破損埋め込み画像は失敗する', () {
      final broken = Uint8List.sublistView(
        _fixture('sample_exif_gps_orient6.jpg'),
        0,
        3,
      );
      for (final payload in [
        'data:image/gif;base64,@@@',
        'data:image/svg+xml;base64,%ZZ',
        'data:image/svg+xml;base64,abc%2',
        'data:image/svg+xml;base64,@@@',
        'data:image/png;base64,${base64.encode(utf8.encode('not png'))}',
        'data:image/png,not-a-png',
        'data:image/jpeg;base64,${base64.encode(broken)}',
      ]) {
        _failSvg(
          '<svg xmlns="http://www.w3.org/2000/svg"><image href="$payload"/></svg>',
        );
      }
    });
    test('BOM / XML 宣言 / DOCTYPE / CDATA を扱える', () {
      final output = _okSvg(
        '\uFEFF<?xml version="1.0" encoding="UTF-8"?>\n<!DOCTYPE svg [\n<!-- comment with ] and > and "quote" -->\n<?pi with ] and > and \'quote\' ?>\n<!ENTITY foo "bar]baz">\n]>\n<!-- remove me --><svg xmlns="http://www.w3.org/2000/svg"><style><![CDATA[.a { fill: red; } <metadata>not real</metadata>]]></style><metadata>Secret Doctype</metadata><rect width="5" height="5"/></svg>',
      );
      _expectContains(
        output,
        '<?xml version="1.0" encoding="UTF-8"?>|<!DOCTYPE svg|<![CDATA[.a { fill: red; } <metadata>not real</metadata>]]>|<rect width="5" height="5"/>',
      );
      _expectNoTokens(output, 'remove me|Secret Doctype');
    });
    test('Illustrator の DOCTYPE 内部実体名前空間を解決して除去し外部実体は解決しない', () {
      final output = _okSvg(
        '<?xml version="1.0" encoding="UTF-8"?>\n'
        '<!DOCTYPE svg PUBLIC "-//W3C//DTD SVG 1.1//EN" "http://www.w3.org/Graphics/SVG/1.1/DTD/svg11.dtd" [\n'
        '  <!ENTITY ns_ai "http://ns.adobe.com/AdobeIllustrator/10.0/">\n'
        '  <!ENTITY ns_sfw "http://ns.adobe.com/SaveForWeb/1.0/">\n'
        '  <!ENTITY ext SYSTEM "file:///etc/passwd">\n'
        ']>\n'
        '<svg xmlns="http://www.w3.org/2000/svg" xmlns:i="&ns_ai;" xmlns:sfw="&ns_sfw;">'
        '<sfw:slices>Secret Slice</sfw:slices>'
        '<i:pgf>Secret PGF</i:pgf>'
        '<g i:extraneous="self"><rect width="4" height="5" fill="green"/></g>'
        '<text>&ext;</text>'
        '</svg>',
      );
      _expectNoTokens(
        output,
        'Secret Slice|Secret PGF|xmlns:i|xmlns:sfw|&amp;ns_ai;|i:extraneous',
      );
      _expectContains(
        output,
        '<g><rect width="4" height="5" fill="green"/></g>',
      );
      final doc = XmlDocument.parse(output);
      expect(doc.rootElement.localName, 'svg');
      expect(doc.findAllElements('text').single.innerText, '&ext;');
    });
    test('style 属性と <style> 要素内の Data URI 画像を再帰除去し破損時は失敗する', () {
      final jpeg = _fixture('sample_exif_gps_orient6.jpg');
      final expectedJpeg = stripImageMetadataKeepingOrientation(jpeg);
      final encoded = base64.encode(jpeg);
      final output = _okSvg(
        '<svg xmlns="http://www.w3.org/2000/svg">'
        '<style>.a { background: url("data:image/jpeg;base64,$encoded"); }</style>'
        '<style><![CDATA[.b { background: url(data:image/jpeg;base64,$encoded); }]]></style>'
        '<rect style="background-image:url(\'data:image/jpeg;base64,$encoded\')" width="2" height="2"/>'
        '</svg>',
      );
      final matches = RegExp(r'data:image/jpeg;base64,([A-Za-z0-9+/=]+)')
          .allMatches(output)
          .toList();
      expect(matches, hasLength(3));
      for (final match in matches) {
        final decoded = base64.decode(match.group(1)!);
        expect(decoded, expectedJpeg);
        expect(
          latin1.decode(decoded, allowInvalid: true),
          isNot(contains('SardryCam')),
        );
      }
      _failSvg(
        '<svg xmlns="http://www.w3.org/2000/svg">'
        '<rect style="background:url(data:image/jpeg;base64,@@@)"/>'
        '</svg>',
      );
      _failSvg(
        '<svg xmlns="http://www.w3.org/2000/svg">'
        '<style>.a { background: url(data:image/jpeg;base64,@@@); }</style>'
        '</svg>',
      );
    });
    test('テキスト実体・非 ASCII・入れ子要素・処理命令を再直列化して XML 再パースできる', () {
      final output = _okSvg(
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<?xml-stylesheet type="text/css" href="a.css"?>'
        '<svg xmlns="http://www.w3.org/2000/svg">'
        '<!-- drop --><metadata>Secret</metadata>'
        '<g id="outer"><g id="inner"><text>Tom &amp; Jerry &lt; 3 日本語</text></g></g>'
        '</svg>',
      );
      _expectNoTokens(output, 'drop|Secret|<metadata');
      _expectContains(
        output,
        '<?xml-stylesheet type="text/css" href="a.css"?>|Tom &amp; Jerry &lt; 3 日本語|</g></g>',
      );
      final doc = XmlDocument.parse(output);
      expect(
        doc.findAllElements('text').single.innerText,
        'Tom & Jerry < 3 日本語',
      );
    });
    test('非 UTF-8 宣言や UTF-16/UTF-32 BOM の SVG は失敗し元バイトを返す', () {
      const body = '<svg><metadata>Secret Non UTF8</metadata></svg>';
      for (final decl in [
        '<?xml version="1.0" encoding="ISO-8859-1"?>',
        '<?xml version="1.0" encoding="UTF-16"?>',
        '<?xml version="1.0" encoding=ISO-8859-1?>',
      ]) {
        _expectFailed(_svg('$decl$body'));
      }
      final lowercase = _okSvg(
        "<?xml version='1.0' encoding = 'utf-8'?><svg xmlns=\"http://www.w3.org/2000/svg\"><rect width=\"1\" height=\"1\"/></svg>",
      );
      _expectContains(lowercase, 'width="1"');
      const utf16 = '<?xml version="1.0" encoding="UTF-16"?>$body';
      const utf32 = '<?xml version="1.0" encoding="UTF-32"?>$body';
      for (final input in [
        _utfBom(utf16, const [0xFF, 0xFE], 2, false),
        _utfBom(utf16, const [0xFE, 0xFF], 2, true),
        _utfBom(utf32, const [0xFF, 0xFE, 0, 0], 4, false),
        _utfBom(utf32, const [0, 0, 0xFE, 0xFF], 4, true),
      ]) {
        _expectFailed(input);
      }
      final nonSvg = _utfBom(
        '<html><body>not svg</body></html>',
        const [0xFF, 0xFE],
        2,
        false,
      );
      final result = _strip(nonSvg);
      expect([result.failed, result.bytes], [false, nonSvg]);
    });
    test('ルート前テキスト・HTML・一般 XML・NUL 入りバイナリを誤判定しない', () {
      for (final input in <Uint8List>[
        _svg('junk<svg><metadata>Secret</metadata></svg>'),
        _svg('<![CDATA[x]]><svg><metadata>Secret</metadata></svg>'),
        _svg('<!DOCTYPE html><html><body><svg></svg></body></html>'),
        _svg('<?xml version="1.0"?><root><svg/></root>'),
        _svg('<svg:metadata/>'),
        _svg('plain text'),
        _svg(
          '<!DOCTYPEfoo><svg><metadata>Secret Invalid Doctype</metadata></svg>',
        ),
        Uint8List.fromList([..._svg('<svg>'), 0, ..._svg('</svg>')]),
      ]) {
        final result = _strip(input);
        expect(result.failed, isFalse);
        expect(result.bytes, input);
      }
      final ws = _okSvg(
        ' \n\t<svg xmlns="http://www.w3.org/2000/svg"><metadata>Secret</metadata><rect width="1" height="1"/></svg>',
      );
      _expectNoTokens(ws, 'Secret|<metadata');
      _expectContains(ws, 'width="1"');
    });
    test('不正 XML・破損埋め込み・深度超過・ネスト深度超過は失敗する', () {
      for (final source in [
        '<svg><g></svg>',
        '<svg><rect width="1">',
        '<svg><!-- secret </svg>',
        '<svg><![CDATA[secret</svg>',
        '<svg><?pi secret</svg>',
        '<svg><rect width="10/></svg>',
        '<svg><image href="data:image/jpeg;base64,@@@"/></svg>',
      ]) {
        _failSvg(source);
      }
      _expectFailed(
        Uint8List.fromList([..._svg('<svg>'), 0xFF, ..._svg('</svg>')]),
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
      _failSvg(
        '<svg xmlns="http://www.w3.org/2000/svg">${'<g>' * 1024}${'</g>' * 1024}</svg>',
      );
      final allowed = _okSvg(
        '<svg xmlns="http://www.w3.org/2000/svg">${'<g>' * 1023}${'</g>' * 1023}</svg>',
      );
      _expectContains(allowed, '<g>');
      for (final e in ['<svg/>', '<svg></svg>']) {
        final i = _svg(e), r = _strip(i);
        expect([r.failed, r.bytes], [false, i]);
      }
    });
  });
}
