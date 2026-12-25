import 'package:flutter/material.dart';
import 'package:localsend_app/config/theme.dart';
import 'package:localsend_app/gen/strings.g.dart';
import 'package:localsend_app/provider/settings_provider.dart';
import 'package:localsend_app/update/update_dialog.dart';
import 'package:localsend_app/update/update_models.dart';
import 'package:localsend_app/update/update_service.dart';
import 'package:localsend_app/update/update_strings.dart';
import 'package:refena_flutter/refena_flutter.dart';

/// Non-intrusive pill banner shown in the Receive tab corner when an update
/// has been discovered, is downloading, or is ready to install.
class UpdateBanner extends StatelessWidget {
  const UpdateBanner({super.key});

  @override
  Widget build(BuildContext context) {
    context.watch(settingsProvider.select((s) => s.locale));
    final state = context.watch(updateProvider);
    if (!state.hasUpdate || state.bannerDismissed || state.latestRelease == null) {
      return const SizedBox.shrink();
    }

    final strings = UpdateStrings.current();
    final colors = Theme.of(context).colorScheme;
    final version = UpdateDialog.formatDisplayTag(state.latestRelease!.tagName, state.latestRelease!.version);

    final String label;
    final IconData icon;
    switch (state.status) {
      case UpdateStatus.downloading:
        final pct = state.progress != null ? '${(state.progress! * 100).round()}%' : formatUpdateBytes(state.downloadedBytes);
        label = strings.bannerDownloading(pct);
        icon = Icons.downloading_rounded;
      case UpdateStatus.downloaded:
        label = strings.bannerReady(version);
        icon = Icons.download_done_rounded;
      default:
        label = strings.bannerAvailable(version);
        icon = Icons.system_update_alt_rounded;
    }

    return Card(
      margin: const EdgeInsets.only(right: 8),
      clipBehavior: Clip.antiAlias,
      shape: const StadiumBorder(),
      color: colors.secondaryContainerIfDark,
      child: InkWell(
        onTap: () async {
          await UpdateDialog.open(context);
        },
        child: Padding(
          padding: const EdgeInsets.only(left: 12),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 18, color: colors.primary),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              IconButton(
                onPressed: () => context.ref.notifier(updateProvider).dismissBanner(),
                tooltip: t.general.close,
                iconSize: 18,
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.close),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
