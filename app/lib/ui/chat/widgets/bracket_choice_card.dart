import 'package:flutter/material.dart';

import '../../../l10n/l10n.dart';
import '../../theme/app_icons.dart';
import '../../theme/theme.dart';

/// One parsed `[1] Option text` choice inside an assistant Markdown message.
class BracketChoiceOption {
  const BracketChoiceOption({required this.number, required this.text});

  final String number;
  final String text;
}

/// One question group containing 2+ bracketed options.
class BracketChoiceGroup {
  const BracketChoiceGroup({this.title, required this.options, this.isMulti = false});

  final String? title;
  final List<BracketChoiceOption> options;
  final bool isMulti;
}

/// Parsed choice groups together with the cleaned Markdown body (with duplicate
/// `[1] ... / [2] ...` option lines stripped when the interactive card takes over).
class BracketChoiceParseResult {
  const BracketChoiceParseResult({required this.groups, required this.cleanedMarkdown});

  final List<BracketChoiceGroup> groups;
  final String cleanedMarkdown;
}

final _fenceRe = RegExp(r'^\s*(`{3,}|~{3,})');
final _optionRe = RegExp(r'^\s*(?:[-*•+]|\d+[.)])?\s*\[(\d+)\]\s+(.+?)\s*$');
final _multiHintRe = RegExp(r'(?:多选|可复选|select\s+all|multiple|choose\s+all)', caseSensitive: false);
final _dividerRe = RegExp(r'^\s*[-*_]{3,}\s*$');
final _leadingMdRe = RegExp(r'^\s*(?:#{1,6}\s+|>\s+|[-*•+]\s+)');
final _boldWrapRe = RegExp(r'\*\*([^*]+)\*\*');
final _codeWrapRe = RegExp(r'`([^`]+)`');
final _multiBlankRe = RegExp(r'\n{3,}');

String _cleanDisplayText(String raw) {
  var s = raw.trim();
  s = s.replaceAllMapped(_boldWrapRe, (m) => m.group(1) ?? '');
  s = s.replaceAllMapped(_codeWrapRe, (m) => m.group(1) ?? '');
  return s.trim();
}

/// Extracts interactive `[1] ... / [2] ...` choice groups from Markdown text
/// and returns a cleaned Markdown string without the duplicated option lines.
BracketChoiceParseResult parseBracketChoices(String markdown) {
  if (!markdown.contains('[1]') && !markdown.contains('[2]')) {
    return BracketChoiceParseResult(groups: const [], cleanedMarkdown: markdown);
  }
  final lines = markdown.split('\n');
  final groups = <BracketChoiceGroup>[];
  final strippedLineIndices = <int>{};
  var inFence = false;
  String? fenceMarker;

  var i = 0;
  while (i < lines.length) {
    final line = lines[i];
    final fenceMatch = _fenceRe.firstMatch(line);
    if (fenceMatch != null) {
      final marker = fenceMatch.group(1)!;
      if (!inFence) {
        inFence = true;
        fenceMarker = marker[0];
      } else if (fenceMarker == marker[0]) {
        inFence = false;
        fenceMarker = null;
      }
      i++;
      continue;
    }
    if (inFence) {
      i++;
      continue;
    }

    final firstMatch = _optionRe.firstMatch(line);
    if (firstMatch == null) {
      i++;
      continue;
    }

    // Look back up to 3 non-empty lines for a question heading / multi-select hint.
    String? title;
    int? titleLineIndex;
    var isMulti = false;
    var lookback = i - 1;
    var nonEmptySeen = 0;
    while (lookback >= 0 && nonEmptySeen < 3) {
      final prev = lines[lookback].trim();
      if (prev.isNotEmpty) {
        if (_fenceRe.hasMatch(prev) || _dividerRe.hasMatch(prev) || _optionRe.hasMatch(prev)) break;
        nonEmptySeen++;
        if (_multiHintRe.hasMatch(prev)) isMulti = true;
        if (title == null) {
          title = _cleanDisplayText(prev.replaceFirst(_leadingMdRe, ''));
          titleLineIndex = lookback;
        }
      }
      lookback--;
    }

    final options = <BracketChoiceOption>[];
    final groupLineIndices = <int>[];
    while (i < lines.length) {
      final cur = lines[i];
      if (_fenceRe.hasMatch(cur)) break;
      final m = _optionRe.firstMatch(cur);
      if (m != null) {
        options.add(BracketChoiceOption(number: m.group(1)!, text: _cleanDisplayText(m.group(2)!)));
        groupLineIndices.add(i);
        i++;
        continue;
      }
      // Allow a single blank line between options inside the same list.
      if (cur.trim().isEmpty && i + 1 < lines.length && _optionRe.hasMatch(lines[i + 1])) {
        groupLineIndices.add(i);
        i++;
        continue;
      }
      break;
    }

    if (options.length >= 2) {
      groups.add(BracketChoiceGroup(title: title, options: options, isMulti: isMulti));
      strippedLineIndices.addAll(groupLineIndices);
      // If the immediate heading is a short question line, let the card own it too.
      if (titleLineIndex != null && title != null && title.length <= 120) {
        strippedLineIndices.add(titleLineIndex);
      }
    }
  }

  if (groups.isEmpty) {
    return BracketChoiceParseResult(groups: const [], cleanedMarkdown: markdown);
  }

  final kept = <String>[
    for (var idx = 0; idx < lines.length; idx++)
      if (!strippedLineIndices.contains(idx)) lines[idx],
  ];
  final cleaned = kept.join('\n').replaceAll(_multiBlankRe, '\n\n').trim();
  return BracketChoiceParseResult(groups: groups, cleanedMarkdown: cleaned);
}

List<BracketChoiceGroup> parseBracketChoiceGroups(String markdown) => parseBracketChoices(markdown).groups;

/// Native interactive choice card rendered under an unanswered assistant reply
/// containing `[1] ... / [2] ...` options (e.g. Antigravity `ask_question`).
class BracketChoiceCard extends StatefulWidget {
  const BracketChoiceCard({
    super.key,
    required this.groups,
    required this.onSubmit,
    this.onFill,
  });

  final List<BracketChoiceGroup> groups;
  final Future<bool> Function(String text) onSubmit;
  final ValueChanged<String>? onFill;

  @override
  State<BracketChoiceCard> createState() => _BracketChoiceCardState();
}

class _BracketChoiceCardState extends State<BracketChoiceCard> {
  final Map<int, List<BracketChoiceOption>> _selected = {};
  final TextEditingController _noteController = TextEditingController();
  bool _submitting = false;
  bool _submitted = false;

  @override
  void dispose() {
    _noteController.dispose();
    super.dispose();
  }

  void _toggle(int groupIndex, BracketChoiceGroup group, BracketChoiceOption option) {
    if (_submitting || _submitted) return;
    setState(() {
      if (group.isMulti) {
        final current = List<BracketChoiceOption>.from(_selected[groupIndex] ?? const []);
        final existing = current.indexWhere((o) => o.number == option.number);
        if (existing >= 0) {
          current.removeAt(existing);
        } else {
          current.add(option);
        }
        if (current.isEmpty) {
          _selected.remove(groupIndex);
        } else {
          _selected[groupIndex] = current;
        }
      } else {
        final current = _selected[groupIndex];
        if (current != null && current.length == 1 && current.first.number == option.number) {
          _selected.remove(groupIndex);
        } else {
          _selected[groupIndex] = [option];
        }
      }
    });
  }

  int get _answeredGroups => _selected.values.where((v) => v.isNotEmpty).length;

  String _buildPayload() {
    final lines = <String>[];
    for (var idx = 0; idx < widget.groups.length; idx++) {
      final chosen = _selected[idx];
      if (chosen == null || chosen.isEmpty) continue;
      final formatted = chosen.map((c) => '[${c.number}] ${c.text}').join('；');
      if (widget.groups.length > 1) {
        lines.add('问题${idx + 1}：选 $formatted');
      } else {
        lines.add(formatted);
      }
    }
    final note = _noteController.text.trim();
    if (note.isNotEmpty) {
      if (lines.isEmpty) {
        lines.add(note);
      } else {
        lines.add('补充说明：$note');
      }
    }
    return lines.join('\n');
  }

  Future<void> _handleSubmit() async {
    final payload = _buildPayload();
    if (payload.isEmpty || _submitting || _submitted) return;
    setState(() => _submitting = true);
    try {
      final ok = await widget.onSubmit(payload);
      if (!mounted) return;
      setState(() {
        _submitting = false;
        if (ok) _submitted = true;
      });
    } catch (_) {
      if (mounted) setState(() => _submitting = false);
    }
  }

  void _handleFill() {
    final payload = _buildPayload();
    if (payload.isEmpty || widget.onFill == null) return;
    widget.onFill!(payload);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final surface = DshSurfaces.of(context);
    final isEn = AppLocale.isEnglish;
    final noteText = _noteController.text.trim();
    final canSend = _answeredGroups > 0 || noteText.isNotEmpty;
    final total = widget.groups.length;

    final statusText = _submitted
        ? (isEn ? 'Answer sent' : '已发送回答')
        : _answeredGroups > 0
        ? (total > 1
              ? (isEn ? 'Selected $_answeredGroups/$total' : '已选 $_answeredGroups/$total 题')
              : (isEn ? 'Ready to send' : '已选择，可直接提交或补充备注'))
        : (total > 1
              ? (isEn ? 'Tap options below ($total questions)' : '共 $total 题，直接点选下方选项')
              : (isEn ? 'Tap an option below' : '直接点选下方选项'));

    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: surface.card.fill,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.7)),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(AppIcons.selected, size: 16, color: scheme.primary),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      statusText,
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: canSend || _submitted ? scheme.primary : scheme.onSurfaceVariant,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              for (var gIdx = 0; gIdx < widget.groups.length; gIdx++) ...[
                if (gIdx > 0) const SizedBox(height: 12),
                _buildGroup(context, gIdx, widget.groups[gIdx]),
              ],
              const SizedBox(height: 10),
              TextField(
                controller: _noteController,
                enabled: !_submitting && !_submitted,
                minLines: 1,
                maxLines: 3,
                onChanged: (_) => setState(() {}),
                style: theme.textTheme.bodySmall,
                decoration: InputDecoration(
                  isDense: true,
                  hintText: isEn ? 'Optional note or custom reply...' : '可选补充说明（选完可顺手补一句再发）',
                  hintStyle: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant.withValues(alpha: 0.7)),
                  contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                  filled: true,
                  fillColor: scheme.surfaceContainerHighest.withValues(alpha: 0.32),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.55)),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.55)),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  if (widget.onFill != null) ...[
                    OutlinedButton(
                      onPressed: canSend && !_submitting && !_submitted ? _handleFill : null,
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                        visualDensity: VisualDensity.compact,
                      ),
                      child: Text(isEn ? 'Fill input' : '填入输入框'),
                    ),
                    const SizedBox(width: 8),
                  ],
                  Expanded(
                    child: FilledButton(
                      onPressed: canSend && !_submitting && !_submitted ? _handleSubmit : null,
                      style: FilledButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                        visualDensity: VisualDensity.compact,
                      ),
                      child: _submitting
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : Text(_submitted ? (isEn ? 'Sent' : '已提交') : (isEn ? 'Send answer' : '直接提交回答')),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildGroup(BuildContext context, int groupIndex, BracketChoiceGroup group) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final chosen = _selected[groupIndex] ?? const <BracketChoiceOption>[];
    final isEn = AppLocale.isEnglish;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (group.title != null && group.title!.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Text(
              group.isMulti
                  ? '${group.title!} (${isEn ? 'multi-select' : '可多选'})'
                  : group.title!,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        for (var oIdx = 0; oIdx < group.options.length; oIdx++) ...[
          if (oIdx > 0) const SizedBox(height: 6),
          _OptionTile(
            option: group.options[oIdx],
            selected: chosen.any((c) => c.number == group.options[oIdx].number),
            enabled: !_submitting && !_submitted,
            onTap: () => _toggle(groupIndex, group, group.options[oIdx]),
          ),
        ],
      ],
    );
  }
}

class _OptionTile extends StatelessWidget {
  const _OptionTile({
    required this.option,
    required this.selected,
    required this.enabled,
    required this.onTap,
  });

  final BracketChoiceOption option;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final fill = selected
        ? scheme.primaryContainer.withValues(alpha: 0.65)
        : scheme.surfaceContainerHighest.withValues(alpha: 0.4);
    final borderColor = selected ? scheme.primary : scheme.outlineVariant.withValues(alpha: 0.55);

    return Material(
      color: fill,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: borderColor, width: selected ? 1.5 : 1),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: enabled ? onTap : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 24,
                height: 24,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: selected ? scheme.primary : scheme.surface,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: selected ? scheme.primary : scheme.outlineVariant),
                ),
                child: selected
                    ? Icon(Icons.check, size: 15, color: scheme.onPrimary)
                    : Text(
                        option.number,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  option.text,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: selected ? scheme.onPrimaryContainer : scheme.onSurface,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                    height: 1.35,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
