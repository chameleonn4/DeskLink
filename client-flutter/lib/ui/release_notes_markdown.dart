import 'package:cupertino_ui/cupertino_ui.dart';

import '../theme/apple_tokens.dart';

/// 面向 GitHub Release 更新说明的轻量原生 Cupertino Markdown 富文本渲染器
/// - 完整解析多级标题（# ~ ####）、无序/有序及嵌套列表、分隔线、引用块、围栏代码块
/// - 支持行内 **粗体**（含嵌套 `行内代码`）、*斜体*、~~删除线~~、`行内代码` 与 [链接](url)
/// - 零第三方依赖，严格对齐 AppleTokens 深浅色高对比语义与超椭圆圆角规范
class ReleaseNotesMarkdownView extends StatelessWidget {
  const ReleaseNotesMarkdownView({
    super.key,
    required this.markdown,
  });

  final String markdown;

  @override
  Widget build(BuildContext context) {
    final blocks = _parseBlocks(markdown);
    if (blocks.isEmpty) {
      return const SizedBox.shrink();
    }

    final labelColor = AppleTokens.label(context);
    final subColor = AppleTokens.label2(context);
    final accentColor = AppleTokens.accentText(context);
    final fillColor = AppleTokens.fill2(context);
    final sepColor = AppleTokens.separator(context);

    final baseStyle = TextStyle(
      fontSize: 12.5,
      height: 1.55,
      color: subColor,
    );

    final children = <Widget>[];
    for (var i = 0; i < blocks.length; i++) {
      final block = blocks[i];
      final isFirst = i == 0;
      switch (block) {
        case _HeadingBlock(:final level, :final text):
          final fontSize = switch (level) {
            1 => 15.0,
            2 => 14.0,
            3 => 13.0,
            _ => 12.5,
          };
          children.add(
            Padding(
              padding: EdgeInsets.only(
                top: isFirst ? 0 : (level <= 2 ? 10 : 8),
                bottom: 4,
              ),
              child: Text.rich(
                TextSpan(
                  children: _parseInlineSpans(
                    text,
                    baseStyle: TextStyle(
                      fontSize: fontSize,
                      height: 1.38,
                      fontWeight: FontWeight.w700,
                      color: labelColor,
                    ),
                    boldColor: labelColor,
                    accentColor: accentColor,
                    codeBg: fillColor,
                  ),
                ),
              ),
            ),
          );
        case _ListItemBlock(:final indentLevel, :final marker, :final text):
          final leftPad = indentLevel * 14.0;
          final isNested = indentLevel > 0;
          children.add(
            Padding(
              padding: EdgeInsets.only(
                left: leftPad,
                top: isFirst ? 0 : 2.5,
                bottom: 2.5,
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: marker != null ? 18 : 13,
                    child: Padding(
                      padding: EdgeInsets.only(top: marker != null ? 0 : 1),
                      child: Text(
                        marker ?? (isNested ? '◦' : '•'),
                        style: TextStyle(
                          fontSize: marker != null ? 12.0 : (isNested ? 12.0 : 13.0),
                          height: 1.45,
                          fontWeight: FontWeight.w700,
                          color: isNested ? subColor : accentColor,
                        ),
                      ),
                    ),
                  ),
                  Expanded(
                    child: Text.rich(
                      TextSpan(
                        children: _parseInlineSpans(
                          text,
                          baseStyle: baseStyle,
                          boldColor: labelColor,
                          accentColor: accentColor,
                          codeBg: fillColor,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        case _QuoteBlock(:final text):
          children.add(
            Padding(
              padding: EdgeInsets.symmetric(vertical: isFirst ? 2 : 5),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: fillColor.withValues(alpha: 0.55),
                  border: Border(
                    left: BorderSide(color: accentColor, width: 2.5),
                  ),
                ),
                child: Text.rich(
                  TextSpan(
                    children: _parseInlineSpans(
                      text,
                      baseStyle: baseStyle.copyWith(color: labelColor),
                      boldColor: labelColor,
                      accentColor: accentColor,
                      codeBg: fillColor,
                    ),
                  ),
                ),
              ),
            ),
          );
        case _CodeBlock(:final code):
          children.add(
            Padding(
              padding: EdgeInsets.symmetric(vertical: isFirst ? 2 : 5),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                decoration: AppleTokens.superellipseDecoration(
                  radius: 8,
                  color: fillColor,
                ),
                child: Text(
                  code,
                  style: TextStyle(
                    fontFamily: 'Consolas',
                    fontFamilyFallback: const ['SF Mono', 'Menlo', 'monospace'],
                    fontSize: 11.5,
                    height: 1.45,
                    color: labelColor,
                  ),
                ),
              ),
            ),
          );
        case _DividerBlock():
          children.add(
            Container(
              margin: const EdgeInsets.symmetric(vertical: 8),
              height: 0.5,
              color: sepColor,
            ),
          );
        case _ParagraphBlock(:final text):
          children.add(
            Padding(
              padding: EdgeInsets.only(top: isFirst ? 0 : 4, bottom: 3),
              child: Text.rich(
                TextSpan(
                  children: _parseInlineSpans(
                    text,
                    baseStyle: baseStyle,
                    boldColor: labelColor,
                    accentColor: accentColor,
                    codeBg: fillColor,
                  ),
                ),
              ),
            ),
          );
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: children,
    );
  }
}

sealed class _MdBlock {
  const _MdBlock();
}

class _HeadingBlock extends _MdBlock {
  const _HeadingBlock(this.level, this.text);
  final int level;
  final String text;
}

class _ListItemBlock extends _MdBlock {
  const _ListItemBlock({
    required this.indentLevel,
    required this.text,
    this.marker,
  });
  final int indentLevel;
  final String text;
  final String? marker;
}

class _QuoteBlock extends _MdBlock {
  const _QuoteBlock(this.text);
  final String text;
}

class _CodeBlock extends _MdBlock {
  const _CodeBlock(this.code);
  final String code;
}

class _DividerBlock extends _MdBlock {
  const _DividerBlock();
}

class _ParagraphBlock extends _MdBlock {
  const _ParagraphBlock(this.text);
  final String text;
}

final RegExp _headingRe = RegExp(r'^(#{1,6})\s+(.+?)\s*#*$');
final RegExp _dividerRe = RegExp(r'^(\s*[-*_]\s*){3,}$');
final RegExp _unorderedRe = RegExp(r'^(\s*)[-*+]\s+(.+)$');
final RegExp _orderedRe = RegExp(r'^(\s*)(\d+\.)\s+(.+)$');
final RegExp _quoteRe = RegExp(r'^\s*>\s?(.*)$');

List<_MdBlock> _parseBlocks(String raw) {
  final normalized = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  final lines = normalized.split('\n');
  final blocks = <_MdBlock>[];

  var i = 0;
  while (i < lines.length) {
    final line = lines[i];
    final trimmed = line.trim();

    if (trimmed.isEmpty) {
      i++;
      continue;
    }

    // 围栏代码块 ```
    if (trimmed.startsWith('```')) {
      final codeLines = <String>[];
      i++;
      while (i < lines.length && !lines[i].trim().startsWith('```')) {
        codeLines.add(lines[i]);
        i++;
      }
      if (i < lines.length) i++;
      blocks.add(_CodeBlock(codeLines.join('\n')));
      continue;
    }

    // 标题 # / ## / ###
    final headingMatch = _headingRe.firstMatch(trimmed);
    if (headingMatch != null) {
      blocks.add(
        _HeadingBlock(
          headingMatch.group(1)!.length,
          headingMatch.group(2)!.trim(),
        ),
      );
      i++;
      continue;
    }

    // 水平分割线 --- / ***
    if (_dividerRe.hasMatch(trimmed)) {
      blocks.add(const _DividerBlock());
      i++;
      continue;
    }

    // 引用块 >
    final quoteMatch = _quoteRe.firstMatch(line);
    if (quoteMatch != null) {
      final quoteLines = <String>[quoteMatch.group(1)!.trim()];
      i++;
      while (i < lines.length) {
        final next = _quoteRe.firstMatch(lines[i]);
        if (next == null) break;
        quoteLines.add(next.group(1)!.trim());
        i++;
      }
      blocks.add(_QuoteBlock(quoteLines.where((s) => s.isNotEmpty).join('\n')));
      continue;
    }

    // 无序列表 - / * / +（支持两空格缩进嵌套）
    final ulMatch = _unorderedRe.firstMatch(line);
    if (ulMatch != null) {
      final spaces = ulMatch.group(1)!.replaceAll('\t', '  ').length;
      blocks.add(
        _ListItemBlock(
          indentLevel: (spaces ~/ 2).clamp(0, 3),
          text: ulMatch.group(2)!.trim(),
        ),
      );
      i++;
      continue;
    }

    // 有序列表 1. / 2.
    final olMatch = _orderedRe.firstMatch(line);
    if (olMatch != null) {
      final spaces = olMatch.group(1)!.replaceAll('\t', '  ').length;
      blocks.add(
        _ListItemBlock(
          indentLevel: (spaces ~/ 2).clamp(0, 3),
          marker: olMatch.group(2)!,
          text: olMatch.group(3)!.trim(),
        ),
      );
      i++;
      continue;
    }

    // 普通段落：连续非特殊行合并为一段
    final paraLines = <String>[trimmed];
    i++;
    while (i < lines.length) {
      final nextRaw = lines[i];
      final nextTrim = nextRaw.trim();
      if (nextTrim.isEmpty ||
          nextTrim.startsWith('```') ||
          _headingRe.hasMatch(nextTrim) ||
          _dividerRe.hasMatch(nextTrim) ||
          _quoteRe.hasMatch(nextRaw) ||
          _unorderedRe.hasMatch(nextRaw) ||
          _orderedRe.hasMatch(nextRaw)) {
        break;
      }
      paraLines.add(nextTrim);
      i++;
    }
    blocks.add(_ParagraphBlock(paraLines.join(' ')));
  }

  return blocks;
}

/// 递归行内解析器：支持 `code`、**bold**（含嵌套 `code`）、*italic*、~~strike~~、[label](url)
List<InlineSpan> _parseInlineSpans(
  String text, {
  required TextStyle baseStyle,
  required Color boldColor,
  required Color accentColor,
  required Color codeBg,
}) {
  final spans = <InlineSpan>[];
  final buffer = StringBuffer();

  void flushText() {
    if (buffer.isEmpty) return;
    spans.add(TextSpan(text: buffer.toString(), style: baseStyle));
    buffer.clear();
  }

  var i = 0;
  while (i < text.length) {
    // 1. 行内代码 `code`
    if (text[i] == '`') {
      final end = text.indexOf('`', i + 1);
      if (end > i + 1) {
        flushText();
        final codeText = text.substring(i + 1, end);
        spans.add(
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: Container(
              margin: const EdgeInsets.symmetric(horizontal: 2),
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
              decoration: AppleTokens.superellipseDecoration(
                radius: 5,
                color: codeBg,
              ),
              child: Text(
                codeText,
                style: TextStyle(
                  fontFamily: 'Consolas',
                  fontFamilyFallback: const ['SF Mono', 'Menlo', 'monospace'],
                  fontSize: (baseStyle.fontSize ?? 12.5) - 1.0,
                  height: 1.25,
                  fontWeight: FontWeight.w600,
                  color: boldColor,
                ),
              ),
            ),
          ),
        );
        i = end + 1;
        continue;
      }
    }

    // 2. 粗体 **text** 或 __text__（支持内部嵌套 `code`）
    if (i + 1 < text.length &&
        ((text[i] == '*' && text[i + 1] == '*') ||
            (text[i] == '_' && text[i + 1] == '_'))) {
      final delim = text.substring(i, i + 2);
      final end = text.indexOf(delim, i + 2);
      if (end > i + 2) {
        flushText();
        final inner = text.substring(i + 2, end);
        spans.addAll(
          _parseInlineSpans(
            inner,
            baseStyle: baseStyle.copyWith(
              fontWeight: FontWeight.w700,
              color: boldColor,
            ),
            boldColor: boldColor,
            accentColor: accentColor,
            codeBg: codeBg,
          ),
        );
        i = end + 2;
        continue;
      }
    }

    // 3. 删除线 ~~text~~
    if (i + 1 < text.length && text[i] == '~' && text[i + 1] == '~') {
      final end = text.indexOf('~~', i + 2);
      if (end > i + 2) {
        flushText();
        final inner = text.substring(i + 2, end);
        spans.addAll(
          _parseInlineSpans(
            inner,
            baseStyle: baseStyle.copyWith(
              decoration: TextDecoration.lineThrough,
            ),
            boldColor: boldColor,
            accentColor: accentColor,
            codeBg: codeBg,
          ),
        );
        i = end + 2;
        continue;
      }
    }

    // 4. 链接 [label](url)
    if (text[i] == '[') {
      final closeBracket = text.indexOf(']', i + 1);
      if (closeBracket > i + 1 &&
          closeBracket + 1 < text.length &&
          text[closeBracket + 1] == '(') {
        final closeParen = text.indexOf(')', closeBracket + 2);
        if (closeParen > closeBracket + 2) {
          flushText();
          final label = text.substring(i + 1, closeBracket);
          spans.add(
            TextSpan(
              text: label,
              style: baseStyle.copyWith(
                color: accentColor,
                fontWeight: FontWeight.w600,
              ),
            ),
          );
          i = closeParen + 1;
          continue;
        }
      }
    }

    // 5. 斜体 *text*
    if (text[i] == '*') {
      final end = text.indexOf('*', i + 1);
      if (end > i + 1) {
        flushText();
        final inner = text.substring(i + 1, end);
        spans.addAll(
          _parseInlineSpans(
            inner,
            baseStyle: baseStyle.copyWith(fontStyle: FontStyle.italic),
            boldColor: boldColor,
            accentColor: accentColor,
            codeBg: codeBg,
          ),
        );
        i = end + 1;
        continue;
      }
    }

    buffer.write(text[i]);
    i++;
  }

  flushText();
  return spans;
}
