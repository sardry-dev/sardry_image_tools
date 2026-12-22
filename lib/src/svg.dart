part of 'image_tools.dart';

// ---- SVG (package:xml ベースのメタデータ除去) ----

const _maxSvgEmbeddedDepth = 4, _maxSvgElementDepth = 1024;
const _xlinkNamespace = 'http://www.w3.org/1999/xlink';
const _xmlWhitespace = <int>{0x20, 0x09, 0x0A, 0x0D};
const Set<String> _supportedSvgImageSubtypes = {
  'jpeg',
  'jpg',
  'png',
  'webp',
  'tiff',
  'tif',
  'svg+xml',
};

enum _SvgEncoding { utf8, u16le, u16be, u32le, u32be }

typedef _SvgDecodedText = ({String text, _SvgEncoding encoding});

_SvgDecodedText _svgDecoded(String text, _SvgEncoding encoding) =>
    (text: text, encoding: encoding);

bool _hasNulByte(Uint8List bytes, int start) => bytes.indexOf(0, start) >= 0;

String _decodeSvgUtf16(Uint8List b, int start, bool bigEndian) {
  final units = <int>[
    for (var i = start; i + 1 < b.length; i += 2)
      bigEndian ? (b[i] << 8) | b[i + 1] : b[i] | (b[i + 1] << 8),
  ];
  return String.fromCharCodes(units);
}

String _decodeSvgUtf32(Uint8List b, int start, bool bigEndian) {
  final units = <int>[];
  for (var i = start; i + 3 < b.length; i += 4) {
    final cp = bigEndian
        ? (b[i] << 24) | (b[i + 1] << 16) | (b[i + 2] << 8) | b[i + 3]
        : b[i] | (b[i + 1] << 8) | (b[i + 2] << 16) | (b[i + 3] << 24);
    if (cp < 0 || cp > 0x10FFFF || (cp >= 0xD800 && cp <= 0xDFFF)) {
      units.add(0xFFFD);
    } else if (cp <= 0xFFFF) {
      units.add(cp);
    } else {
      final v = cp - 0x10000;
      units
        ..add(0xD800 + (v >> 10))
        ..add(0xDC00 + (v & 0x3FF));
    }
  }
  return String.fromCharCodes(units);
}

_SvgDecodedText? _decodeSvgText(Uint8List b) {
  if (b.isEmpty) return null;
  if (_hasPrefix(b, const [0, 0, 0xFE, 0xFF])) {
    return _svgDecoded(_decodeSvgUtf32(b, 4, true), _SvgEncoding.u32be);
  }
  if (_hasPrefix(b, const [0xFF, 0xFE, 0, 0])) {
    return _svgDecoded(_decodeSvgUtf32(b, 4, false), _SvgEncoding.u32le);
  }
  if (_hasPrefix(b, const [0xEF, 0xBB, 0xBF])) {
    if (_hasNulByte(b, 3)) return null;
    final text = latin1.decode(Uint8List.sublistView(b, 3));
    return _svgDecoded(text, _SvgEncoding.utf8);
  }
  if (_hasPrefix(b, const [0xFE, 0xFF])) {
    return _svgDecoded(_decodeSvgUtf16(b, 2, true), _SvgEncoding.u16be);
  }
  if (_hasPrefix(b, const [0xFF, 0xFE])) {
    return _svgDecoded(_decodeSvgUtf16(b, 2, false), _SvgEncoding.u16le);
  }
  // BOM なしの UTF-16 / UTF-32 パターン。
  final x0 = b[0];
  final x1 = b.length > 1 ? b[1] : -1;
  final x2 = b.length > 2 ? b[2] : -1;
  final x3 = b.length > 3 ? b[3] : -1;
  if (x0 == 0 && x1 == 0 && x2 == 0 && x3 > 0) {
    return _svgDecoded(_decodeSvgUtf32(b, 0, true), _SvgEncoding.u32be);
  }
  if (x0 > 0 && x1 == 0 && x2 == 0 && x3 == 0) {
    return _svgDecoded(_decodeSvgUtf32(b, 0, false), _SvgEncoding.u32le);
  }
  if (x0 == 0 && x1 > 0) {
    return _svgDecoded(_decodeSvgUtf16(b, 0, true), _SvgEncoding.u16be);
  }
  if (x0 > 0 && x1 == 0) {
    return _svgDecoded(_decodeSvgUtf16(b, 0, false), _SvgEncoding.u16le);
  }
  if (_hasNulByte(b, 0)) return null;
  return _svgDecoded(latin1.decode(b), _SvgEncoding.utf8);
}

bool _isSvg(Uint8List bytes) {
  final decoded = _decodeSvgText(bytes);
  if (decoded == null) return false;
  final text = decoded.text;
  var i = 0;
  while (i < text.length && _xmlWhitespace.contains(text.codeUnitAt(i))) {
    i++;
  }
  if (i >= text.length || text.codeUnitAt(i) != 0x3C) return false;
  try {
    for (final event in parseEvents(
      text,
      validateDocument: true,
      withLocation: true,
    )) {
      switch (event) {
        case XmlDeclarationEvent():
        case XmlDoctypeEvent():
        case XmlProcessingEvent():
        case XmlCommentEvent():
          continue;
        case XmlTextEvent():
          final start = event.start;
          final stop = event.stop;
          if (start == null || stop == null) return false;
          for (var j = start; j < stop; j++) {
            if (!_xmlWhitespace.contains(text.codeUnitAt(j))) return false;
          }
          continue;
        case XmlStartElementEvent():
          return event.localName == 'svg';
        default:
          return false;
      }
    }
  } on Object {
    return false;
  }
  return false;
}

bool _isMetadataNamespaceUri(String? uri) {
  if (uri == null) return false;
  final normalized = uri.trim();
  return normalized == 'http://www.inkscape.org/namespaces/inkscape' ||
      normalized == 'http://sodipodi.sourceforge.net/DTD/sodipodi-0.dtd' ||
      normalized == 'http://www.w3.org/1999/02/22-rdf-syntax-ns#' ||
      normalized == 'http://purl.org/dc/elements/1.1/' ||
      normalized == 'http://creativecommons.org/ns#' ||
      normalized == 'adobe:ns:meta/' ||
      normalized.startsWith('http://ns.adobe.com/xap/1.0/') ||
      normalized.contains('AdobeIllustrator');
}

const _metadataPrefixes = 'inkscape sodipodi dc cc rdf xmp';

bool _isMetadataPrefix(String? prefix) =>
    prefix != null && ' $_metadataPrefixes '.contains(' $prefix ');

bool _isRemovedSvgElement(XmlStartElementEvent e) {
  final prefix = e.namespacePrefix ?? '';
  final local = e.localName;
  if (_isMetadataNamespaceUri(e.namespaceUri)) return true;
  if (prefix.isNotEmpty && _isMetadataPrefix(prefix)) return true;
  if (local == 'metadata' || local == 'RDF') return true;
  if (prefix == 'i' && local.toLowerCase().startsWith('pgf')) return true;
  return local == 'title' || local == 'desc';
}

bool _isRemovedSvgAttribute(XmlEventAttribute a) {
  if (a.name == 'xmlns' || a.namespacePrefix == 'xmlns') {
    return (a.namespacePrefix == 'xmlns' && _isMetadataPrefix(a.localName)) ||
        _isMetadataNamespaceUri(a.value.trim());
  }
  return _isMetadataNamespaceUri(a.namespaceUri) ||
      _isMetadataPrefix(a.namespacePrefix);
}

bool _isSvgHrefAttribute(XmlEventAttribute a) =>
    a.localName == 'href' &&
    (a.namespacePrefix == null ||
        a.namespacePrefix == 'xlink' ||
        a.namespaceUri?.trim() == _xlinkNamespace);

bool _isSvgQuote(int c) => c == 0x22 || c == 0x27;

bool _isSvgTagNameChar(int c) =>
    !_xmlWhitespace.contains(c) &&
    c != 0x3C &&
    c != 0x3E &&
    c != 0x2F &&
    c != 0x3D &&
    c != 0x22 &&
    c != 0x27 &&
    c != 0x3F;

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

void _validateSvgStartTag(String raw) {
  if (raw.length < 3 || raw.codeUnitAt(0) != 0x3C) {
    throw const FormatException('invalid start tag');
  }
  var i = 1;
  final nameStart = i;
  while (i < raw.length && _isSvgTagNameChar(raw.codeUnitAt(i))) {
    i++;
  }
  if (i == nameStart) throw const FormatException('missing element name');
  while (true) {
    if (i >= raw.length) {
      throw const FormatException('unterminated start tag');
    }
    final c = raw.codeUnitAt(i);
    if (c == 0x3E) {
      if (i + 1 != raw.length) {
        throw const FormatException('trailing content in start tag');
      }
      return;
    }
    if (c == 0x2F) {
      if (i + 2 != raw.length || raw.codeUnitAt(i + 1) != 0x3E) {
        throw const FormatException('invalid self-closing tag');
      }
      return;
    }
    if (!_xmlWhitespace.contains(c)) {
      throw const FormatException('expected whitespace before attribute');
    }
    while (i < raw.length && _xmlWhitespace.contains(raw.codeUnitAt(i))) {
      i++;
    }
    if (i >= raw.length) {
      throw const FormatException('unterminated start tag');
    }
    final next = raw.codeUnitAt(i);
    if (next == 0x3E) {
      if (i + 1 != raw.length) {
        throw const FormatException('trailing content in start tag');
      }
      return;
    }
    if (next == 0x2F) {
      if (i + 2 != raw.length || raw.codeUnitAt(i + 1) != 0x3E) {
        throw const FormatException('invalid self-closing tag');
      }
      return;
    }
    final attrStart = i;
    while (i < raw.length && _isSvgTagNameChar(raw.codeUnitAt(i))) {
      i++;
    }
    if (i == attrStart) {
      throw const FormatException('invalid attribute name');
    }
    while (i < raw.length && _xmlWhitespace.contains(raw.codeUnitAt(i))) {
      i++;
    }
    if (i >= raw.length || raw.codeUnitAt(i) != 0x3D) {
      throw const FormatException('missing attribute equals');
    }
    i++;
    while (i < raw.length && _xmlWhitespace.contains(raw.codeUnitAt(i))) {
      i++;
    }
    if (i >= raw.length) {
      throw const FormatException('missing attribute value');
    }
    final quote = raw.codeUnitAt(i);
    if (!_isSvgQuote(quote)) {
      throw const FormatException('unquoted attribute value');
    }
    i++;
    while (i < raw.length && raw.codeUnitAt(i) != quote) {
      if (raw.codeUnitAt(i) == 0x3C) {
        throw const FormatException('invalid < in attribute value');
      }
      i++;
    }
    if (i >= raw.length) {
      throw const FormatException('unterminated attribute value');
    }
    i++;
    if (i < raw.length) {
      final separator = raw.codeUnitAt(i);
      if (!_xmlWhitespace.contains(separator) &&
          separator != 0x3E &&
          separator != 0x2F) {
        throw const FormatException('expected whitespace between attributes');
      }
    }
  }
}

void _validateSvgXmlDeclaration(String text) {
  var i = 0;
  while (i < text.length && _xmlWhitespace.contains(text.codeUnitAt(i))) {
    i++;
  }
  if (!_startsWithIgnoreCase(text, '<?xml', i)) return;
  final afterName = i + 5;
  if (afterName < text.length) {
    final c = text.codeUnitAt(afterName);
    if (!(_xmlWhitespace.contains(c) || c == 0x3F)) return;
  }
  final end = text.indexOf('?>', afterName);
  if (end < 0) {
    throw const FormatException('unterminated XML declaration');
  }
  var j = afterName;
  while (j < end) {
    while (j < end && _xmlWhitespace.contains(text.codeUnitAt(j))) {
      j++;
    }
    if (j >= end) break;
    final nameStart = j;
    while (j < end && _isSvgTagNameChar(text.codeUnitAt(j))) {
      j++;
    }
    if (j == nameStart) {
      throw const FormatException('invalid XML declaration');
    }
    final name = text.substring(nameStart, j);
    while (j < end && _xmlWhitespace.contains(text.codeUnitAt(j))) {
      j++;
    }
    if (j >= end || text.codeUnitAt(j) != 0x3D) {
      throw const FormatException('invalid XML declaration');
    }
    j++;
    while (j < end && _xmlWhitespace.contains(text.codeUnitAt(j))) {
      j++;
    }
    if (j >= end) {
      throw const FormatException('invalid XML declaration');
    }
    final quote = text.codeUnitAt(j);
    if (!_isSvgQuote(quote)) {
      throw const FormatException('invalid XML declaration');
    }
    j++;
    final valueStart = j;
    while (j < end && text.codeUnitAt(j) != quote) {
      j++;
    }
    if (j >= end) {
      throw const FormatException('invalid XML declaration');
    }
    final value = text.substring(valueStart, j);
    j++;
    if (name.toLowerCase() == 'encoding') {
      final normalized = value.trim().toLowerCase();
      if (normalized != 'utf-8' && normalized != 'utf8') {
        throw const FormatException('unsupported SVG encoding');
      }
    }
    if (j < end && !_xmlWhitespace.contains(text.codeUnitAt(j))) {
      throw const FormatException('invalid XML declaration');
    }
  }
}

int _hexDigit(int c) {
  if (c >= 0x30 && c <= 0x39) return c - 0x30;
  final lower = c | 0x20;
  if (lower >= 0x61 && lower <= 0x66) return lower - 0x61 + 10;
  return -1;
}

Uint8List _percentDecodeToBytes(String value) {
  if (!value.contains('%')) return Uint8List.fromList(utf8.encode(value));
  final out = BytesBuilder(copy: false);
  var start = 0;
  for (var i = 0; i < value.length; i++) {
    if (value.codeUnitAt(i) != 0x25) continue;
    if (i > start) out.add(utf8.encode(value.substring(start, i)));
    if (i + 2 >= value.length) throw _invalidPercent;
    final hi = _hexDigit(value.codeUnitAt(i + 1));
    final lo = _hexDigit(value.codeUnitAt(i + 2));
    if (hi < 0 || lo < 0) throw _invalidPercent;
    out.addByte((hi << 4) | lo);
    i += 2;
    start = i + 1;
  }
  if (start < value.length) out.add(utf8.encode(value.substring(start)));
  return out.toBytes();
}

const _invalidPercent = FormatException('invalid percent escape');

({String value, bool rewritten}) _sanitizeSvgDataUri(String value, int depth) {
  final unchanged = (value: value, rewritten: false);
  final trimmed = value.trim();
  if (trimmed.length < 5 || trimmed.substring(0, 5).toLowerCase() != 'data:') {
    return unchanged;
  }
  final comma = trimmed.indexOf(',');
  if (comma < 0) return unchanged;
  final parts = trimmed.substring(5, comma).split(';');
  final mime = parts.isNotEmpty ? parts[0].trim().toLowerCase() : '';
  if (!mime.startsWith('image/')) return unchanged;
  final isBase64 = parts
      .skip(1)
      .any((part) => part.trim().toLowerCase() == 'base64');
  final subtype = mime.substring(6);
  final payload = trimmed.substring(comma + 1);
  final supported = _supportedSvgImageSubtypes.contains(subtype);
  final Uint8List decoded;
  if (isBase64) {
    final text = latin1.decode(_percentDecodeToBytes(payload));
    final cleaned = text.replaceAll(RegExp(r'\s+'), '');
    if (!RegExp(r'^[A-Za-z0-9+/=_-]*$').hasMatch(cleaned)) {
      throw const FormatException('invalid base64 embedded image');
    }
    try {
      decoded = base64.decode(base64.normalize(cleaned));
    } on FormatException {
      throw const FormatException('invalid base64 embedded image');
    }
  } else {
    if (!supported) return unchanged;
    decoded = _percentDecodeToBytes(payload);
  }
  if (!supported) return unchanged;
  if (depth + 1 > _maxSvgEmbeddedDepth) throw _embeddedSvgDepth;
  if (!_isSupportedImage(decoded)) throw _unsupportedEmbeddedImage;
  final result = _stripImageMetadataWithDepth(decoded, depth + 1);
  if (result.failed) throw _failedEmbeddedImage;
  return (
    value: 'data:$mime;base64,${base64.encode(result.bytes)}',
    rewritten: true,
  );
}

const _embeddedSvgDepth = FormatException('embedded SVG depth exceeded');
const _unsupportedEmbeddedImage = FormatException('unsupported embedded image');
const _failedEmbeddedImage = FormatException('embedded image failed');

void _writeSvgAttribute(StringBuffer out, XmlEventAttribute a, String value) {
  final quoted = defaultEntityMapping.encodeAttributeValueWithQuotes(
    value,
    a.attributeType,
  );
  out.write(' ${a.name}=$quoted');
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
  if (text.startsWith('\uFEFF')) text = text.substring(1);
  _validateSvgXmlDeclaration(text);
  final out = StringBuffer();
  final stack = <bool>[];
  bool insideRemoved() => stack.isNotEmpty && stack.last;
  final events = parseEvents(
    text,
    withNamespace: true,
    validateDocument: true,
    validateNesting: true,
    withLocation: true,
  );
  for (final event in events) {
    switch (event) {
      case XmlDeclarationEvent():
        for (final attr in event.attributes) {
          if (attr.name.toLowerCase() != 'encoding') continue;
          final normalized = attr.value.trim().toLowerCase();
          if (normalized != 'utf-8' && normalized != 'utf8') {
            throw const FormatException('unsupported SVG encoding');
          }
        }
        out.write(event);
      case XmlDoctypeEvent():
        if (!insideRemoved()) out.write(event);
      case XmlProcessingEvent():
        if (!insideRemoved()) out.write(event);
      case XmlCommentEvent():
        break;
      case XmlCDATAEvent():
        if (!insideRemoved()) out.write(event);
      case XmlTextEvent():
        if (!insideRemoved()) out.write(event);
      case XmlStartElementEvent():
        if (stack.length >= _maxSvgElementDepth) {
          throw const FormatException('SVG element nesting too deep');
        }
        if (event.start != null && event.stop != null) {
          _validateSvgStartTag(text.substring(event.start!, event.stop!));
        }
        final removed = insideRemoved() || _isRemovedSvgElement(event);
        if (!removed) {
          out
            ..write('<')
            ..write(event.name);
          for (final attr in event.attributes) {
            if (_isRemovedSvgAttribute(attr)) continue;
            final sanitized = _isSvgHrefAttribute(attr)
                ? _sanitizeSvgDataUri(attr.value, depth)
                : (value: attr.value, rewritten: false);
            _writeSvgAttribute(out, attr, sanitized.value);
          }
          out.write(event.isSelfClosing ? '/>' : '>');
        }
        if (!event.isSelfClosing) stack.add(removed);
      case XmlEndElementEvent():
        if (!stack.removeLast()) out.write(event);
    }
  }
  if (stack.isNotEmpty) {
    throw const FormatException('unclosed SVG element');
  }
  return Uint8List.fromList(utf8.encode(out.toString()));
}
