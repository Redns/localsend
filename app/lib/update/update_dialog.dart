import 'dart:async';

import 'package:flutter/material.dart';
import 'package:localsend_app/config/theme.dart';
import 'package:localsend_app/provider/settings_provider.dart';
import 'package:localsend_app/update/update_models.dart';
import 'package:localsend_app/update/update_notes_parser.dart';
import 'package:localsend_app/update/update_service.dart';
import 'package:localsend_app/update/update_strings.dart';
import 'package:localsend_app/util/native/platform_check.dart';
import 'package:refena_flutter/refena_flutter.dart';

/// Modal dialog presenting the latest version, categorized release notes with
/// prominent section icons, download progress, and installation actions.
class UpdateDialog extends StatelessWidget {
  static bool _isOpen = false;

  const UpdateDialog({super.key});

  static Future<void> open(BuildContext context) async {
    if (_isOpen || !context.mounted) {
      return;
    }
    _isOpen = true;
    try {
      await showDialog<void>(
        context: context,
        builder: (_) => const UpdateDialog(),
      );
    } finally {
      _isOpen = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    context.watch(settingsProvider.select((s) => s.locale));
    final state = context.watch(updateProvider);
    final notifier = context.ref.notifier(updateProvider);
    final strings = UpdateStrings.current();
    final theme = Theme.of(context);
    final release = state.latestRelease;
    final asset = state.matchedAsset;

    final isReady = state.status == UpdateStatus.downloaded;
    final isDownloading = state.status == UpdateStatus.downloading;
    final title = isReady ? strings.dialogTitleReady : strings.dialogTitleAvailable;
    final latestTag = release != null ? formatDisplayTag(release.tagName, release.version) : '';
    final currentTag = state.currentVersion.isNotEmpty ? formatDisplayTag(state.currentVersion, state.currentVersion) : '';
    final parsedNotes = parseUpdateNotes(release?.notes ?? '');

    return AlertDialog(
      title: Row(
        children: [
          Icon(
            isReady ? Icons.download_done_rounded : Icons.system_update_alt_rounded,
            color: theme.colorScheme.primary,
          ),
          const SizedBox(width: 10),
          Expanded(child: Text(title)),
        ],
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 500, maxHeight: 460),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (release != null)
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                    color: theme.inputDecorationTheme.fillColor ?? theme.colorScheme.secondaryContainer,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.new_releases_rounded, size: 20, color: theme.colorScheme.primary),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              latestTag,
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.bold,
                                color: theme.colorScheme.primary,
                              ),
                            ),
                            if (currentTag.isNotEmpty)
                              Text(
                                strings.versionComparison(currentTag, latestTag),
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              const SizedBox(height: 14),
              if (asset != null) ...[
                Text(
                  strings.installerLabel,
                  style: theme.textTheme.labelMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                ),
                const SizedBox(height: 4),
                Text(
                  asset.size != null ? '${asset.name} (${formatUpdateBytes(asset.size!)})' : asset.name,
                  style: theme.textTheme.bodyMedium,
                ),
                const SizedBox(height: 12),
              ] else if (release != null) ...[
                Text(
                  strings.noCompatibleAsset,
                  style: TextStyle(color: theme.colorScheme.warning),
                ),
                const SizedBox(height: 12),
              ],
              if (isDownloading) ...[
                LinearProgressIndicator(value: state.progress),
                const SizedBox(height: 6),
                Text(
                  _formatDownloadProgress(state, strings),
                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                ),
                const SizedBox(height: 12),
              ],
              if (state.status == UpdateStatus.error && state.errorMessage != null) ...[
                Text(
                  strings.checkFailed(state.errorMessage!),
                  style: TextStyle(color: theme.colorScheme.warning),
                ),
                const SizedBox(height: 12),
              ],
              Text(
                strings.releaseNotesTitle,
                style: theme.textTheme.labelMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
              const SizedBox(height: 8),
              if (parsedNotes.isEmpty)
                Text(
                  strings.noReleaseNotes,
                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                )
              else
                _CategorizedNotesView(
                  notes: parsedNotes,
                  strings: strings,
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(strings.closeButton),
        ),
        if (release?.htmlUrl != null || asset == null)
          TextButton(
            onPressed: () async => await notifier.openReleasePage(),
            child: Text(strings.openReleasePageButton),
          ),
        if (isDownloading)
          TextButton(
            onPressed: notifier.cancelDownload,
            child: Text(strings.cancelButton),
          ),
        if (isReady && checkPlatformIsDesktop())
          TextButton(
            onPressed: () async => await notifier.openDownloadedFolder(),
            child: Text(strings.openFolderButton),
          ),
        if (isReady)
          FilledButton.icon(
            onPressed: () async => await notifier.installDownloadedUpdate(context),
            icon: const Icon(Icons.install_desktop_rounded, size: 18),
            label: Text(strings.installButton),
          )
        else if (!isDownloading && asset != null)
          FilledButton.icon(
            onPressed: () {
              unawaited(notifier.downloadUpdate());
            },
            icon: const Icon(Icons.download_rounded, size: 18),
            label: Text(strings.downloadButton),
          ),
      ],
    );
  }

  /// Ensures a version/tag is displayed in the standard `v<version>` rule (e.g. `v1.19.2-tailscale.4`).
  static String formatDisplayTag(String tagName, String fallbackVersion) {
    final raw = tagName.trim().isNotEmpty ? tagName.trim() : fallbackVersion.trim();
    if (raw.isEmpty) {
      return '';
    }
    if (raw.startsWith('v') || raw.startsWith('V')) {
      return 'v${raw.substring(1)}';
    }
    return 'v$raw';
  }

  static String _formatDownloadProgress(UpdateRuntimeState state, UpdateStrings strings) {
    final downloaded = formatUpdateBytes(state.downloadedBytes);
    final total = state.totalBytes;
    if (total != null && total > 0) {
      final percent = ((state.progress ?? 0) * 100).round();
      return '${strings.downloading} $percent% ($downloaded / ${formatUpdateBytes(total)})';
    }
    return '${strings.downloading} $downloaded';
  }
}

class _CategorizedNotesView extends StatelessWidget {
  final ParsedUpdateNotes notes;
  final UpdateStrings strings;

  const _CategorizedNotesView({
    required this.notes,
    required this.strings,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final line in notes.introLines) ...[
          _RichMarkdownText(text: line, style: theme.textTheme.bodySmall),
          const SizedBox(height: 6),
        ],
        for (final section in notes.sections) ...[
          _NoteSectionBlock(section: section, strings: strings),
          const SizedBox(height: 10),
        ],
        for (final footnote in notes.footnotes) ...[
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.45),
              borderRadius: BorderRadius.circular(8),
            ),
            child: _RichMarkdownText(
              text: footnote,
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ),
          const SizedBox(height: 6),
        ],
      ],
    );
  }
}

class _NoteSectionBlock extends StatelessWidget {
  final UpdateNoteSection section;
  final UpdateStrings strings;

  const _NoteSectionBlock({
    required this.section,
    required this.strings,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final visual = _categoryVisual(section.category, theme);
    final headingTitle = _resolveHeadingTitle(section, strings);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              padding: const EdgeInsets.all(4),
              decoration: BoxDecoration(
                color: visual.color.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Icon(visual.icon, size: 16, color: visual.color),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                headingTitle,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                  color: visual.color,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        for (final item in section.items)
          Padding(
            padding: const EdgeInsets.only(left: 6, bottom: 4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Container(
                    width: 5,
                    height: 5,
                    decoration: BoxDecoration(
                      color: visual.color.withValues(alpha: 0.75),
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _RichMarkdownText(
                    text: item,
                    style: theme.textTheme.bodySmall,
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  static ({IconData icon, Color color}) _categoryVisual(UpdateNoteCategory category, ThemeData theme) {
    final isDark = theme.brightness == Brightness.dark;
    return switch (category) {
      UpdateNoteCategory.added => (
        icon: Icons.add_circle_rounded,
        color: isDark ? Colors.greenAccent.shade400 : Colors.green.shade700,
      ),
      UpdateNoteCategory.changed => (
        icon: Icons.published_with_changes_rounded,
        color: isDark ? Colors.lightBlueAccent.shade200 : Colors.blue.shade700,
      ),
      UpdateNoteCategory.fixed => (
        icon: Icons.build_circle_rounded,
        color: isDark ? Colors.orangeAccent.shade200 : Colors.orange.shade800,
      ),
      UpdateNoteCategory.removed => (
        icon: Icons.remove_circle_rounded,
        color: isDark ? Colors.redAccent.shade200 : Colors.red.shade700,
      ),
      UpdateNoteCategory.security => (
        icon: Icons.shield_rounded,
        color: isDark ? Colors.purpleAccent.shade100 : Colors.deepPurple.shade600,
      ),
      UpdateNoteCategory.other => (
        icon: Icons.info_rounded,
        color: theme.colorScheme.primary,
      ),
    };
  }

  static String _resolveHeadingTitle(UpdateNoteSection section, UpdateStrings strings) {
    if (section.title.isNotEmpty) {
      return section.title;
    }
    return strings.categoryTitle(section.category);
  }
}

/// Renders lightweight inline markdown (`**bold**` and `` `code` ``) without external dependencies.
class _RichMarkdownText extends StatelessWidget {
  final String text;
  final TextStyle? style;

  const _RichMarkdownText({
    required this.text,
    required this.style,
  });

  static final RegExp _inlinePattern = RegExp(r'\*\*(.+?)\*\*|`([^`]+)`');

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final spans = <InlineSpan>[];
    int lastIndex = 0;

    for (final match in _inlinePattern.allMatches(text)) {
      if (match.start > lastIndex) {
        spans.add(TextSpan(text: text.substring(lastIndex, match.start)));
      }
      final boldText = match.group(1);
      final codeText = match.group(2);
      if (boldText != null) {
        spans.add(
          TextSpan(
            text: boldText,
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
        );
      } else if (codeText != null) {
        spans.add(
          TextSpan(
            text: codeText,
            style: TextStyle(
              fontFamily: 'monospace',
              backgroundColor: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.7),
            ),
          ),
        );
      }
      lastIndex = match.end;
    }

    if (lastIndex < text.length) {
      spans.add(TextSpan(text: text.substring(lastIndex)));
    }

    return SelectableText.rich(
      TextSpan(style: style, children: spans),
    );
  }
}
