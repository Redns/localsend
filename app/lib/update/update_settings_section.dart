import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart' as file_selector;
import 'package:flutter/material.dart';
import 'package:localsend_app/config/theme.dart';
import 'package:localsend_app/provider/settings_provider.dart';
import 'package:localsend_app/provider/tv_provider.dart';
import 'package:localsend_app/provider/version_provider.dart';
import 'package:localsend_app/update/update_dialog.dart';
import 'package:localsend_app/update/update_models.dart';
import 'package:localsend_app/update/update_service.dart';
import 'package:localsend_app/update/update_settings_provider.dart';
import 'package:localsend_app/update/update_strings.dart';
import 'package:localsend_app/util/native/platform_check.dart';
import 'package:localsend_app/widget/tv_focus_ring.dart';
import 'package:refena_flutter/refena_flutter.dart';

/// Native-styled application update card embedded inside [SettingsTab].
class UpdateSettingsSection extends StatefulWidget {
  const UpdateSettingsSection({super.key});

  @override
  State<UpdateSettingsSection> createState() => _UpdateSettingsSectionState();
}

class _UpdateSettingsSectionState extends State<UpdateSettingsSection> with Refena {
  final _githubRepoController = TextEditingController();
  final _githubMirrorController = TextEditingController();
  final _customUrlController = TextEditingController();

  bool _controllersInitialized = false;
  String? _defaultDownloadDirectory;

  @override
  void initState() {
    super.initState();
    if (checkPlatformIsDesktop()) {
      ensureRef((ref) async {
        try {
          final path = await ref.notifier(updateProvider).resolveDefaultDownloadDirectory();
          if (mounted) {
            setState(() => _defaultDownloadDirectory = path);
          }
        } catch (_) {}
      });
    }
  }

  @override
  void dispose() {
    _githubRepoController.dispose();
    _githubMirrorController.dispose();
    _customUrlController.dispose();
    super.dispose();
  }

  void _syncControllersIfNeeded(UpdateSettingsState settings) {
    if (!settings.loaded || _controllersInitialized) {
      return;
    }
    _controllersInitialized = true;
    _githubRepoController.text = settings.githubRepo;
    _githubMirrorController.text = settings.githubMirrorUrl;
    _customUrlController.text = settings.customManifestUrl;
  }

  @override
  Widget build(BuildContext context) {
    // Watch locale so labels react immediately when language changes in settings.
    ref.watch(settingsProvider.select((s) => s.locale));
    final settings = ref.watch(updateSettingsProvider);
    final runtime = ref.watch(updateProvider);
    final versionAsync = ref.watch(versionProvider);
    _syncControllersIfNeeded(settings);

    final strings = UpdateStrings.current();
    final theme = Theme.of(context);
    final borderRadius = theme.inputDecorationTheme.borderRadius;
    final currentDisplayVersion = versionAsync.maybeWhen(
      data: (v) => v.displayVersion,
      orElse: () => runtime.currentVersion,
    );

    final isChecking = runtime.status == UpdateStatus.checking;
    final isDownloading = runtime.status == UpdateStatus.downloading;

    return Padding(
      padding: const EdgeInsets.only(bottom: 15),
      child: RepaintBoundary(
        child: Card(
          child: Padding(
            padding: const EdgeInsets.only(left: 15, right: 15, top: 15),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(strings.sectionTitle, style: theme.textTheme.titleMedium),
                const SizedBox(height: 10),
                _UpdateEntry(
                  label: strings.checkForUpdates,
                  description: currentDisplayVersion.isNotEmpty ? '${strings.currentVersion}: $currentDisplayVersion' : null,
                  child: TextButton(
                    style: TextButton.styleFrom(
                      backgroundColor: theme.inputDecorationTheme.fillColor,
                      shape: RoundedRectangleBorder(borderRadius: borderRadius),
                      foregroundColor: theme.colorScheme.onSurface,
                    ),
                    onPressed: (isChecking || isDownloading)
                        ? null
                        : () async {
                            final result = await ref.notifier(updateProvider).checkForUpdates(manual: true);
                            if (result.hasUpdate && context.mounted) {
                              await UpdateDialog.open(context);
                            }
                          },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 5),
                      child: isChecking
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : Text(
                              strings.checkButton,
                              style: theme.textTheme.titleMedium,
                              textAlign: TextAlign.center,
                            ),
                    ),
                  ),
                ),
                if (runtime.status != UpdateStatus.idle && runtime.status != UpdateStatus.checking)
                  _UpdateStatusBox(
                    runtime: runtime,
                    strings: strings,
                  ),
                _UpdateBooleanEntry(
                  label: strings.autoCheck,
                  description: strings.autoCheckDescription,
                  value: settings.autoCheck,
                  onChanged: (enabled) {
                    unawaited(ref.notifier(updateSettingsProvider).setAutoCheck(enabled));
                  },
                ),
                if (settings.autoCheck)
                  _UpdateBooleanEntry(
                    label: strings.autoDownload,
                    description: strings.autoDownloadDescription,
                    value: settings.autoDownload,
                    onChanged: (enabled) {
                      unawaited(ref.notifier(updateSettingsProvider).setAutoDownload(enabled));
                    },
                  ),
                if (checkPlatformIsDesktop())
                  _UpdateEntry(
                    label: strings.downloadPathLabel,
                    description: settings.downloadDirectory.isNotEmpty
                        ? settings.downloadDirectory
                        : _defaultDownloadDirectory != null
                        ? '${strings.downloadPathDefault}: $_defaultDownloadDirectory'
                        : strings.downloadPathDefault,
                    child: Row(
                      children: [
                        Expanded(
                          child: TextButton(
                            style: TextButton.styleFrom(
                              backgroundColor: theme.inputDecorationTheme.fillColor,
                              shape: RoundedRectangleBorder(borderRadius: borderRadius),
                              foregroundColor: theme.colorScheme.onSurface,
                            ),
                            onPressed: () async {
                              final currentDir = settings.downloadDirectory.isNotEmpty ? settings.downloadDirectory : _defaultDownloadDirectory;
                              final initialDirectory = (currentDir != null && Directory(currentDir).existsSync()) ? currentDir : null;
                              final selected = await file_selector.getDirectoryPath(initialDirectory: initialDirectory);
                              if (selected != null && selected.trim().isNotEmpty) {
                                await ref.notifier(updateSettingsProvider).setDownloadDirectory(selected);
                              }
                            },
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 5),
                              child: Text(
                                strings.choosePathButton,
                                style: theme.textTheme.titleMedium,
                                textAlign: TextAlign.center,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ),
                        ),
                        if (settings.downloadDirectory.isNotEmpty) ...[
                          const SizedBox(width: 4),
                          Tooltip(
                            message: strings.resetPathTooltip,
                            child: IconButton(
                              onPressed: () {
                                unawaited(ref.notifier(updateSettingsProvider).setDownloadDirectory(''));
                              },
                              visualDensity: VisualDensity.compact,
                              icon: const Icon(Icons.restart_alt_rounded, size: 20),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                if (!checkPlatform([TargetPlatform.iOS]))
                  _UpdateBooleanEntry(
                    label: strings.autoDeleteInstaller,
                    description: strings.autoDeleteInstallerDescription,
                    value: settings.autoDeleteInstaller,
                    onChanged: (enabled) {
                      unawaited(ref.notifier(updateSettingsProvider).setAutoDeleteInstaller(enabled));
                    },
                  ),
                _UpdateSourceSelector(
                  label: strings.sourceLabel,
                  value: settings.sourceType,
                  strings: strings,
                  onChanged: (sourceType) {
                    unawaited(ref.notifier(updateSettingsProvider).setSourceType(sourceType));
                  },
                ),
                if (settings.sourceType == UpdateSourceType.github || settings.sourceType == UpdateSourceType.githubMirror)
                  _UpdateWideInputEntry(
                    label: strings.githubRepoLabel,
                    controller: _githubRepoController,
                    hintText: defaultUpdateGithubRepo,
                    onChanged: (value) {
                      ref.notifier(updateSettingsProvider).setGithubRepo(value);
                    },
                  ),
                if (settings.sourceType == UpdateSourceType.githubMirror)
                  _UpdateWideInputEntry(
                    label: strings.githubMirrorLabel,
                    description: strings.githubMirrorDescription,
                    controller: _githubMirrorController,
                    hintText: 'https://ghfast.top/',
                    onChanged: (value) {
                      ref.notifier(updateSettingsProvider).setGithubMirrorUrl(value);
                    },
                  ),
                if (settings.sourceType == UpdateSourceType.custom)
                  _UpdateWideInputEntry(
                    label: strings.customUrlLabel,
                    description: strings.customUrlDescription,
                    controller: _customUrlController,
                    hintText: 'https://updates.example.com/latest.json',
                    onChanged: (value) {
                      ref.notifier(updateSettingsProvider).setCustomManifestUrl(value);
                    },
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _UpdateStatusBox extends StatelessWidget {
  final UpdateRuntimeState runtime;
  final UpdateStrings strings;

  const _UpdateStatusBox({
    required this.runtime,
    required this.strings,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final notifier = context.ref.notifier(updateProvider);
    final release = runtime.latestRelease;
    final asset = runtime.matchedAsset;

    if (runtime.status == UpdateStatus.upToDate) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 15),
        child: Text(
          '${strings.upToDate} (${runtime.currentVersion})',
          style: TextStyle(color: theme.colorScheme.primary),
        ),
      );
    }

    if (runtime.status == UpdateStatus.error) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 15),
        child: Text(
          strings.checkFailed(runtime.errorMessage ?? ''),
          style: TextStyle(color: theme.colorScheme.warning),
        ),
      );
    }

    final isDownloading = runtime.status == UpdateStatus.downloading;
    final isDownloaded = runtime.status == UpdateStatus.downloaded;
    final latestTag = release != null ? UpdateDialog.formatDisplayTag(release.tagName, release.version) : '';
    final currentTag = UpdateDialog.formatDisplayTag(runtime.currentVersion, runtime.currentVersion);

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 15),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: theme.inputDecorationTheme.fillColor,
        borderRadius: theme.inputDecorationTheme.borderRadius,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            isDownloaded
                ? strings.downloadedReady(latestTag)
                : isDownloading
                ? strings.downloading
                : strings.updateAvailable(latestTag),
            style: theme.textTheme.titleSmall?.copyWith(
              color: theme.colorScheme.primary,
              fontWeight: FontWeight.w600,
            ),
          ),
          if (release != null) ...[
            const SizedBox(height: 4),
            Text(
              strings.versionComparison(currentTag, latestTag),
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ],
          if (asset != null) ...[
            const SizedBox(height: 4),
            Text(
              asset.size != null ? '${asset.name} (${formatUpdateBytes(asset.size!)})' : asset.name,
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ],
          if (isDownloading) ...[
            const SizedBox(height: 8),
            LinearProgressIndicator(value: runtime.progress),
            const SizedBox(height: 4),
            Text(
              runtime.totalBytes != null && runtime.totalBytes! > 0
                  ? '${((runtime.progress ?? 0) * 100).round()}% (${formatUpdateBytes(runtime.downloadedBytes)} / ${formatUpdateBytes(runtime.totalBytes!)})'
                  : formatUpdateBytes(runtime.downloadedBytes),
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ],
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (isDownloaded)
                FilledButton.tonalIcon(
                  onPressed: () async => await notifier.installDownloadedUpdate(context),
                  icon: const Icon(Icons.install_desktop_rounded, size: 16),
                  label: Text(strings.installButton),
                ),
              if (isDownloaded && checkPlatformIsDesktop())
                OutlinedButton(
                  onPressed: () async => await notifier.openDownloadedFolder(),
                  child: Text(strings.openFolderButton),
                ),
              if (!isDownloading && !isDownloaded && asset != null)
                FilledButton.tonalIcon(
                  onPressed: () {
                    unawaited(notifier.downloadUpdate());
                  },
                  icon: const Icon(Icons.download_rounded, size: 16),
                  label: Text(strings.downloadButton),
                ),
              if (isDownloading)
                OutlinedButton(
                  onPressed: notifier.cancelDownload,
                  child: Text(strings.cancelButton),
                ),
              if (release != null)
                TextButton(
                  onPressed: () async => await UpdateDialog.open(context),
                  child: Text(strings.detailsButton),
                ),
              if (asset == null && release != null)
                OutlinedButton(
                  onPressed: () async => await notifier.openReleasePage(),
                  child: Text(strings.openReleasePageButton),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _UpdateSourceSelector extends StatelessWidget {
  final String label;
  final UpdateSourceType value;
  final UpdateStrings strings;
  final ValueChanged<UpdateSourceType> onChanged;

  const _UpdateSourceSelector({
    required this.label,
    required this.value,
    required this.strings,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final borderRadius = theme.inputDecorationTheme.borderRadius;
    final fillColor = theme.inputDecorationTheme.fillColor ?? theme.colorScheme.secondaryContainer;

    return Padding(
      padding: const EdgeInsets.only(bottom: 15),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(3),
            decoration: BoxDecoration(
              color: fillColor,
              borderRadius: borderRadius,
            ),
            child: Row(
              children: UpdateSourceType.values.map((sourceType) {
                final selected = sourceType == value;
                return Expanded(
                  child: Material(
                    color: selected ? theme.colorScheme.primary : Colors.transparent,
                    borderRadius: borderRadius,
                    child: InkWell(
                      borderRadius: borderRadius,
                      onTap: selected ? null : () => onChanged(sourceType),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 6),
                        child: Text(
                          strings.sourceName(sourceType),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: theme.textTheme.labelLarge?.copyWith(
                            color: selected ? theme.colorScheme.onPrimary : theme.colorScheme.onSurface,
                            fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              }).toList(),
            ),
          ),
        ],
      ),
    );
  }
}

class _UpdateEntry extends StatelessWidget {
  final String label;
  final String? description;
  final Widget child;

  const _UpdateEntry({
    required this.label,
    required this.child,
    this.description,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 15),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label),
                if (description != null)
                  Text(
                    description!,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          SizedBox(
            width: 150,
            child: child,
          ),
        ],
      ),
    );
  }
}

class _UpdateWideInputEntry extends StatelessWidget {
  final String label;
  final String? description;
  final TextEditingController controller;
  final String hintText;
  final ValueChanged<String> onChanged;

  const _UpdateWideInputEntry({
    required this.label,
    required this.controller,
    required this.hintText,
    required this.onChanged,
    this.description,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 15),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label),
          if (description != null) ...[
            const SizedBox(height: 2),
            Text(
              description!,
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ],
          const SizedBox(height: 8),
          TextFormField(
            controller: controller,
            autocorrect: false,
            enableSuggestions: false,
            keyboardType: TextInputType.url,
            decoration: InputDecoration(
              hintText: hintText,
            ),
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }
}

class _UpdateBooleanEntry extends StatelessWidget {
  final String label;
  final String? description;
  final bool value;
  final ValueChanged<bool> onChanged;

  const _UpdateBooleanEntry({
    required this.label,
    required this.value,
    required this.onChanged,
    this.description,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final borderRadius = theme.inputDecorationTheme.borderRadius;
    final toggle = Switch(
      value: value,
      onChanged: onChanged,
      activeTrackColor: theme.colorScheme.primary,
      activeThumbColor: theme.colorScheme.onPrimary,
      inactiveThumbColor: theme.colorScheme.outline,
      inactiveTrackColor: theme.colorScheme.surface,
    );

    if (!context.watch(tvProvider)) {
      return _UpdateEntry(
        label: label,
        description: description,
        child: Stack(
          children: [
            Container(
              width: double.infinity,
              height: 50,
              decoration: BoxDecoration(
                color: theme.inputDecorationTheme.fillColor,
                borderRadius: borderRadius,
              ),
            ),
            Positioned.fill(
              child: Center(child: toggle),
            ),
          ],
        ),
      );
    }

    return _UpdateEntry(
      label: label,
      description: description,
      child: InkWell(
        onTap: () => onChanged(!value),
        borderRadius: borderRadius,
        child: TvFocusRing(
          shape: RoundedRectangleBorder(borderRadius: borderRadius),
          child: Ink(
            height: 50,
            decoration: BoxDecoration(
              color: theme.inputDecorationTheme.fillColor,
              borderRadius: borderRadius,
            ),
            child: Center(child: ExcludeFocus(child: toggle)),
          ),
        ),
      ),
    );
  }
}
