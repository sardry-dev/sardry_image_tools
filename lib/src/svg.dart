part of 'image_tools.dart';

// ---- SVG (package:xml ベースのメタデータ除去) ----

const _maxSvgEmbeddedDepth = 4, _maxSvgElementDepth = 1024;
const _xlinkNamespace = 'http://www.w3.org/1999/xlink';
const _xmlWhitespace = <int>{0x20, 0x09, 0x0A, 0x0D};
const _svgImageTypes = {'jpeg', 'jpg', 'png', 'webp', 'tiff', 'tif', 'svg+xml'};
const _metadataPrefixes = {'inkscape', 'sodipodi', 'dc', 'cc', 'rdf', 'xmp'};

List<int> _decodeSvgPrefix(Uint8List b, int start, int width, bool be) {
  final end = b.length < 1024 ? b.length : 1024;
  return [
    for (var i = start; i + width <= end; i += width)
      [for (var j = 0; j < width; j++) b[be ? i + j : i + width - 1 - j]]
          .reduce((a, x) => (a << 8) | x),
  ];
}

bool _startsAscii(List<int> c, int i, String s, [bool ignoreCase = false]) {
  if (i + s.length > c.length) return false;
  for (var j = 0; j < s.length; j++) {
    var a = c[i + j];
    var b = s.codeUnitAt(j);
    if (ignoreCase) {
      if (a >= 0x41 && a <= 0x5A) a += 0x20;
      if (b >= 0x41 && b <= 0x5A) b += 0x20;
    }
    if (a != b) return false;
  }
  return true;
}

int _findAscii(List<int> c, int start, String s) {
  outer:
  for (var i = start; i + s.length <= c.length; i++) {
    for (var j = 0; j < s.length; j++) {
      if (c[i + j] != s.codeUnitAt(j)) continue outer;
    }
    return i;
  }
  return -1;
}

int _skipSvgDoctype(List<int> c, int start) {
  var subset = false;
  for (var i = start; i < c.length; i++) {
    final ch = c[i];
    if (ch == 0x22 || ch == 0x27) {
      while (++i < c.length && c[i] != ch) {}
      if (i >= c.length) return -1;
    } else if (_startsAscii(c, i, '<!--') || _startsAscii(c, i, '<?')) {
      final comment = c[i + 1] == 0x21;
      i = _findAscii(c, i + (comment ? 4 : 2), comment ? '-->' : '?>');
      if (i < 0) return -1;
      i += comment ? 2 : 1;
    } else if (ch == 0x5B) {
      subset = true;
    } else if (ch == 0x5D) {
      subset = false;
    } else if (ch == 0x3E && !subset) {
      return i + 1;
    }
  }
  return -1;
}

bool _svgRootIsSvg(List<int> c, [int start = 0]) {
  var i = start;
  while (true) {
    for (; i < c.length && _xmlWhitespace.contains(c[i]); i++) {}
    if (i + 1 >= c.length || c[i] != 0x3C) return false;
    final next = c[i + 1];
    if (next == 0x3F || _startsAscii(c, i, '<!--')) {
      final comment = next == 0x21;
      i = _findAscii(c, i + (comment ? 4 : 2), comment ? '-->' : '?>');
      if (i < 0) return false;
      i += comment ? 3 : 2;
    } else if (next == 0x21) {
      if (!_startsAscii(c, i, '<!DOCTYPE', true) ||
          i + 9 >= c.length ||
          !_xmlWhitespace.contains(c[i + 9])) {
        return false;
      }
      i = _skipSvgDoctype(c, i + 9);
      if (i < 0) return false;
    } else {
      final nameStart = i + 1;
      var localStart = nameStart;
      var k = nameStart;
      while (k < c.length) {
        final ch = c[k];
        if (_xmlWhitespace.contains(ch) || ch == 0x3E || ch == 0x2F) break;
        if (ch == 0x3A) localStart = k + 1;
        k++;
      }
      if (k >= c.length || k - localStart != 3) return false;
      return _startsAscii(c, localStart, 'svg');
    }
  }
}

bool _isSvg(Uint8List bytes) {
  if (bytes.isEmpty) return false;
  if (_hasPrefix(bytes, const [0, 0, 0xFE, 0xFF])) {
    return _svgRootIsSvg(_decodeSvgPrefix(bytes, 4, 4, true));
  }
  if (_hasPrefix(bytes, const [0xFF, 0xFE, 0, 0])) {
    return _svgRootIsSvg(_decodeSvgPrefix(bytes, 4, 4, false));
  }
  if (_hasPrefix(bytes, const [0xFE, 0xFF])) {
    return _svgRootIsSvg(_decodeSvgPrefix(bytes, 2, 2, true));
  }
  if (_hasPrefix(bytes, const [0xFF, 0xFE])) {
    return _svgRootIsSvg(_decodeSvgPrefix(bytes, 2, 2, false));
  }
  final start = _hasPrefix(bytes, const [0xEF, 0xBB, 0xBF]) ? 3 : 0;
  return _svgRootIsSvg(bytes, start) && bytes.indexOf(0, start) < 0;
}

bool _isMetadataNamespaceUri(String? uri) {
  if (uri == null) return false;
  final n = uri.trim();
  return n == 'http://www.inkscape.org/namespaces/inkscape' ||
      n == 'http://sodipodi.sourceforge.net/DTD/sodipodi-0.dtd' ||
      n == 'http://www.w3.org/1999/02/22-rdf-syntax-ns#' ||
      n == 'http://purl.org/dc/elements/1.1/' ||
      n == 'http://creativecommons.org/ns#' ||
      n == 'adobe:ns:meta/' ||
      n.startsWith('http://ns.adobe.com/xap/1.0/') ||
      n.startsWith('http://ns.adobe.com/SaveForWeb/') ||
      n.contains('AdobeIllustrator');
}

bool _isRemovedSvgElement(XmlStartElementEvent e) {
  final prefix = e.namespacePrefix ?? '';
  final local = e.localName;
  return _isMetadataNamespaceUri(e.namespaceUri) ||
      _metadataPrefixes.contains(prefix) ||
      local == 'metadata' ||
      local == 'RDF' ||
      (prefix == 'i' && local.toLowerCase().startsWith('pgf')) ||
      local == 'title' ||
      local == 'desc';
}

bool _isRemovedSvgAttribute(XmlEventAttribute a) {
  if (a.name == 'xmlns' || a.namespacePrefix == 'xmlns') {
    return (a.namespacePrefix == 'xmlns' &&
            _metadataPrefixes.contains(a.localName)) ||
        _isMetadataNamespaceUri(a.value.trim());
  }
  return _isMetadataNamespaceUri(a.namespaceUri) ||
      _metadataPrefixes.contains(a.namespacePrefix);
}

bool _isSvgHrefAttribute(XmlEventAttribute a) =>
    a.localName == 'href' &&
    (a.namespacePrefix == null ||
        a.namespacePrefix == 'xlink' ||
        a.namespaceUri?.trim() == _xlinkNamespace);

final _invalidPercentPattern = RegExp(r'%(?![0-9a-fA-F]{2})');
final _svgWhitespacePattern = RegExp(r'\s+');
final _xmlCommentPattern = RegExp(r'<!--[\s\S]*?-->');
final _internalEntityPattern = RegExp(
  r'''<!ENTITY\s+([A-Za-z_][\w.-]*)\s+(?:"([^"&]*)"|'([^'&]*)')\s*>''',
);
final _cssDataUrlPattern = RegExp(
  r'''url\(\s*(?:"(data:[^"]*)"|'(data:[^']*)'|(data:[^)\s]+))\s*\)''',
  caseSensitive: false,
);

const _maxInternalEntities = 64;
const _maxInternalEntityLength = 2048;

XmlEntityMapping _buildSvgEntityMapping(String text) {
  if (!text.contains('<!ENTITY')) return defaultEntityMapping;
  String? subset;
  for (final event in parseEvents(text)) {
    if (event is XmlDoctypeEvent) {
      subset = event.internalSubset;
      break;
    }
    if (event is XmlStartElementEvent) break;
  }
  if (subset == null || !subset.contains('<!ENTITY')) {
    return defaultEntityMapping;
  }
  final cleaned = subset.replaceAll(_xmlCommentPattern, '');
  final custom = <String, String>{};
  for (final m in _internalEntityPattern.allMatches(cleaned)) {
    if (custom.length >= _maxInternalEntities) break;
    final name = m.group(1)!;
    final value = m.group(2) ?? m.group(3)!;
    if (value.length <= _maxInternalEntityLength) {
      custom.putIfAbsent(name, () => value);
    }
  }
  if (custom.isEmpty) return defaultEntityMapping;
  return XmlDefaultEntityMapping({
    ...const XmlDefaultEntityMapping.xml().entities,
    ...custom,
  });
}

String _sanitizeSvgCss(String css, int depth) {
  if (!css.toLowerCase().contains('data:')) return css;
  return css.replaceAllMapped(_cssDataUrlPattern, (m) {
    final dq = m.group(1);
    final sq = m.group(2);
    final raw = m.group(3);
    final uri = dq ?? sq ?? raw!;
    final sanitized = _sanitizeSvgDataUri(uri, depth);
    if (dq != null) return 'url("$sanitized")';
    if (sq != null) return "url('$sanitized')";
    return 'url($sanitized)';
  });
}

String _sanitizeSvgDataUri(String value, int depth) {
  final s = value.trim();
  final comma = s.indexOf(',');
  if (comma < 5 || s.substring(0, 5).toLowerCase() != 'data:') return value;
  final parts = s.substring(5, comma).toLowerCase().split(';');
  final mime = parts.first.trim();
  if (!mime.startsWith('image/')) return value;
  final supported = _svgImageTypes.contains(mime.substring(6));
  final payload = s.substring(comma + 1);
  final Uint8List decoded;
  if (parts.skip(1).any((p) => p.trim() == 'base64')) {
    try {
      final t = Uri.decodeComponent(payload)
          .replaceAll(_svgWhitespacePattern, '');
      decoded = base64.decode(base64.normalize(t));
    } on Object {
      throw const FormatException('invalid base64 embedded image');
    }
  } else {
    if (!supported) return value;
    if (_invalidPercentPattern.hasMatch(payload)) {
      throw const FormatException('invalid percent escape');
    }
    decoded = UriData.parse('data:application/octet-stream,$payload')
        .contentAsBytes();
  }
  if (!supported) return value;
  if (depth + 1 > _maxSvgEmbeddedDepth) throw _embeddedSvgDepth;
  if (!_isSupportedImage(decoded)) throw _unsupportedEmbeddedImage;
  final result = _stripImageMetadataWithDepth(decoded, depth + 1);
  if (result.failed) throw _failedEmbeddedImage;
  return 'data:$mime;base64,${base64.encode(result.bytes)}';
}

const _svgNestingError = FormatException('SVG element nesting too deep');
const _embeddedSvgDepth = FormatException('embedded SVG depth exceeded');
const _unsupportedEmbeddedImage = FormatException('unsupported embedded image');
const _failedEmbeddedImage = FormatException('embedded image failed');

void _writeSvgAttribute(StringBuffer out, XmlEventAttribute a, String value) {
  out.write(
    ' ${a.name}=${defaultEntityMapping.encodeAttributeValueWithQuotes(value, a.attributeType)}',
  );
}

const _svgDepthError = FormatException('SVG recursion depth exceeded');
const _unsupportedSvgEncoding = FormatException('unsupported SVG encoding');
const _invalidXmlDeclaration = FormatException('invalid XML declaration');

Uint8List _sanitizeSvg(Uint8List bytes, int depth) {
  if (depth > _maxSvgEmbeddedDepth) throw _svgDepthError;
  if (_hasPrefix(bytes, const [0, 0, 0xFE, 0xFF]) ||
      _hasPrefix(bytes, const [0xFF, 0xFE, 0, 0]) ||
      _hasPrefix(bytes, const [0xFE, 0xFF]) ||
      _hasPrefix(bytes, const [0xFF, 0xFE])) {
    throw _unsupportedSvgEncoding;
  }
  var text = utf8.decode(bytes);
  if (text.startsWith('\uFEFF')) text = text.substring(1);
  final out = StringBuffer();
  final stack = <({bool removed, bool isStyle})>[];
  var styleDepth = 0;
  bool insideRemoved() => stack.isNotEmpty && stack.last.removed;
  final entityMapping = _buildSvgEntityMapping(text);
  final events = parseEvents(
    text,
    entityMapping: entityMapping,
    withNamespace: true,
    validateDocument: true,
    validateNesting: true,
  );
  for (final event in events) {
    switch (event) {
      case XmlDeclarationEvent():
        for (final a in event.attributes) {
          if (a.name.toLowerCase() != 'encoding') continue;
          final v = a.value.trim().toLowerCase();
          if (v != 'utf-8' && v != 'utf8') throw _unsupportedSvgEncoding;
        }
        out.write(event);
      case XmlProcessingEvent():
        if (event.target.toLowerCase() == 'xml') throw _invalidXmlDeclaration;
        if (!insideRemoved()) out.write(event);
      case XmlDoctypeEvent():
        if (!insideRemoved()) out.write(event);
      case XmlCDATAEvent():
        if (!insideRemoved()) {
          if (styleDepth > 0) {
            out.write('<![CDATA[${_sanitizeSvgCss(event.value, depth)}]]>');
          } else {
            out.write(event);
          }
        }
      case XmlTextEvent():
        if (!insideRemoved()) {
          if (styleDepth > 0) {
            out.write(
              defaultEntityMapping.encodeText(
                _sanitizeSvgCss(event.value, depth),
              ),
            );
          } else {
            out.write(event);
          }
        }
      case XmlCommentEvent():
        break;
      case XmlStartElementEvent():
        if (stack.length >= _maxSvgElementDepth) throw _svgNestingError;
        final removed = insideRemoved() || _isRemovedSvgElement(event);
        final isStyle = !removed && event.localName == 'style';
        if (!removed) {
          out.write('<${event.name}');
          for (final attr in event.attributes) {
            if (_isRemovedSvgAttribute(attr)) continue;
            final String value;
            if (_isSvgHrefAttribute(attr)) {
              value = _sanitizeSvgDataUri(attr.value, depth);
            } else if (attr.localName == 'style' &&
                attr.namespacePrefix == null) {
              value = _sanitizeSvgCss(attr.value, depth);
            } else {
              value = attr.value;
            }
            _writeSvgAttribute(out, attr, value);
          }
          out.write(event.isSelfClosing ? '/>' : '>');
        }
        if (!event.isSelfClosing) {
          stack.add((removed: removed, isStyle: isStyle));
          if (isStyle) styleDepth++;
        }
      case XmlEndElementEvent():
        final frame = stack.removeLast();
        if (frame.isStyle) styleDepth--;
        if (!frame.removed) out.write(event);
    }
  }
  if (stack.isNotEmpty) throw const FormatException('unclosed SVG element');
  return Uint8List.fromList(utf8.encode(out.toString()));
}
