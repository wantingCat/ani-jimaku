import 'package:flutter/material.dart';
import '../../core/theme/kyomi_theme.dart';

/// Renders Yomitan glossary items — handling both legacy plain strings and
/// nested `structured-content` JSON trees used by Jitendex and modern Yomitan dicts.
class StructuredContentView extends StatelessWidget {
  final dynamic item;

  const StructuredContentView({super.key, required this.item});

  @override
  Widget build(BuildContext context) {
    return _buildBlock(item, const TextStyle(
      fontSize: 14.5,
      height: 1.45,
      color: KyomiColors.textPrimary,
      fontFamilyFallback: KyomiTheme.japaneseFontFallback,
    ));
  }

  Widget _buildBlock(dynamic node, TextStyle inheritedStyle) {
    if (node == null) return const SizedBox.shrink();

    if (node is String) {
      final trimmed = node.trim();
      if (trimmed.isEmpty) return const SizedBox.shrink();
      return Text(trimmed, style: inheritedStyle);
    }

    if (node is List) {
      // If all elements are inline-compatible, render as RichText for smooth wrapping
      if (node.every(_isInlineCapable)) {
        final spans = _buildInlineSpans(node, inheritedStyle);
        if (spans.isEmpty) return const SizedBox.shrink();
        return Text.rich(TextSpan(children: spans, style: inheritedStyle));
      }
      final children = <Widget>[];
      for (final child in node) {
        final w = _buildBlock(child, inheritedStyle);
        if (w is! SizedBox) children.add(w);
      }
      if (children.isEmpty) return const SizedBox.shrink();
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: children,
      );
    }

    if (node is Map) {
      final type = node['type']?.toString();
      if (type == 'text') {
        return _buildBlock(node['text'], inheritedStyle);
      }
      if (type == 'structured-content') {
        return _buildBlock(node['content'], inheritedStyle);
      }
      if (type == 'image') {
        final desc = node['description']?.toString() ?? node['title']?.toString();
        if (desc == null || desc.isEmpty) return const SizedBox.shrink();
        return Text('[$desc]', style: inheritedStyle.copyWith(color: KyomiColors.textMuted));
      }

      final tag = (node['tag']?.toString() ?? 'div').toLowerCase();
      final content = node['content'];
      final styleMap = node['style'] is Map ? (node['style'] as Map) : const {};
      final dataMap = node['data'] is Map ? (node['data'] as Map) : const {};
      final nextStyle = _applyCssMap(inheritedStyle, styleMap, dataMap);

      switch (tag) {
        case 'br':
          return const SizedBox(height: 4);

        case 'span':
        case 'a':
        case 'ruby':
          final spans = _buildInlineSpans([node], inheritedStyle);
          if (spans.isEmpty) return const SizedBox.shrink();
          return Text.rich(TextSpan(children: spans, style: inheritedStyle));

        case 'ul':
        case 'ol':
          final items = content is List ? content : (content != null ? [content] : const []);
          final rows = <Widget>[];
          int idx = 1;
          for (final li in items) {
            final liContent = (li is Map && li['tag'] == 'li') ? li['content'] : li;
            final prefix = tag == 'ol' ? '$idx. ' : '• ';
            idx++;
            rows.add(
              Padding(
                padding: const EdgeInsets.only(top: 2, bottom: 2, left: 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      prefix,
                      style: nextStyle.copyWith(
                        color: KyomiColors.textSecondary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Expanded(child: _buildBlock(liContent, nextStyle)),
                  ],
                ),
              ),
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: rows,
          );

        case 'li':
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: _buildBlock(content, nextStyle),
          );

        case 'details':
          final children = content is List ? content : [content];
          dynamic summaryNode;
          final bodyNodes = <dynamic>[];
          for (final c in children) {
            if (c is Map && c['tag'] == 'summary' && summaryNode == null) {
              summaryNode = c['content'];
            } else if (c != null) {
              bodyNodes.add(c);
            }
          }
          return Theme(
            data: ThemeData.dark().copyWith(dividerColor: Colors.transparent),
            child: ExpansionTile(
              tilePadding: EdgeInsets.zero,
              childrenPadding: const EdgeInsets.only(left: 8, bottom: 4),
              dense: true,
              iconColor: KyomiColors.textSecondary,
              collapsedIconColor: KyomiColors.textMuted,
              title: _buildBlock(
                summaryNode ?? 'Examples / Notes',
                nextStyle.copyWith(
                  fontSize: 13,
                  color: KyomiColors.accent,
                  fontWeight: FontWeight.w600,
                ),
              ),
              children: [_buildBlock(bodyNodes, nextStyle)],
            ),
          );

        case 'table':
        case 'tbody':
        case 'thead':
          return Container(
            margin: const EdgeInsets.symmetric(vertical: 4),
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(
              color: const Color(0x18FFFFFF),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: KyomiColors.borderSubtle),
            ),
            child: _buildBlock(content, nextStyle.copyWith(fontSize: 13)),
          );

        case 'tr':
          final cells = content is List ? content : (content != null ? [content] : const []);
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Wrap(
              spacing: 10,
              runSpacing: 4,
              children: [
                for (final cell in cells) _buildBlock(cell, nextStyle),
              ],
            ),
          );

        case 'th':
          return _buildBlock(
            content,
            nextStyle.copyWith(
              fontWeight: FontWeight.w700,
              color: KyomiColors.textSecondary,
            ),
          );

        case 'td':
        case 'div':
        default:
          // Check if Jitendex tag pill (e.g. data.content == 'tag' or tiny pill badge)
          final dataClass = dataMap['content']?.toString() ?? '';
          if (dataClass.contains('tag') || dataClass.contains('code')) {
            return Container(
              margin: const EdgeInsets.only(right: 6, top: 2, bottom: 2),
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
              decoration: BoxDecoration(
                color: KyomiColors.accentSoft,
                borderRadius: BorderRadius.circular(5),
              ),
              child: _buildBlock(
                content,
                nextStyle.copyWith(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: KyomiColors.accent,
                ),
              ),
            );
          }
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 1.5),
            child: _buildBlock(content, nextStyle),
          );
      }
    }

    return Text(node.toString(), style: inheritedStyle);
  }

  bool _isInlineCapable(dynamic node) {
    if (node == null || node is String) return true;
    if (node is List) return node.every(_isInlineCapable);
    if (node is Map) {
      final tag = node['tag']?.toString().toLowerCase();
      return tag == 'span' ||
          tag == 'ruby' ||
          tag == 'rt' ||
          tag == 'rp' ||
          tag == 'a' ||
          tag == 'br';
    }
    return false;
  }

  List<InlineSpan> _buildInlineSpans(dynamic node, TextStyle style) {
    if (node == null) return const [];
    if (node is String) {
      return node.isEmpty ? const [] : [TextSpan(text: node, style: style)];
    }
    if (node is List) {
      final out = <InlineSpan>[];
      for (final child in node) {
        out.addAll(_buildInlineSpans(child, style));
      }
      return out;
    }
    if (node is Map) {
      final tag = (node['tag']?.toString() ?? 'span').toLowerCase();
      if (tag == 'rp') return const [];
      if (tag == 'br') return const [TextSpan(text: '\n')];

      final styleMap = node['style'] is Map ? (node['style'] as Map) : const {};
      final dataMap = node['data'] is Map ? (node['data'] as Map) : const {};
      final nextStyle = _applyCssMap(style, styleMap, dataMap);

      if (tag == 'ruby') {
        final children = node['content'] is List
            ? (node['content'] as List)
            : [node['content']];
        final baseBuf = StringBuffer();
        final rtBuf = StringBuffer();
        for (final c in children) {
          if (c is String) {
            baseBuf.write(c);
          } else if (c is Map && c['tag'] == 'rt') {
            rtBuf.write(_flattenText(c['content']));
          } else if (c is Map && c['tag'] != 'rp') {
            baseBuf.write(_flattenText(c['content']));
          }
        }
        final baseStr = baseBuf.toString();
        final rtStr = rtBuf.toString();
        if (rtStr.isEmpty) {
          return [TextSpan(text: baseStr, style: nextStyle)];
        }
        return [
          WidgetSpan(
            alignment: PlaceholderAlignment.baseline,
            baseline: TextBaseline.alphabetic,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  rtStr,
                  style: nextStyle.copyWith(
                    fontSize: (nextStyle.fontSize ?? 14) * 0.62,
                    color: KyomiColors.textSecondary,
                    height: 1.0,
                  ),
                ),
                Text(baseStr, style: nextStyle.copyWith(height: 1.15)),
              ],
            ),
          ),
        ];
      }

      return _buildInlineSpans(node['content'], nextStyle);
    }
    return [TextSpan(text: node.toString(), style: style)];
  }

  String _flattenText(dynamic node) {
    if (node == null) return '';
    if (node is String) return node;
    if (node is List) return node.map(_flattenText).join();
    if (node is Map) return _flattenText(node['content']);
    return node.toString();
  }

  TextStyle _applyCssMap(TextStyle base, Map styleMap, Map dataMap) {
    TextStyle out = base;
    final fw = styleMap['fontWeight']?.toString();
    if (fw == 'bold' || fw == '700' || fw == '600') {
      out = out.copyWith(fontWeight: FontWeight.w700);
    }
    final fs = styleMap['fontStyle']?.toString();
    if (fs == 'italic') {
      out = out.copyWith(fontStyle: FontStyle.italic);
    }
    final fontSizeStr = styleMap['fontSize']?.toString() ?? '';
    if (fontSizeStr.endsWith('%')) {
      final pct = double.tryParse(fontSizeStr.replaceAll('%', ''));
      if (pct != null) {
        out = out.copyWith(fontSize: ((base.fontSize ?? 14.5) * pct / 100.0).clamp(10.5, 22.0));
      }
    } else if (fontSizeStr.endsWith('em')) {
      final em = double.tryParse(fontSizeStr.replaceAll('em', ''));
      if (em != null) {
        out = out.copyWith(fontSize: ((base.fontSize ?? 14.5) * em).clamp(10.5, 22.0));
      }
    }
    final dataClass = dataMap['content']?.toString() ?? '';
    if (dataClass.contains('example') || dataClass.contains('note')) {
      out = out.copyWith(color: KyomiColors.textSecondary);
    }
    return out;
  }
}
