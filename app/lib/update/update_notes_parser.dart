import 'dart:convert';

/// Semantic category for a section inside release notes.
enum UpdateNoteCategory {
  added,
  changed,
  fixed,
  removed,
  security,
  other,
}

/// A parsed release note section with a category, heading title, and bullet items.
class UpdateNoteSection {
  final UpdateNoteCategory category;
  final String title;
  final List<String> items;

  const UpdateNoteSection({
    required this.category,
    required this.title,
    required this.items,
  });
}

/// Structured representation of markdown release notes.
class ParsedUpdateNotes {
  final List<String> introLines;
  final List<UpdateNoteSection> sections;
  final List<String> footnotes;

  const ParsedUpdateNotes({
    required this.introLines,
    required this.sections,
    required this.footnotes,
  });

  bool get isEmpty => introLines.isEmpty && sections.isEmpty && footnotes.isEmpty;
}

/// Parses markdown release notes into categorized sections (新增 / 更改 / 修复 / 移除 / etc.)
/// so [UpdateDialog] can render each section with a prominent icon and clean typography.
ParsedUpdateNotes parseUpdateNotes(String markdown) {
  final trimmed = markdown.trim();
  if (trimmed.isEmpty) {
    return const ParsedUpdateNotes(introLines: [], sections: [], footnotes: []);
  }

  final lines = const LineSplitter().convert(trimmed);
  final introLines = <String>[];
  final footnotes = <String>[];
  final sections = <_MutableSection>[];
  _MutableSection? currentSection;

  final headingPattern = RegExp(r'^(#{1,6})\s+(.+)$');
  final bulletPattern = RegExp(r'^\s*[-*•]\s+(.+)$');

  for (final rawLine in lines) {
    final line = rawLine.trim();
    if (line.isEmpty) {
      continue;
    }

    if (line.startsWith('>')) {
      final quoteText = line.replaceFirst(RegExp(r'^>\s*'), '').trim();
      if (quoteText.isNotEmpty) {
        footnotes.add(quoteText);
      }
      continue;
    }

    final headingMatch = headingPattern.firstMatch(line);
    if (headingMatch != null) {
      final level = headingMatch.group(1)!.length;
      final headingText = _stripLeadingEmoji(headingMatch.group(2)!.trim());
      final category = classifyNoteHeading(headingText);

      // Skip top-level banner titles like `## LocalSend + Tailscale Discovery` when they
      // do not name a change category.
      if (level <= 2 && category == UpdateNoteCategory.other && sections.isEmpty) {
        continue;
      }

      currentSection = _MutableSection(category: category, title: headingText);
      sections.add(currentSection);
      continue;
    }

    final bulletMatch = bulletPattern.firstMatch(rawLine);
    if (bulletMatch != null) {
      final itemText = bulletMatch.group(1)!.trim();
      if (itemText.isEmpty) {
        continue;
      }

      if (currentSection == null) {
        final inferred = _inferCategoryFromBullet(itemText);
        if (inferred != null) {
          final existing = sections.where((s) => s.category == inferred.category).firstOrNull;
          if (existing != null) {
            existing.items.add(inferred.cleanedText);
          } else {
            sections.add(
              _MutableSection(
                category: inferred.category,
                title: inferred.defaultTitle,
                items: [inferred.cleanedText],
              ),
            );
          }
          continue;
        }
        currentSection = _MutableSection(category: UpdateNoteCategory.other, title: '');
        sections.add(currentSection);
      }

      currentSection.items.add(itemText);
      continue;
    }

    // Continuation or plain text line.
    if (currentSection != null && currentSection.items.isNotEmpty && rawLine.startsWith('  ')) {
      currentSection.items[currentSection.items.length - 1] = '${currentSection.items.last} $line';
    } else if (currentSection != null) {
      currentSection.items.add(line);
    } else {
      introLines.add(line);
    }
  }

  final nonEmptySections = sections
      .where((s) => s.items.isNotEmpty)
      .map(
        (s) => UpdateNoteSection(
          category: s.category,
          title: s.title,
          items: List.unmodifiable(s.items),
        ),
      )
      .toList();

  return ParsedUpdateNotes(
    introLines: List.unmodifiable(introLines),
    sections: List.unmodifiable(nonEmptySections),
    footnotes: List.unmodifiable(footnotes),
  );
}

/// Maps a markdown section heading (English or Chinese) to an [UpdateNoteCategory].
UpdateNoteCategory classifyNoteHeading(String heading) {
  final lower = heading.toLowerCase().trim();

  if (_matchesAny(lower, const ['新增', '新功能', '特性', 'added', 'new', 'feature', 'features', 'highlights', '亮点'])) {
    return UpdateNoteCategory.added;
  }
  if (_matchesAny(lower, const ['移除', '删除', '废弃', '弃用', 'removed', 'remove', 'deleted', 'deprecated'])) {
    return UpdateNoteCategory.removed;
  }
  if (_matchesAny(lower, const ['修复', '修正', '问题修复', 'fixed', 'fix', 'fixes', 'bugfix', 'bug fixes'])) {
    return UpdateNoteCategory.fixed;
  }
  if (_matchesAny(lower, const [
    '更改',
    '变更',
    '调整',
    '优化',
    '改进',
    '更新',
    'changed',
    'change',
    'changes',
    'improved',
    'improvements',
    'updated',
    'refactor',
  ])) {
    return UpdateNoteCategory.changed;
  }
  if (_matchesAny(lower, const ['安全', 'security'])) {
    return UpdateNoteCategory.security;
  }
  return UpdateNoteCategory.other;
}

bool _matchesAny(String value, List<String> keywords) {
  for (final keyword in keywords) {
    if (value == keyword || value.startsWith('$keyword ') || value.contains(keyword)) {
      return true;
    }
  }
  return false;
}

String _stripLeadingEmoji(String text) {
  // Remove leading decorative symbols/emojis so the dialog renders consistent Material icons.
  return text.replaceFirst(RegExp(r'^[^\p{L}\p{N}]+', unicode: true), '').trim();
}

({UpdateNoteCategory category, String defaultTitle, String cleanedText})? _inferCategoryFromBullet(String text) {
  final match = RegExp(
    r'^(feat|add|added|fix|fixed|remove|removed|change|changed|refactor|perf|security)(?:\([^)]*\))?:\s*(.+)$',
    caseSensitive: false,
  ).firstMatch(text);
  if (match == null) {
    return null;
  }
  final prefix = match.group(1)!.toLowerCase();
  final body = match.group(2)!.trim();
  return switch (prefix) {
    'feat' || 'add' || 'added' => (category: UpdateNoteCategory.added, defaultTitle: 'Added', cleanedText: body),
    'remove' || 'removed' => (category: UpdateNoteCategory.removed, defaultTitle: 'Removed', cleanedText: body),
    'fix' || 'fixed' => (category: UpdateNoteCategory.fixed, defaultTitle: 'Fixed', cleanedText: body),
    'security' => (category: UpdateNoteCategory.security, defaultTitle: 'Security', cleanedText: body),
    _ => (category: UpdateNoteCategory.changed, defaultTitle: 'Changed', cleanedText: body),
  };
}

class _MutableSection {
  final UpdateNoteCategory category;
  final String title;
  final List<String> items;

  _MutableSection({
    required this.category,
    required this.title,
    List<String>? items,
  }) : items = items ?? [];
}
