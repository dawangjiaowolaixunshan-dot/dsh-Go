// Pure-Dart DOCX (OpenXML WordprocessingML) reader for instant in-app preview
// on the phone, converting headings, paragraphs, inline emphasis, lists, and
// tables into clean Markdown rendered by the app's native MarkdownBody.

import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';

/// Parsed result of a `.docx` file.
class DocxDocument {
  const DocxDocument({
    required this.markdown,
    this.truncated = false,
    this.paragraphCount = 0,
    this.tableCount = 0,
  });

  final String markdown;
  final bool truncated;
  final int paragraphCount;
  final int tableCount;

  bool get isEmpty => markdown.trim().isEmpty;
}

/// Thrown when a `.docx` file cannot be unpacked or parsed (e.g. encrypted or corrupt).
class DocxFormatException implements Exception {
  const DocxFormatException(this.message);
  final String message;

  @override
  String toString() => 'DocxFormatException: $message';
}

const int _defaultMaxChars = 350000;
const int _defaultMaxBlocks = 2500;

/// Decode a `.docx` archive's bytes into Markdown for in-app viewing.
DocxDocument parseDocxBytes(
  Uint8List bytes, {
  int maxChars = _defaultMaxChars,
  int maxBlocks = _defaultMaxBlocks,
}) {
  if (bytes.length < 4 || bytes[0] != 0x50 || bytes[1] != 0x4B) {
    throw const DocxFormatException('Not a valid ZIP/DOCX container.');
  }

  final Archive archive;
  try {
    archive = ZipDecoder().decodeBytes(bytes);
  } catch (e) {
    throw DocxFormatException('Failed to unpack DOCX archive: $e');
  }

  String? readEntry(String target) {
    final lower = target.toLowerCase();
    for (final file in archive.files) {
      if (!file.isFile) continue;
      if (file.name.toLowerCase() == lower) {
        return utf8.decode(file.content, allowMalformed: true);
      }
    }
    return null;
  }

  final docXml = readEntry('word/document.xml');
  if (docXml == null || docXml.isEmpty) {
    throw const DocxFormatException('Missing word/document.xml in DOCX.');
  }

  final stylesXml = readEntry('word/styles.xml');
  final headingLevels = _parseHeadingStyles(stylesXml);

  final bodyInner = _extractFirstTagInner(docXml, 'w:body') ?? docXml;
  final blocks = _extractTopLevelBodyBlocks(bodyInner);

  final out = StringBuffer();
  var truncated = false;
  var paragraphCount = 0;
  var tableCount = 0;

  for (final block in blocks) {
    if (paragraphCount + tableCount >= maxBlocks || out.length >= maxChars) {
      truncated = true;
      break;
    }

    if (block.tag == 'w:p') {
      final rendered = _renderParagraph(block.xml, headingLevels);
      if (rendered.isNotEmpty) {
        if (out.isNotEmpty) out.write('\n\n');
        out.write(rendered);
        paragraphCount++;
      }
    } else if (block.tag == 'w:tbl') {
      final rendered = _renderTable(block.xml);
      if (rendered.isNotEmpty) {
        if (out.isNotEmpty) out.write('\n\n');
        out.write(rendered);
        tableCount++;
      }
    }
  }

  return DocxDocument(
    markdown: out.toString().trim(),
    truncated: truncated,
    paragraphCount: paragraphCount,
    tableCount: tableCount,
  );
}

class _XmlBlock {
  const _XmlBlock(this.tag, this.xml);
  final String tag;
  final String xml;
}

/// Extract direct `w:p` and `w:tbl` blocks from `<w:body>` (unwrapping `<w:sdt>` containers).
List<_XmlBlock> _extractTopLevelBodyBlocks(String xml) {
  final results = <_XmlBlock>[];
  var i = 0;
  final len = xml.length;

  while (i < len) {
    final lt = xml.indexOf('<', i);
    if (lt < 0) break;
    if (lt + 1 >= len) break;
    final next = xml.codeUnitAt(lt + 1);
    // Skip comments / declarations / closing tags.
    if (next == 0x21 || next == 0x3F || next == 0x2F) {
      final gt = xml.indexOf('>', lt + 1);
      i = gt < 0 ? len : gt + 1;
      continue;
    }

    final tag = _readTagName(xml, lt + 1);
    if (tag == 'w:p' || tag == 'w:tbl') {
      final end = _findMatchingClose(xml, lt, tag);
      if (end > lt) {
        results.add(_XmlBlock(tag, xml.substring(lt, end)));
        i = end;
        continue;
      }
    } else if (tag == 'w:sdt') {
      final end = _findMatchingClose(xml, lt, tag);
      if (end > lt) {
        final content = _extractFirstTagInner(xml.substring(lt, end), 'w:sdtContent');
        if (content != null) {
          results.addAll(_extractTopLevelBodyBlocks(content));
        }
        i = end;
        continue;
      }
    }

    final gt = xml.indexOf('>', lt + 1);
    i = gt < 0 ? len : gt + 1;
  }

  return results;
}

Map<String, int> _parseHeadingStyles(String? stylesXml) {
  final levels = <String, int>{};
  if (stylesXml == null || stylesXml.isEmpty) return levels;

  final styleBlocks = _extractAllTags(stylesXml, 'w:style');
  for (final block in styleBlocks) {
    final styleId = _readAttr(block, 'w:styleId') ?? _readAttr(block, 'styleId');
    if (styleId == null || styleId.isEmpty) continue;

    final nameMatch = RegExp(r'<w:name\b[^>]*w:val="([^"]+)"').firstMatch(block);
    final styleName = nameMatch?.group(1) ?? '';

    final outlineMatch = RegExp(r'<w:outlineLvl\b[^>]*w:val="(\d+)"').firstMatch(block);
    if (outlineMatch != null) {
      final lvl = int.tryParse(outlineMatch.group(1)!) ?? 0;
      if (lvl >= 0 && lvl <= 5) {
        levels[styleId] = lvl + 1;
        continue;
      }
    }

    final inferred = _inferHeadingLevel(styleId) ?? _inferHeadingLevel(styleName);
    if (inferred != null) {
      levels[styleId] = inferred;
    }
  }
  return levels;
}

int? _inferHeadingLevel(String raw) {
  final s = raw.trim().toLowerCase();
  if (s.isEmpty) return null;
  if (s == 'title' || s == '标题') return 1;
  if (s == 'subtitle' || s == '副标题') return 2;
  final m = RegExp(r'^(?:heading|标题)\s*([1-6])$').firstMatch(s);
  if (m != null) return int.tryParse(m.group(1)!);
  final m2 = RegExp(r'^h([1-6])$').firstMatch(s);
  if (m2 != null) return int.tryParse(m2.group(1)!);
  return null;
}

String _renderParagraph(String pXml, Map<String, int> headingLevels) {
  final pPr = _extractFirstTagInner(pXml, 'w:pPr') ?? '';

  int? headingLevel;
  final styleMatch = RegExp(r'<w:pStyle\b[^>]*w:val="([^"]+)"').firstMatch(pPr);
  if (styleMatch != null) {
    final val = styleMatch.group(1)!;
    headingLevel = headingLevels[val] ?? _inferHeadingLevel(val);
  }
  if (headingLevel == null) {
    final outlineMatch = RegExp(r'<w:outlineLvl\b[^>]*w:val="(\d+)"').firstMatch(pPr);
    if (outlineMatch != null) {
      final lvl = int.tryParse(outlineMatch.group(1)!) ?? -1;
      if (lvl >= 0 && lvl <= 5) headingLevel = lvl + 1;
    }
  }

  final isList = headingLevel == null && pPr.contains('<w:numPr');
  var listIndent = 0;
  if (isList) {
    final ilvlMatch = RegExp(r'<w:ilvl\b[^>]*w:val="(\d+)"').firstMatch(pPr);
    listIndent = (int.tryParse(ilvlMatch?.group(1) ?? '0') ?? 0).clamp(0, 4);
  }

  final text = _extractParagraphInlineMarkdown(pXml, allowFormatting: headingLevel == null);
  final trimmed = text.trim();
  if (trimmed.isEmpty) return '';

  if (headingLevel != null) {
    final hashes = '#' * headingLevel.clamp(1, 6);
    return '$hashes $trimmed';
  }
  if (isList) {
    final indent = '  ' * listIndent;
    return '$indent- $trimmed';
  }
  return trimmed;
}

String _extractParagraphInlineMarkdown(String pXml, {required bool allowFormatting}) {
  final runs = _extractAllTags(pXml, 'w:r');
  if (runs.isEmpty) return '';

  final buf = StringBuffer();
  for (final rXml in runs) {
    final rPr = _extractFirstTagInner(rXml, 'w:rPr') ?? '';
    final isBold = allowFormatting && _hasToggleProp(rPr, 'w:b');
    final isItalic = allowFormatting && _hasToggleProp(rPr, 'w:i');
    final isStrike = allowFormatting && _hasToggleProp(rPr, 'w:strike');

    final piece = _extractRunText(rXml);
    if (piece.isEmpty) continue;

    if (!allowFormatting || piece.trim().isEmpty) {
      buf.write(piece);
      continue;
    }

    // Keep leading/trailing whitespace outside emphasis markers for valid Markdown.
    final leading = RegExp(r'^\s*').stringMatch(piece) ?? '';
    final trailing = RegExp(r'\s*$').stringMatch(piece) ?? '';
    final core = piece.substring(leading.length, piece.length - trailing.length);
    if (core.isEmpty) {
      buf.write(piece);
      continue;
    }

    var styled = core;
    if (isBold && isItalic) {
      styled = '***$styled***';
    } else if (isBold) {
      styled = '**$styled**';
    } else if (isItalic) {
      styled = '*$styled*';
    }
    if (isStrike) {
      styled = '~~$styled~~';
    }
    buf.write(leading);
    buf.write(styled);
    buf.write(trailing);
  }

  return buf.toString();
}

bool _hasToggleProp(String rPr, String tag) {
  final m = RegExp('<$tag\\b([^>]*)/?>').firstMatch(rPr);
  if (m == null) return false;
  final attrs = m.group(1) ?? '';
  final val = RegExp(r'w:val="([^"]+)"').firstMatch(attrs)?.group(1)?.toLowerCase();
  if (val == '0' || val == 'false' || val == 'none') return false;
  return true;
}

String _extractRunText(String rXml) {
  final buf = StringBuffer();
  var i = 0;
  final len = rXml.length;

  while (i < len) {
    final lt = rXml.indexOf('<', i);
    if (lt < 0 || lt + 1 >= len) break;
    final tag = _readTagName(rXml, lt + 1);
    if (tag == 'w:t') {
      final gt = rXml.indexOf('>', lt + 1);
      if (gt < 0) break;
      if (rXml.codeUnitAt(gt - 1) == 0x2F) {
        i = gt + 1;
        continue;
      }
      final close = rXml.indexOf('</w:t>', gt + 1);
      if (close < 0) break;
      buf.write(_unescapeXml(rXml.substring(gt + 1, close)));
      i = close + 6;
      continue;
    }
    if (tag == 'w:tab') {
      buf.write('  ');
    } else if (tag == 'w:br' || tag == 'w:cr') {
      buf.write('\n');
    }
    final gt = rXml.indexOf('>', lt + 1);
    i = gt < 0 ? len : gt + 1;
  }

  return buf.toString();
}

String _renderTable(String tblXml) {
  final rowXmls = _extractDirectChildTags(tblXml, 'w:tbl', 'w:tr');
  if (rowXmls.isEmpty) return '';

  final grid = <List<String>>[];
  var maxCols = 0;

  for (final trXml in rowXmls) {
    final cellXmls = _extractDirectChildTags(trXml, 'w:tr', 'w:tc');
    if (cellXmls.isEmpty) continue;
    final row = <String>[];
    for (final tcXml in cellXmls) {
      final paragraphs = _extractAllTags(tcXml, 'w:p');
      final parts = <String>[];
      for (final p in paragraphs) {
        final t = _extractParagraphInlineMarkdown(p, allowFormatting: false)
            .replaceAll('\n', ' ')
            .replaceAll(RegExp(r'\s+'), ' ')
            .trim();
        if (t.isNotEmpty) parts.add(t);
      }
      final cellText = parts.join('<br>').replaceAll('|', r'\|');
      row.add(cellText);
    }
    if (row.length > maxCols) maxCols = row.length;
    grid.add(row);
  }

  if (grid.isEmpty || maxCols == 0) return '';

  final buf = StringBuffer();
  for (var r = 0; r < grid.length; r++) {
    final row = grid[r];
    buf.write('| ');
    for (var c = 0; c < maxCols; c++) {
      buf.write(c < row.length ? row[c] : '');
      buf.write(c + 1 < maxCols ? ' | ' : ' |');
    }
    if (r == 0) {
      buf.write('\n| ');
      for (var c = 0; c < maxCols; c++) {
        buf.write('---');
        buf.write(c + 1 < maxCols ? ' | ' : ' |');
      }
    }
    if (r + 1 < grid.length) buf.write('\n');
  }
  return buf.toString();
}

String _readTagName(String xml, int start) {
  var end = start;
  final len = xml.length;
  while (end < len) {
    final ch = xml.codeUnitAt(end);
    if (ch == 0x20 || ch == 0x09 || ch == 0x0A || ch == 0x0D || ch == 0x2F || ch == 0x3E) {
      break;
    }
    end++;
  }
  return xml.substring(start, end);
}

String? _readAttr(String xml, String attr) {
  final gt = xml.indexOf('>');
  if (gt < 0) return null;
  final openTag = xml.substring(0, gt);
  final m = RegExp('${RegExp.escape(attr)}="([^"]*)"').firstMatch(openTag);
  return m?.group(1);
}

int _findMatchingClose(String xml, int start, String tag) {
  final gt = xml.indexOf('>', start);
  if (gt < 0) return -1;
  if (gt > start && xml.codeUnitAt(gt - 1) == 0x2F) {
    return gt + 1;
  }

  var depth = 1;
  var i = gt + 1;
  final len = xml.length;

  while (i < len && depth > 0) {
    final lt = xml.indexOf('<', i);
    if (lt < 0 || lt + 1 >= len) return -1;
    final isClose = xml.codeUnitAt(lt + 1) == 0x2F;
    final nameStart = isClose ? lt + 2 : lt + 1;
    final name = _readTagName(xml, nameStart);
    final nextGt = xml.indexOf('>', nameStart);
    if (nextGt < 0) return -1;

    if (name == tag) {
      if (isClose) {
        depth--;
        if (depth == 0) return nextGt + 1;
      } else if (xml.codeUnitAt(nextGt - 1) != 0x2F) {
        depth++;
      }
    }
    i = nextGt + 1;
  }
  return -1;
}

String? _extractFirstTagInner(String xml, String tag) {
  var i = 0;
  final len = xml.length;
  while (i < len) {
    final lt = xml.indexOf('<$tag', i);
    if (lt < 0) return null;
    final after = lt + 1 + tag.length;
    if (after >= len) return null;
    final ch = xml.codeUnitAt(after);
    if (ch != 0x20 && ch != 0x09 && ch != 0x0A && ch != 0x0D && ch != 0x2F && ch != 0x3E) {
      i = after;
      continue;
    }
    final gt = xml.indexOf('>', after);
    if (gt < 0) return null;
    if (xml.codeUnitAt(gt - 1) == 0x2F) return '';
    final end = _findMatchingClose(xml, lt, tag);
    if (end < 0) return null;
    final closeLen = tag.length + 3; // </tag>
    return xml.substring(gt + 1, end - closeLen);
  }
  return null;
}

List<String> _extractAllTags(String xml, String tag) {
  final out = <String>[];
  var i = 0;
  final len = xml.length;
  while (i < len) {
    final lt = xml.indexOf('<$tag', i);
    if (lt < 0) break;
    final after = lt + 1 + tag.length;
    if (after >= len) break;
    final ch = xml.codeUnitAt(after);
    if (ch != 0x20 && ch != 0x09 && ch != 0x0A && ch != 0x0D && ch != 0x2F && ch != 0x3E) {
      i = after;
      continue;
    }
    final end = _findMatchingClose(xml, lt, tag);
    if (end <= lt) {
      i = after;
      continue;
    }
    out.add(xml.substring(lt, end));
    i = end;
  }
  return out;
}

List<String> _extractDirectChildTags(String containerXml, String containerTag, String childTag) {
  final inner = _extractFirstTagInner(containerXml, containerTag);
  if (inner == null || inner.isEmpty) return const [];
  final out = <String>[];
  var i = 0;
  final len = inner.length;

  while (i < len) {
    final lt = inner.indexOf('<', i);
    if (lt < 0 || lt + 1 >= len) break;
    final next = inner.codeUnitAt(lt + 1);
    if (next == 0x21 || next == 0x3F || next == 0x2F) {
      final gt = inner.indexOf('>', lt + 1);
      i = gt < 0 ? len : gt + 1;
      continue;
    }
    final name = _readTagName(inner, lt + 1);
    final end = _findMatchingClose(inner, lt, name);
    if (name == childTag && end > lt) {
      out.add(inner.substring(lt, end));
      i = end;
      continue;
    }
    if (end > lt) {
      i = end;
    } else {
      final gt = inner.indexOf('>', lt + 1);
      i = gt < 0 ? len : gt + 1;
    }
  }
  return out;
}

String _unescapeXml(String input) {
  if (!input.contains('&')) return input;
  return input
      .replaceAllMapped(RegExp(r'&#x([0-9a-fA-F]+);'), (m) {
        final code = int.tryParse(m.group(1)!, radix: 16);
        return code != null ? String.fromCharCode(code) : m.group(0)!;
      })
      .replaceAllMapped(RegExp(r'&#(\d+);'), (m) {
        final code = int.tryParse(m.group(1)!);
        return code != null ? String.fromCharCode(code) : m.group(0)!;
      })
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'")
      .replaceAll('&amp;', '&');
}
