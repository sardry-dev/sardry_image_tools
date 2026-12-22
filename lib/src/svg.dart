part of 'image_tools.dart';

// ---- SVG (軽量 XML トークナイザ / メタデータ除去) ----

const _maxSvgEmbeddedDepth = 4;
const _maxSvgElementDepth = 1024;
const _xlinkNamespace = 'http://www.w3.org/1999/xlink';

bool _isXmlWhitespace(int codeUnit) =>
    codeUnit == 0x20 ||
    codeUnit == 0x09 ||
    codeUnit == 0x0A ||
    codeUnit == 0x0D;

bool _isSvgNameStart(int codeUnit) =>
    (codeUnit >= 0x41 && codeUnit <= 0x5A) ||
    (codeUnit >= 0x61 && codeUnit <= 0x7A) ||
    codeUnit == 0x5F;

bool _isSvgNameChar(int codeUnit) =>
    _isSvgNameStart(codeUnit) ||
    (codeUnit >= 0x30 && codeUnit <= 0x39) ||
    codeUnit == 0x2D ||
    codeUnit == 0x2E ||
    codeUnit == 0x3A;

bool _startsWithIgnoreCase(String text, String prefix, int index) {
  if (index + prefix.length > text.length) return false;
  for (var i = 0; i < prefix.length; i++) {
    var a = text.codeUnitAt(index + i);
    var b = prefix.codeUnitAt(i);
    if (a >= 0x41 && a <= 0x5A) a += 0x20;
    if (b >= 0x41 && b <= 0x5A) b += 0x20;
    if (a != b) return false;
  }
  return true;
}

bool _isSvgDoctypeStart(String text, int index) {
  if (!_startsWithIgnoreCase(text, '<!doctype', index)) return false;
  final next = index + 9;
  return next < text.length && _isXmlWhitespace(text.codeUnitAt(next));
}

int _findSvgDoctypeEnd(String text, int start) {
  var i = start + 2;
  var quote = 0;
  var bracketDepth = 0;
  while (i < text.length) {
    final c = text.codeUnitAt(i);
    if (quote != 0) {
      if (c == quote) quote = 0;
      i++;
      continue;
    }
    if (c == 0x3C) {
      if (text.startsWith('<!--', i)) {
        final end = text.indexOf('-->', i + 4);
        if (end < 0) return -1;
        i = end + 3;
        continue;
      }
      if (text.startsWith('<?', i)) {
        final end = text.indexOf('?>', i + 2);
        if (end < 0) return -1;
        i = end + 2;
        continue;
      }
    }
    if (c == 0x22 || c == 0x27) {
      quote = c;
    } else if (c == 0x5B) {
      bracketDepth++;
    } else if (c == 0x5D) {
      if (bracketDepth > 0) bracketDepth--;
    } else if (c == 0x3E && bracketDepth == 0) {
      return i;
    }
    i++;
  }
  return -1;
}

enum _SvgEncoding { utf8, utf16le, utf16be, utf32le, utf32be }

class _SvgDecodedText {
  _SvgDecodedText(this.text, this.encoding);

  final String text;
  final _SvgEncoding encoding;
}

void _appendUtf32CodePoint(List<int> codeUnits, int codePoint) {
  if (codePoint <= 0xFFFF) {
    codeUnits.add(codePoint);
  } else {
    final v = codePoint - 0x10000;
    codeUnits.add(0xD800 + (v >> 10));
    codeUnits.add(0xDC00 + (v & 0x3FF));
  }
}

_SvgDecodedText _decodeUtf16(
  Uint8List bytes,
  int start, {
  required bool bigEndian,
}) {
  final codeUnits = <int>[];
  for (var i = start; i + 1 < bytes.length; i += 2) {
    final unit = bigEndian
        ? (bytes[i] << 8) | bytes[i + 1]
        : bytes[i] | (bytes[i + 1] << 8);
    codeUnits.add(unit);
  }
  return _SvgDecodedText(
    String.fromCharCodes(codeUnits),
    bigEndian ? _SvgEncoding.utf16be : _SvgEncoding.utf16le,
  );
}

_SvgDecodedText _decodeUtf32(
  Uint8List bytes,
  int start, {
  required bool bigEndian,
}) {
  final codeUnits = <int>[];
  for (var i = start; i + 3 < bytes.length; i += 4) {
    final codePoint = bigEndian
        ? (bytes[i] << 24) |
              (bytes[i + 1] << 16) |
              (bytes[i + 2] << 8) |
              bytes[i + 3]
        : bytes[i] |
              (bytes[i + 1] << 8) |
              (bytes[i + 2] << 16) |
              (bytes[i + 3] << 24);
    if (codePoint >= 0 &&
        codePoint <= 0x10FFFF &&
        !(codePoint >= 0xD800 && codePoint <= 0xDFFF)) {
      _appendUtf32CodePoint(codeUnits, codePoint);
    } else {
      codeUnits.add(0xFFFD);
    }
  }
  return _SvgDecodedText(
    String.fromCharCodes(codeUnits),
    bigEndian ? _SvgEncoding.utf32be : _SvgEncoding.utf32le,
  );
}

bool _hasNulByte(Uint8List bytes, int start) {
  for (var i = start; i < bytes.length; i++) {
    if (bytes[i] == 0) return true;
  }
  return false;
}

_SvgDecodedText? _decodeSvgText(Uint8List bytes) {
  if (bytes.isEmpty) return null;
  if (bytes.length >= 4 &&
      bytes[0] == 0x00 &&
      bytes[1] == 0x00 &&
      bytes[2] == 0xFE &&
      bytes[3] == 0xFF) {
    return _decodeUtf32(bytes, 4, bigEndian: true);
  }
  if (bytes.length >= 4 &&
      bytes[0] == 0xFF &&
      bytes[1] == 0xFE &&
      bytes[2] == 0x00 &&
      bytes[3] == 0x00) {
    return _decodeUtf32(bytes, 4, bigEndian: false);
  }
  if (bytes.length >= 3 &&
      bytes[0] == 0xEF &&
      bytes[1] == 0xBB &&
      bytes[2] == 0xBF) {
    if (_hasNulByte(bytes, 3)) return null;
    return _SvgDecodedText(
      latin1.decode(Uint8List.sublistView(bytes, 3)),
      _SvgEncoding.utf8,
    );
  }
  if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
    return _decodeUtf16(bytes, 2, bigEndian: true);
  }
  if (bytes.length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) {
    return _decodeUtf16(bytes, 2, bigEndian: false);
  }
  // BOM なしの UTF-16 / UTF-32 の `<svg` / `<?xml` パターン。
  if (bytes.length >= 4) {
    if (bytes[0] == 0 && bytes[1] == 0 && bytes[2] == 0 && bytes[3] != 0) {
      return _decodeUtf32(bytes, 0, bigEndian: true);
    }
    if (bytes[0] != 0 && bytes[1] == 0 && bytes[2] == 0 && bytes[3] == 0) {
      return _decodeUtf32(bytes, 0, bigEndian: false);
    }
  }
  if (bytes.length >= 2) {
    if (bytes[0] == 0 && bytes[1] != 0) {
      return _decodeUtf16(bytes, 0, bigEndian: true);
    }
    if (bytes[0] != 0 && bytes[1] == 0) {
      return _decodeUtf16(bytes, 0, bigEndian: false);
    }
  }
  if (_hasNulByte(bytes, 0)) return null;
  return _SvgDecodedText(latin1.decode(bytes), _SvgEncoding.utf8);
}

bool _isSvgText(String text) {
  var i = 0;
  while (true) {
    while (i < text.length && _isXmlWhitespace(text.codeUnitAt(i))) {
      i++;
    }
    if (i >= text.length) return false;
    if (text.startsWith('<?', i)) {
      final end = text.indexOf('?>', i + 2);
      if (end < 0) return false;
      i = end + 2;
      continue;
    }
    if (text.startsWith('<!--', i)) {
      final end = text.indexOf('-->', i + 4);
      if (end < 0) return false;
      i = end + 3;
      continue;
    }
    if (_isSvgDoctypeStart(text, i)) {
      final end = _findSvgDoctypeEnd(text, i);
      if (end < 0) return false;
      i = end + 1;
      continue;
    }
    if (text.startsWith('<!', i)) return false;
    if (text.codeUnitAt(i) != 0x3C) return false;
    final nameStart = i + 1;
    if (nameStart >= text.length ||
        !_isSvgNameStart(text.codeUnitAt(nameStart))) {
      return false;
    }
    var j = nameStart + 1;
    while (j < text.length && _isSvgNameChar(text.codeUnitAt(j))) {
      j++;
    }
    if (j >= text.length) return false;
    final next = text.codeUnitAt(j);
    if (!(_isXmlWhitespace(next) || next == 0x3E || next == 0x2F)) {
      return false;
    }
    final qname = text.substring(nameStart, j);
    final colon = qname.lastIndexOf(':');
    if (colon < 0) return qname == 'svg';
    if (colon == 0 || colon == qname.length - 1) return false;
    return qname.substring(colon + 1) == 'svg';
  }
}

/// UTF-8 / UTF-16 / UTF-32 の SVG（BOM・XML 宣言・PI・コメント・DOCTYPE を許容）
/// かを判定する。
///
/// 最初の要素が `<svg>` / `<prefix:svg>` でない HTML・一般 XML・バイナリは
/// `false`。UTF-16 / UTF-32 の SVG は `_sanitizeSvg` で失敗扱いになる。
bool _isSvg(Uint8List bytes) {
  if (bytes.isEmpty) return false;
  final decoded = _decodeSvgText(bytes);
  if (decoded == null) return false;
  return _isSvgText(decoded.text);
}

void _validateSvgXmlDeclaration(String text) {
  var i = 0;
  while (i < text.length && _isXmlWhitespace(text.codeUnitAt(i))) {
    i++;
  }
  if (!_startsWithIgnoreCase(text, '<?xml', i)) return;
  final afterName = i + 5;
  if (afterName < text.length) {
    final c = text.codeUnitAt(afterName);
    if (!(_isXmlWhitespace(c) || c == 0x3F)) return;
  }
  final end = text.indexOf('?>', afterName);
  if (end < 0) {
    throw const FormatException('unterminated XML declaration');
  }
  final body = text.substring(afterName, end);
  var j = 0;
  while (j < body.length) {
    while (j < body.length && _isXmlWhitespace(body.codeUnitAt(j))) {
      j++;
    }
    if (j >= body.length) break;
    final nameStart = j;
    if (!_isSvgNameStart(body.codeUnitAt(j))) {
      j++;
      continue;
    }
    j++;
    while (j < body.length && _isSvgNameChar(body.codeUnitAt(j))) {
      j++;
    }
    final name = body.substring(nameStart, j);
    while (j < body.length && _isXmlWhitespace(body.codeUnitAt(j))) {
      j++;
    }
    if (j >= body.length || body.codeUnitAt(j) != 0x3D) {
      continue;
    }
    j++;
    while (j < body.length && _isXmlWhitespace(body.codeUnitAt(j))) {
      j++;
    }
    if (j >= body.length) {
      throw const FormatException('invalid XML declaration');
    }
    final quote = body.codeUnitAt(j);
    if (quote != 0x22 && quote != 0x27) {
      throw const FormatException('invalid XML declaration');
    }
    j++;
    final valueStart = j;
    while (j < body.length && body.codeUnitAt(j) != quote) {
      j++;
    }
    if (j >= body.length) {
      throw const FormatException('invalid XML declaration');
    }
    final value = body.substring(valueStart, j);
    j++;
    if (name.toLowerCase() == 'encoding') {
      final normalized = value.trim().toLowerCase();
      if (normalized != 'utf-8' && normalized != 'utf8') {
        throw const FormatException('unsupported SVG encoding');
      }
    }
  }
}

String _decodeXmlEntities(String value) {
  if (!value.contains('&')) return value;
  const maxEntityLength = 16;
  final out = StringBuffer();
  var i = 0;
  while (i < value.length) {
    final amp = value.indexOf('&', i);
    if (amp < 0) {
      out.write(value.substring(i));
      break;
    }
    out.write(value.substring(i, amp));
    final scanLimit = amp + 1 + maxEntityLength < value.length
        ? amp + 1 + maxEntityLength
        : value.length;
    var semi = -1;
    for (var k = amp + 1; k < scanLimit; k++) {
      if (value.codeUnitAt(k) == 0x3B) {
        semi = k;
        break;
      }
    }
    if (semi < 0) {
      out.write('&');
      i = amp + 1;
      continue;
    }
    final entity = value.substring(amp + 1, semi);
    String? replacement;
    switch (entity) {
      case 'amp':
        replacement = '&';
        break;
      case 'lt':
        replacement = '<';
        break;
      case 'gt':
        replacement = '>';
        break;
      case 'quot':
        replacement = '"';
        break;
      case 'apos':
        replacement = "'";
        break;
      default:
        if (entity.startsWith('#x') || entity.startsWith('#X')) {
          final codePoint = int.tryParse(entity.substring(2), radix: 16);
          if (codePoint != null &&
              codePoint >= 0 &&
              codePoint <= 0x10FFFF &&
              !(codePoint >= 0xD800 && codePoint <= 0xDFFF)) {
            replacement = String.fromCharCode(codePoint);
          }
        } else if (entity.startsWith('#')) {
          final codePoint = int.tryParse(entity.substring(1));
          if (codePoint != null &&
              codePoint >= 0 &&
              codePoint <= 0x10FFFF &&
              !(codePoint >= 0xD800 && codePoint <= 0xDFFF)) {
            replacement = String.fromCharCode(codePoint);
          }
        }
    }
    if (replacement != null) {
      out.write(replacement);
      i = semi + 1;
    } else {
      out.write('&');
      i = amp + 1;
    }
  }
  return out.toString();
}

String _escapeXmlAttribute(String value, String quote) {
  final out = StringBuffer();
  for (final rune in value.runes) {
    switch (rune) {
      case 0x26:
        out.write('&amp;');
        break;
      case 0x3C:
        out.write('&lt;');
        break;
      case 0x3E:
        out.write('&gt;');
        break;
      case 0x22:
        out.write(quote == '"' ? '&quot;' : '"');
        break;
      case 0x27:
        out.write(quote == "'" ? '&apos;' : "'");
        break;
      default:
        out.writeCharCode(rune);
    }
  }
  return out.toString();
}

int _hexDigit(int codeUnit) {
  if (codeUnit >= 0x30 && codeUnit <= 0x39) return codeUnit - 0x30;
  if (codeUnit >= 0x41 && codeUnit <= 0x46) return codeUnit - 0x41 + 10;
  if (codeUnit >= 0x61 && codeUnit <= 0x66) return codeUnit - 0x61 + 10;
  return -1;
}

Uint8List _percentDecodeToBytes(String value) {
  if (!value.contains('%')) {
    return Uint8List.fromList(utf8.encode(value));
  }
  final out = BytesBuilder(copy: false);
  var i = 0;
  var chunkStart = 0;
  while (i < value.length) {
    if (value.codeUnitAt(i) == 0x25) {
      if (i > chunkStart) {
        out.add(utf8.encode(value.substring(chunkStart, i)));
      }
      if (i + 2 >= value.length) {
        throw const FormatException('invalid percent escape');
      }
      final hi = _hexDigit(value.codeUnitAt(i + 1));
      final lo = _hexDigit(value.codeUnitAt(i + 2));
      if (hi < 0 || lo < 0) {
        throw const FormatException('invalid percent escape');
      }
      out.addByte((hi << 4) | lo);
      i += 3;
      chunkStart = i;
    } else {
      i++;
    }
  }
  if (chunkStart < value.length) {
    out.add(utf8.encode(value.substring(chunkStart)));
  }
  return out.toBytes();
}

class _SvgElementFrame {
  _SvgElementFrame(
    this.name, {
    required this.removed,
    required this.namespaces,
  });

  final String name;
  final bool removed;
  final Map<String, String> namespaces;
}

class _SvgAttribute {
  _SvgAttribute({
    required this.whitespace,
    required this.name,
    required this.quote,
    required this.value,
    required this.raw,
  });

  final String whitespace;
  final String name;
  final String quote;
  final String value;
  final String raw;
}

class _SvgDataUriResult {
  const _SvgDataUriResult(this.value, {required this.rewritten});

  final String value;
  final bool rewritten;
}

bool _isInsideRemovedSvg(List<_SvgElementFrame> stack) =>
    stack.isNotEmpty && stack.last.removed;

bool _isMetadataNamespaceUri(String? uri) {
  if (uri == null) return false;
  if (uri == 'http://www.inkscape.org/namespaces/inkscape' ||
      uri == 'http://sodipodi.sourceforge.net/DTD/sodipodi-0.dtd' ||
      uri == 'http://www.w3.org/1999/02/22-rdf-syntax-ns#' ||
      uri == 'http://purl.org/dc/elements/1.1/' ||
      uri == 'http://creativecommons.org/ns#' ||
      uri == 'adobe:ns:meta/' ||
      uri.startsWith('http://ns.adobe.com/xap/1.0/')) {
    return true;
  }
  return uri.contains('AdobeIllustrator');
}

String? _resolveElementNamespace(String qname, Map<String, String> namespaces) {
  final colon = qname.indexOf(':');
  if (colon < 0) return namespaces[''];
  final prefix = qname.substring(0, colon);
  if (prefix == 'xml') return 'http://www.w3.org/XML/1998/namespace';
  if (prefix == 'xmlns') return 'http://www.w3.org/2000/xmlns/';
  return namespaces[prefix];
}

String? _resolveAttributeNamespace(
  String name,
  Map<String, String> namespaces,
) {
  if (name == 'xmlns' || name.startsWith('xmlns:')) return null;
  final colon = name.indexOf(':');
  if (colon < 0) return null;
  final prefix = name.substring(0, colon);
  if (prefix == 'xml') return 'http://www.w3.org/XML/1998/namespace';
  return namespaces[prefix];
}

const _metadataXmlnsPrefixes = <String>{
  'inkscape',
  'sodipodi',
  'dc',
  'cc',
  'rdf',
  'xmp',
};

bool _isRemovedSvgElement(String qname, String? namespaceUri) {
  final colon = qname.indexOf(':');
  final prefix = colon < 0 ? '' : qname.substring(0, colon);
  final local = colon < 0 ? qname : qname.substring(colon + 1);
  if (_isMetadataNamespaceUri(namespaceUri)) return true;
  if (prefix.isNotEmpty && _metadataXmlnsPrefixes.contains(prefix)) {
    return true;
  }
  if (local == 'metadata') return true;
  if (local == 'RDF' || prefix == 'rdf') return true;
  if (prefix == 'sodipodi' && local == 'namedview') return true;
  if (prefix == 'i' && local.toLowerCase().startsWith('pgf')) return true;
  if (local == 'title' || local == 'desc') return true;
  return false;
}

bool _isRemovedSvgAttribute(
  String name, {
  String? namespaceUri,
  String? xmlnsUri,
}) {
  if (_isMetadataNamespaceUri(namespaceUri)) return true;
  if (name.startsWith('inkscape:') ||
      name.startsWith('sodipodi:') ||
      name.startsWith('dc:') ||
      name.startsWith('cc:') ||
      name.startsWith('rdf:') ||
      name.startsWith('xmp:')) {
    return true;
  }
  if (name == 'xmlns') {
    return _isMetadataNamespaceUri(xmlnsUri);
  }
  if (name.startsWith('xmlns:')) {
    final prefix = name.substring(6);
    if (_metadataXmlnsPrefixes.contains(prefix)) return true;
    return _isMetadataNamespaceUri(xmlnsUri);
  }
  return false;
}

bool _isSvgHrefAttribute(String name, String? namespaceUri) {
  final colon = name.indexOf(':');
  if (colon < 0) return name == 'href';
  final prefix = name.substring(0, colon);
  final local = name.substring(colon + 1);
  if (local != 'href') return false;
  if (prefix == 'xlink') return true;
  return namespaceUri == _xlinkNamespace;
}

_SvgDataUriResult _sanitizeSvgDataUri(String value, int depth) {
  final trimmed = value.trim();
  if (trimmed.length < 5 || trimmed.substring(0, 5).toLowerCase() != 'data:') {
    return _SvgDataUriResult(value, rewritten: false);
  }
  final comma = trimmed.indexOf(',');
  if (comma < 0) return _SvgDataUriResult(value, rewritten: false);
  final header = trimmed.substring(5, comma);
  final parts = header.split(';');
  final mime = parts.isNotEmpty ? parts[0].trim().toLowerCase() : '';
  if (!mime.startsWith('image/')) {
    return _SvgDataUriResult(value, rewritten: false);
  }
  var isBase64 = false;
  for (var i = 1; i < parts.length; i++) {
    if (parts[i].trim().toLowerCase() == 'base64') {
      isBase64 = true;
      break;
    }
  }
  final subtype = mime.substring(6);
  final payload = trimmed.substring(comma + 1);
  const supported = <String>{
    'jpeg',
    'jpg',
    'png',
    'webp',
    'tiff',
    'tif',
    'svg+xml',
  };
  final supportedSubtype = supported.contains(subtype);
  final Uint8List decoded;
  if (isBase64) {
    final decodedPayload = latin1.decode(_percentDecodeToBytes(payload));
    final cleaned = decodedPayload.replaceAll(RegExp(r'\s+'), '');
    if (!RegExp(r'^[A-Za-z0-9+/=_-]*$').hasMatch(cleaned)) {
      throw const FormatException('invalid base64 embedded image');
    }
    try {
      decoded = base64.decode(base64.normalize(cleaned));
    } on FormatException {
      throw const FormatException('invalid base64 embedded image');
    }
  } else {
    if (!supportedSubtype) {
      // 非対応形式は非 Base64 でもそのまま保持する。
      return _SvgDataUriResult(value, rewritten: false);
    }
    decoded = _percentDecodeToBytes(payload);
  }
  if (!supportedSubtype) {
    // 非対応形式は壊れた Base64 でなければそのまま保持する。
    return _SvgDataUriResult(value, rewritten: false);
  }
  if (depth + 1 > _maxSvgEmbeddedDepth) {
    throw const FormatException('embedded SVG recursion depth exceeded');
  }
  if (!_isSupportedImage(decoded)) {
    throw const FormatException('embedded image is not a supported format');
  }
  final result = _stripImageMetadataWithDepth(decoded, depth + 1);
  if (result.failed) {
    throw const FormatException('embedded image sanitization failed');
  }
  final encoded = base64.encode(result.bytes);
  return _SvgDataUriResult('data:$mime;base64,$encoded', rewritten: true);
}

Uint8List _sanitizeSvg(Uint8List bytes, int depth) {
  if (depth > _maxSvgEmbeddedDepth) {
    throw const FormatException('SVG recursion depth exceeded');
  }
  final detected = _decodeSvgText(bytes);
  if (detected == null || detected.encoding != _SvgEncoding.utf8) {
    throw const FormatException('unsupported SVG encoding');
  }
  var text = utf8.decode(bytes);
  if (text.startsWith('\uFEFF')) {
    text = text.substring(1);
  }
  _validateSvgXmlDeclaration(text);

  final out = StringBuffer();
  final stack = <_SvgElementFrame>[];
  var i = 0;
  while (i < text.length) {
    final lt = text.indexOf('<', i);
    if (lt < 0) {
      if (!_isInsideRemovedSvg(stack)) out.write(text.substring(i));
      break;
    }
    if (lt > i && !_isInsideRemovedSvg(stack)) {
      out.write(text.substring(i, lt));
    }
    i = lt;
    if (text.startsWith('<!--', i)) {
      final end = text.indexOf('-->', i + 4);
      if (end < 0) throw const FormatException('unterminated XML comment');
      i = end + 3;
      continue;
    }
    if (text.startsWith('<![CDATA[', i)) {
      final end = text.indexOf(']]>', i + 9);
      if (end < 0) throw const FormatException('unterminated CDATA');
      if (!_isInsideRemovedSvg(stack)) {
        out.write(text.substring(i, end + 3));
      }
      i = end + 3;
      continue;
    }
    if (text.startsWith('<?', i)) {
      final end = text.indexOf('?>', i + 2);
      if (end < 0) {
        throw const FormatException('unterminated processing instruction');
      }
      if (!_isInsideRemovedSvg(stack)) {
        out.write(text.substring(i, end + 2));
      }
      i = end + 2;
      continue;
    }
    if (_isSvgDoctypeStart(text, i)) {
      final end = _findSvgDoctypeEnd(text, i);
      if (end < 0) throw const FormatException('unterminated DOCTYPE');
      if (!_isInsideRemovedSvg(stack)) {
        out.write(text.substring(i, end + 1));
      }
      i = end + 1;
      continue;
    }
    if (text.startsWith('<!', i)) {
      throw const FormatException('invalid XML markup declaration');
    }
    if (text.startsWith('</', i)) {
      final nameStart = i + 2;
      if (nameStart >= text.length ||
          !_isSvgNameStart(text.codeUnitAt(nameStart))) {
        throw const FormatException('invalid closing tag');
      }
      var j = nameStart + 1;
      while (j < text.length && _isSvgNameChar(text.codeUnitAt(j))) {
        j++;
      }
      final name = text.substring(nameStart, j);
      while (j < text.length && _isXmlWhitespace(text.codeUnitAt(j))) {
        j++;
      }
      if (j >= text.length || text.codeUnitAt(j) != 0x3E) {
        throw const FormatException('invalid closing tag');
      }
      if (stack.isEmpty) {
        throw const FormatException('unexpected closing tag');
      }
      final frame = stack.removeLast();
      if (frame.name != name) {
        throw const FormatException('mismatched closing tag');
      }
      if (!frame.removed) out.write(text.substring(i, j + 1));
      i = j + 1;
      continue;
    }
    if (text.codeUnitAt(i) != 0x3C) {
      throw const FormatException('invalid SVG markup');
    }

    var j = i + 1;
    if (j >= text.length || !_isSvgNameStart(text.codeUnitAt(j))) {
      throw const FormatException('invalid start tag');
    }
    final nameStart = j;
    j++;
    while (j < text.length && _isSvgNameChar(text.codeUnitAt(j))) {
      j++;
    }
    final name = text.substring(nameStart, j);
    if (stack.length >= _maxSvgElementDepth) {
      throw const FormatException('SVG element nesting too deep');
    }

    final attributes = <_SvgAttribute>[];
    var selfClosing = false;
    while (true) {
      final wsStart = j;
      while (j < text.length && _isXmlWhitespace(text.codeUnitAt(j))) {
        j++;
      }
      if (j >= text.length) {
        throw const FormatException('unterminated start tag');
      }
      final c = text.codeUnitAt(j);
      if (c == 0x3E) {
        j++;
        break;
      }
      if (c == 0x2F) {
        if (j + 1 >= text.length || text.codeUnitAt(j + 1) != 0x3E) {
          throw const FormatException('invalid self-closing tag');
        }
        selfClosing = true;
        j += 2;
        break;
      }
      if (wsStart == j) {
        throw const FormatException('missing whitespace before attribute');
      }
      final attrWhitespace = text.substring(wsStart, j);
      final attrNameStart = j;
      if (!_isSvgNameStart(text.codeUnitAt(j))) {
        throw const FormatException('invalid attribute name');
      }
      j++;
      while (j < text.length && _isSvgNameChar(text.codeUnitAt(j))) {
        j++;
      }
      final attrName = text.substring(attrNameStart, j);
      while (j < text.length && _isXmlWhitespace(text.codeUnitAt(j))) {
        j++;
      }
      if (j >= text.length || text.codeUnitAt(j) != 0x3D) {
        throw const FormatException('missing attribute equals');
      }
      j++;
      while (j < text.length && _isXmlWhitespace(text.codeUnitAt(j))) {
        j++;
      }
      if (j >= text.length) {
        throw const FormatException('missing attribute value');
      }
      final quoteCode = text.codeUnitAt(j);
      if (quoteCode != 0x22 && quoteCode != 0x27) {
        throw const FormatException('unquoted attribute value');
      }
      j++;
      final valueStart = j;
      while (j < text.length && text.codeUnitAt(j) != quoteCode) {
        if (text.codeUnitAt(j) == 0x3C) {
          throw const FormatException('invalid < in attribute value');
        }
        j++;
      }
      if (j >= text.length) {
        throw const FormatException('unterminated attribute quote');
      }
      final valueEnd = j;
      j++;
      attributes.add(
        _SvgAttribute(
          whitespace: attrWhitespace,
          name: attrName,
          quote: String.fromCharCode(quoteCode),
          value: text.substring(valueStart, valueEnd),
          raw: text.substring(attrNameStart, j),
        ),
      );
    }

    final inheritedNamespaces = stack.isEmpty
        ? const <String, String>{}
        : stack.last.namespaces;
    final namespaces = <String, String>{...inheritedNamespaces};
    for (final attr in attributes) {
      if (attr.name == 'xmlns') {
        namespaces[''] = _decodeXmlEntities(attr.value).trim();
      } else if (attr.name.startsWith('xmlns:')) {
        final prefix = attr.name.substring(6);
        if (prefix.isNotEmpty) {
          namespaces[prefix] = _decodeXmlEntities(attr.value).trim();
        }
      }
    }
    final parentRemoved = _isInsideRemovedSvg(stack);
    final elementNamespace = _resolveElementNamespace(name, namespaces);
    final elementRemoved =
        parentRemoved || _isRemovedSvgElement(name, elementNamespace);

    if (elementRemoved) {
      if (!selfClosing) {
        stack.add(
          _SvgElementFrame(name, removed: true, namespaces: namespaces),
        );
      }
      i = j;
      continue;
    }

    final tag = StringBuffer()
      ..write('<')
      ..write(name);
    for (final attr in attributes) {
      final attrNamespace = _resolveAttributeNamespace(attr.name, namespaces);
      final isXmlns = attr.name == 'xmlns' || attr.name.startsWith('xmlns:');
      final xmlnsUri = isXmlns ? _decodeXmlEntities(attr.value).trim() : null;
      if (_isRemovedSvgAttribute(
        attr.name,
        namespaceUri: attrNamespace,
        xmlnsUri: xmlnsUri,
      )) {
        continue;
      }
      if (_isSvgHrefAttribute(attr.name, attrNamespace)) {
        final decodedValue = _decodeXmlEntities(attr.value);
        final sanitized = _sanitizeSvgDataUri(decodedValue, depth);
        if (sanitized.rewritten) {
          tag
            ..write(attr.whitespace)
            ..write(attr.name)
            ..write('=')
            ..write(attr.quote)
            ..write(_escapeXmlAttribute(sanitized.value, attr.quote))
            ..write(attr.quote);
          continue;
        }
      }
      tag
        ..write(attr.whitespace)
        ..write(attr.raw);
    }
    if (selfClosing) {
      tag.write('/>');
    } else {
      tag.write('>');
      stack.add(_SvgElementFrame(name, removed: false, namespaces: namespaces));
    }
    out.write(tag.toString());
    i = j;
  }
  if (stack.isNotEmpty) {
    throw const FormatException('unclosed SVG element');
  }
  return Uint8List.fromList(utf8.encode(out.toString()));
}
