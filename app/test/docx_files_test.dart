import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:dsh_app/state/docx_files.dart';
import 'package:dsh_app/ui/chat/artifact_preview.dart';
import 'package:flutter_test/flutter_test.dart';

Uint8List _makeDocx({required String documentXml, String? stylesXml}) {
  final archive = Archive();
  final docBytes = utf8.encode(documentXml);
  archive.addFile(ArchiveFile('word/document.xml', docBytes.length, docBytes));
  if (stylesXml != null) {
    final styleBytes = utf8.encode(stylesXml);
    archive.addFile(ArchiveFile('word/styles.xml', styleBytes.length, styleBytes));
  }
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

void main() {
  test('previewModeOf routes .docx to built-in PreviewMode.docx even without officeToPdf', () {
    expect(previewModeOf('/tmp/report.docx', officeToPdf: false), PreviewMode.docx);
    expect(previewModeOf('/tmp/report.docx', officeToPdf: true), PreviewMode.docx);
    expect(previewModeOf('/tmp/legacy.doc', officeToPdf: false), PreviewMode.unsupported);
    expect(previewModeOf('/tmp/legacy.doc', officeToPdf: true), PreviewMode.office);
  });

  test('parseDocxBytes converts headings, formatting, lists, and tables to Markdown', () {
    const stylesXml = '''
<w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
  <w:style w:type="paragraph" w:styleId="a1">
    <w:name w:val="heading 1"/>
    <w:pPr><w:outlineLvl w:val="0"/></w:pPr>
  </w:style>
</w:styles>
''';
    const docXml = '''
<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
  <w:body>
    <w:p>
      <w:pPr><w:pStyle w:val="a1"/></w:pPr>
      <w:r><w:t>项目验收报告</w:t></w:r>
    </w:p>
    <w:p>
      <w:r><w:t>这是</w:t></w:r>
      <w:r><w:rPr><w:b/></w:rPr><w:t>重要</w:t></w:r>
      <w:r><w:t>说明 &amp; 备注。</w:t></w:r>
    </w:p>
    <w:p>
      <w:pPr><w:numPr><w:ilvl w:val="0"/><w:numId w:val="1"/></w:numPr></w:pPr>
      <w:r><w:t>第一项要点</w:t></w:r>
    </w:p>
    <w:tbl>
      <w:tr>
        <w:tc><w:p><w:r><w:t>指标</w:t></w:r></w:p></w:tc>
        <w:tc><w:p><w:r><w:t>结果</w:t></w:r></w:p></w:tc>
      </w:tr>
      <w:tr>
        <w:tc><w:p><w:r><w:t>耗时</w:t></w:r></w:p></w:tc>
        <w:tc><w:p><w:r><w:t>12ms</w:t></w:r></w:p></w:tc>
      </w:tr>
    </w:tbl>
  </w:body>
</w:document>
''';

    final doc = parseDocxBytes(_makeDocx(documentXml: docXml, stylesXml: stylesXml));
    expect(doc.paragraphCount, 3);
    expect(doc.tableCount, 1);
    expect(doc.markdown, contains('# 项目验收报告'));
    expect(doc.markdown, contains('这是**重要**说明 & 备注。'));
    expect(doc.markdown, contains('- 第一项要点'));
    expect(doc.markdown, contains('| 指标 | 结果 |'));
    expect(doc.markdown, contains('| 耗时 | 12ms |'));
  });

  test('parseDocxBytes rejects non-ZIP bytes with DocxFormatException', () {
    expect(() => parseDocxBytes(Uint8List.fromList([1, 2, 3, 4])), throwsA(isA<DocxFormatException>()));
  });
}
