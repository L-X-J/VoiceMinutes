part of 'exports.dart';

/// Convert a document locally. Never resolve image sources, links, HTML,
/// embedded objects or styles. Image alternatives and link labels are text.
String markdownToPlainText(String source) {
  final out = StringBuffer();
  for (final block in _markdownBlocks(source)) {
    if (out.isNotEmpty) {
      out.write(block.kind == ExportStyle.item ? '\n' : '\n\n');
    }
    out.write(block.value);
  }
  return out.toString();
}

String _inline(md.Node root) {
  final text = StringBuffer();
  final pending = [root];
  while (pending.isNotEmpty) {
    final node = pending.removeLast();
    if (node is! md.Element) {
      text.write(node.textContent);
      continue;
    }
    switch (node.tag) {
      case 'br':
        text.writeln();
      case 'input':
        text.write(node.attributes.containsKey('checked') ? '[x] ' : '[ ] ');
      case 'img':
        text.write(node.attributes['alt'] ?? '');
      default:
        pending.addAll((node.children ?? const <md.Node>[]).reversed);
    }
  }
  return text.toString();
}

String _printable(String value) => value.replaceAll(
  RegExp(
    r'[\x00-\x08\x0b\x0c\x0e-\x1f\ud800-\udfff\ufffe\uffff]',
    unicode: true,
  ),
  '\uFFFD',
);

List<_Block> _markdownBlocks(String source) {
  final nodes = md.Document(
    extensionSet: md.ExtensionSet.gitHubFlavored,
    encodeHtml: false,
  ).parse(_printable(source));
  final blocks = <_Block>[];

  void visit(
    List<md.Node> nodes, {
    int depth = 0,
    bool quote = false,
    String marker = '',
  }) {
    final inline = StringBuffer();
    void flush() {
      final text = inline.toString().trim();
      inline.clear();
      if (text.isEmpty) return;
      if (depth > 0) {
        blocks.add(
          _Block(
            ExportStyle.item,
            '${'    ' * (depth - 1)}$marker$text',
            level: depth,
          ),
        );
        marker = '';
      } else {
        blocks.add(_Block(quote ? ExportStyle.quote : ExportStyle.body, text));
      }
    }

    for (final node in nodes) {
      if (node is! md.Element) {
        inline.write(node.textContent);
        continue;
      }
      final children = node.children ?? const <md.Node>[];
      switch (node.tag) {
        case 'ol' || 'ul':
          flush();
          var index = int.tryParse(node.attributes['start'] ?? '') ?? 1;
          for (final item in children.whereType<md.Element>()) {
            visit(
              item.children ?? const [],
              depth: depth + 1,
              quote: quote,
              marker: node.tag == 'ol' ? '${index++}. ' : '• ',
            );
          }
        case 'blockquote' || 'section':
          flush();
          visit(
            children,
            depth: depth,
            quote: quote || node.tag == 'blockquote',
          );
        case 'table':
          flush();
          final rows = List<List<String>>.unmodifiable([
            for (final group in children.whereType<md.Element>())
              for (final row in group.children!.whereType<md.Element>())
                List<String>.unmodifiable(row.children!.map(_inline)),
          ]);
          if (rows.isNotEmpty && rows.first.isNotEmpty) {
            blocks.add(
              _Block(
                ExportStyle.table,
                rows.map((r) => r.join('\t')).join('\n'),
                rows: rows,
              ),
            );
          }
        case 'pre':
          flush();
          blocks.add(
            _Block(
              ExportStyle.code,
              node.textContent.replaceFirst(RegExp(r'\n$'), ''),
            ),
          );
        case 'hr':
          flush();
          blocks.add(const _Block(ExportStyle.meta, '————'));
        case 'h1' || 'h2' || 'h3' || 'h4' || 'h5' || 'h6':
          flush();
          blocks.add(
            _Block(
              ExportStyle.heading,
              _inline(node),
              level: int.parse(node.tag[1]),
            ),
          );
        case 'p':
          flush();
          inline.write(_inline(node));
          flush();
        default:
          // Tight list items mix inline siblings and nested block elements.
          inline.write(_inline(node));
      }
    }
    flush();
  }

  visit(nodes);
  return blocks;
}

/// Keep columns legible on A4. Carry the first column into subsequent bands
/// so a row can still be identified without reading across two pages.
Iterable<List<List<String>>> _bands(List<List<String>> rows) sync* {
  const width = 7;
  if (rows.first.length <= width) {
    yield rows;
    return;
  }
  for (var start = 1; start < rows.first.length; start += width - 1) {
    yield [
      for (final row in rows) [row.first, ...row.skip(start).take(width - 1)],
    ];
  }
}

/// pw.Table paginates *between* rows only. Split oversized cells into
/// continuation rows before layout. Bound both explicit newlines and wrapped
/// lines, including when a table header is itself larger than a page.
Iterable<List<String>> _pdfRows(List<List<String>> rows) sync* {
  final columns = rows.first.length;
  final perLine = (48 ~/ columns) - 1;
  final limit = perLine * 10;
  for (final row in rows) {
    final cells = [for (final cell in row) cell.runes.iterator];
    var more = false;
    do {
      more = false;
      final part = <String>[];
      for (final cell in cells) {
        final chunk = StringBuffer();
        var n = 0;
        while (cell.moveNext()) {
          chunk.writeCharCode(cell.current);
          n += cell.current == 10 ? perLine : 1;
          if (n >= limit) {
            more = true;
            break;
          }
        }
        part.add(chunk.toString());
      }
      if (part.any((s) => s.isNotEmpty) || row.every((s) => s.isEmpty)) {
        yield part;
      }
    } while (more);
  }
}
