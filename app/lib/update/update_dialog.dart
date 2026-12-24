import 'dart:async';

import 'package:flutter/material.dart';
import 'package:localsend_app/config/theme.dart';
import 'package:localsend_app/provider/settings_provider.dart';
import 'package:localsend_app/update/update_models.dart';
import 'package:localsend_app/update/update_service.dart';
import 'package:localsend_app/update/update_strings.dart';
import 'package:localsend_app/util/native/platform_check.dart';
import 'package:refena_flutter/refena_flutter.dart';

/// Modal dialog presenting details, release notes, download progress, and
/// installation actions for an available update.
class UpdateDialog extends StatelessWidget {
  const UpdateDialog({super.key});

  static Future<void> open(BuildContext context) async {
    await showDialog<void>(
      context: context,
      builder: (_) => const UpdateDialog(),
    );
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
        constraints: const BoxConstraints(maxWidth: 460, maxHeight: 420),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (release != null)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.secondaryContainerIfDark,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    strings.versionComparison(state.currentVersion, release.version),
                    style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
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
              const SizedBox(height: 6),
              SelectableText(
                (release != null && release.notes.trim().isNotEmpty) ? release.notes.trim() : strings.noReleaseNotes,
                style: theme.textTheme.bodySmall,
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
