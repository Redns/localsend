import 'package:localsend_app/gen/strings.g.dart';
import 'package:localsend_app/update/update_models.dart';
import 'package:localsend_app/update/update_notes_parser.dart';

/// Localized UI strings for the auto-update module (`zh-CN`, `zh-HK`/`zh-TW`, `en`).
///
/// Kept isolated from upstream slang JSON files so upstream translation updates
/// merge cleanly without conflicts.
class UpdateStrings {
  final String sectionTitle;
  final String currentVersion;
  final String checkForUpdates;
  final String checkButton;
  final String checking;
  final String autoCheck;
  final String autoCheckDescription;
  final String autoDownload;
  final String autoDownloadDescription;
  final String downloadPathLabel;
  final String downloadPathDefault;
  final String choosePathButton;
  final String resetPathTooltip;
  final String autoDeleteInstaller;
  final String autoDeleteInstallerDescription;
  final String sourceLabel;
  final String sourceGithub;
  final String sourceGithubMirror;
  final String sourceCustom;
  final String githubRepoLabel;
  final String githubMirrorLabel;
  final String githubMirrorDescription;
  final String customUrlLabel;
  final String customUrlDescription;
  final String upToDate;
  final String Function(String latestVersion) updateAvailable;
  final String Function(String latestVersion) downloadedReady;
  final String Function(String reason) checkFailed;
  final String Function(String current, String latest) versionComparison;
  final String downloadButton;
  final String downloading;
  final String cancelButton;
  final String installButton;
  final String openFolderButton;
  final String openReleasePageButton;
  final String detailsButton;
  final String dialogTitleAvailable;
  final String dialogTitleReady;
  final String releaseNotesTitle;
  final String noReleaseNotes;
  final String installerLabel;
  final String noCompatibleAsset;
  final String closeButton;
  final String Function(String version) bannerAvailable;
  final String Function(String percent) bannerDownloading;
  final String Function(String version) bannerReady;
  final String categoryAdded;
  final String categoryChanged;
  final String categoryFixed;
  final String categoryRemoved;
  final String categorySecurity;
  final String categoryOther;

  const UpdateStrings({
    required this.sectionTitle,
    required this.currentVersion,
    required this.checkForUpdates,
    required this.checkButton,
    required this.checking,
    required this.autoCheck,
    required this.autoCheckDescription,
    required this.autoDownload,
    required this.autoDownloadDescription,
    required this.downloadPathLabel,
    required this.downloadPathDefault,
    required this.choosePathButton,
    required this.resetPathTooltip,
    required this.autoDeleteInstaller,
    required this.autoDeleteInstallerDescription,
    required this.sourceLabel,
    required this.sourceGithub,
    required this.sourceGithubMirror,
    required this.sourceCustom,
    required this.githubRepoLabel,
    required this.githubMirrorLabel,
    required this.githubMirrorDescription,
    required this.customUrlLabel,
    required this.customUrlDescription,
    required this.upToDate,
    required this.updateAvailable,
    required this.downloadedReady,
    required this.checkFailed,
    required this.versionComparison,
    required this.downloadButton,
    required this.downloading,
    required this.cancelButton,
    required this.installButton,
    required this.openFolderButton,
    required this.openReleasePageButton,
    required this.detailsButton,
    required this.dialogTitleAvailable,
    required this.dialogTitleReady,
    required this.releaseNotesTitle,
    required this.noReleaseNotes,
    required this.installerLabel,
    required this.noCompatibleAsset,
    required this.closeButton,
    required this.bannerAvailable,
    required this.bannerDownloading,
    required this.bannerReady,
    required this.categoryAdded,
    required this.categoryChanged,
    required this.categoryFixed,
    required this.categoryRemoved,
    required this.categorySecurity,
    required this.categoryOther,
  });

  String categoryTitle(UpdateNoteCategory category) {
    return switch (category) {
      UpdateNoteCategory.added => categoryAdded,
      UpdateNoteCategory.changed => categoryChanged,
      UpdateNoteCategory.fixed => categoryFixed,
      UpdateNoteCategory.removed => categoryRemoved,
      UpdateNoteCategory.security => categorySecurity,
      UpdateNoteCategory.other => categoryOther,
    };
  }

  String sourceName(UpdateSourceType type) {
    return switch (type) {
      UpdateSourceType.github => sourceGithub,
      UpdateSourceType.githubMirror => sourceGithubMirror,
      UpdateSourceType.custom => sourceCustom,
    };
  }

  static UpdateStrings current() {
    return switch (LocaleSettings.currentLocale) {
      AppLocale.zhCn => _zhCn,
      AppLocale.zhHk || AppLocale.zhTw => _zhTw,
      _ => _en,
    };
  }

  static final _zhCn = UpdateStrings(
    sectionTitle: '应用更新',
    currentVersion: '当前版本',
    checkForUpdates: '检查更新',
    checkButton: '检查更新',
    checking: '检查中...',
    autoCheck: '自动检查更新',
    autoCheckDescription: '启动时自动检测是否有新版本',
    autoDownload: '自动下载安装包',
    autoDownloadDescription: '检测到新版本后自动在后台下载安装包',
    downloadPathLabel: '安装包下载路径',
    downloadPathDefault: '默认路径',
    choosePathButton: '选择路径',
    resetPathTooltip: '恢复默认路径',
    autoDeleteInstaller: '安装完成后自动删除安装包',
    autoDeleteInstallerDescription: '更新并启动新版本后自动清理已下载的安装包',
    sourceLabel: '更新源',
    sourceGithub: 'GitHub',
    sourceGithubMirror: 'GitHub 镜像',
    sourceCustom: '自定义 / R2 / Worker',
    githubRepoLabel: 'GitHub 仓库地址',
    githubMirrorLabel: '镜像地址',
    githubMirrorDescription: '支持前缀代理（如 https://ghfast.top/）或 {url} 模板',
    customUrlLabel: '更新源地址',
    customUrlDescription: '填写 latest.json 地址或自建 Cloudflare R2 / Worker 根目录',
    upToDate: '已是最新版本',
    updateAvailable: (latest) => '发现新版本：$latest',
    downloadedReady: (latest) => '安装包已下载就绪：$latest',
    checkFailed: (reason) => reason.isEmpty ? '更新检查失败' : '更新失败：$reason',
    versionComparison: (current, latest) => '$current → $latest',
    downloadButton: '下载安装包',
    downloading: '正在下载安装包...',
    cancelButton: '取消',
    installButton: '安装更新',
    openFolderButton: '打开文件夹',
    openReleasePageButton: '打开发布页',
    detailsButton: '详情',
    dialogTitleAvailable: '发现新版本',
    dialogTitleReady: '更新已准备就绪',
    releaseNotesTitle: '更新内容',
    noReleaseNotes: '暂无更新说明。',
    installerLabel: '匹配安装包',
    noCompatibleAsset: '未找到适用于当前平台的安装包，请前往发布页手动下载。',
    closeButton: '关闭',
    bannerAvailable: (version) => '新版本 $version',
    bannerDownloading: (percent) => '正在下载更新 $percent',
    bannerReady: (version) => '更新就绪 $version',
    categoryAdded: '新增',
    categoryChanged: '更改',
    categoryFixed: '修复',
    categoryRemoved: '移除',
    categorySecurity: '安全',
    categoryOther: '更新说明',
  );

  static final _zhTw = UpdateStrings(
    sectionTitle: '應用程式更新',
    currentVersion: '目前版本',
    checkForUpdates: '檢查更新',
    checkButton: '檢查更新',
    checking: '檢查中...',
    autoCheck: '自動檢查更新',
    autoCheckDescription: '啟動時自動偵測是否有新版本',
    autoDownload: '自動下載安裝包',
    autoDownloadDescription: '偵測到新版本後自動在背景下載安裝包',
    downloadPathLabel: '安裝包下載路徑',
    downloadPathDefault: '預設路徑',
    choosePathButton: '選擇路徑',
    resetPathTooltip: '恢復預設路徑',
    autoDeleteInstaller: '安裝完成後自動刪除安裝包',
    autoDeleteInstallerDescription: '更新並啟動新版本後自動清理已下載的安裝包',
    sourceLabel: '更新來源',
    sourceGithub: 'GitHub',
    sourceGithubMirror: 'GitHub 鏡像',
    sourceCustom: '自訂 / R2 / Worker',
    githubRepoLabel: 'GitHub 儲存庫網址',
    githubMirrorLabel: '鏡像網址',
    githubMirrorDescription: '支援前綴代理（如 https://ghfast.top/）或 {url} 範本',
    customUrlLabel: '更新來源網址',
    customUrlDescription: '填寫 latest.json 網址或自建 Cloudflare R2 / Worker 根目錄',
    upToDate: '已是最新版本',
    updateAvailable: (latest) => '發現新版本：$latest',
    downloadedReady: (latest) => '安裝包已下載完成：$latest',
    checkFailed: (reason) => reason.isEmpty ? '更新檢查失敗' : '更新失敗：$reason',
    versionComparison: (current, latest) => '$current → $latest',
    downloadButton: '下載安裝包',
    downloading: '正在下載安裝包...',
    cancelButton: '取消',
    installButton: '安裝更新',
    openFolderButton: '開啟資料夾',
    openReleasePageButton: '開啟發佈頁',
    detailsButton: '詳情',
    dialogTitleAvailable: '發現新版本',
    dialogTitleReady: '更新已準備就緒',
    releaseNotesTitle: '更新內容',
    noReleaseNotes: '尚無更新說明。',
    installerLabel: '對應安裝包',
    noCompatibleAsset: '找不到適用於目前平台的安裝包，請前往發佈頁手動下載。',
    closeButton: '關閉',
    bannerAvailable: (version) => '新版本 $version',
    bannerDownloading: (percent) => '正在下載更新 $percent',
    bannerReady: (version) => '更新就緒 $version',
    categoryAdded: '新增',
    categoryChanged: '變更',
    categoryFixed: '修復',
    categoryRemoved: '移除',
    categorySecurity: '安全',
    categoryOther: '更新說明',
  );

  static final _en = UpdateStrings(
    sectionTitle: 'Updates',
    currentVersion: 'Current Version',
    checkForUpdates: 'Check for Updates',
    checkButton: 'Check',
    checking: 'Checking...',
    autoCheck: 'Auto-check for Updates',
    autoCheckDescription: 'Check automatically on startup',
    autoDownload: 'Auto-download Installer',
    autoDownloadDescription: 'Automatically download installer when a new version is found',
    downloadPathLabel: 'Download Path',
    downloadPathDefault: 'Default',
    choosePathButton: 'Choose',
    resetPathTooltip: 'Reset to default',
    autoDeleteInstaller: 'Delete Installer After Install',
    autoDeleteInstallerDescription: 'Automatically remove downloaded installer once upgraded',
    sourceLabel: 'Update Source',
    sourceGithub: 'GitHub',
    sourceGithubMirror: 'GitHub Mirror',
    sourceCustom: 'Custom / R2 / Worker',
    githubRepoLabel: 'GitHub Repository URL',
    githubMirrorLabel: 'Mirror URL',
    githubMirrorDescription: 'Supports prefix proxy (e.g. https://ghfast.top/) or {url} template',
    customUrlLabel: 'Source URL',
    customUrlDescription: 'Direct latest.json URL or Cloudflare R2 / Worker base URL',
    upToDate: 'You are up to date',
    updateAvailable: (latest) => 'Update available: $latest',
    downloadedReady: (latest) => 'Installer ready: $latest',
    checkFailed: (reason) => reason.isEmpty ? 'Update check failed' : 'Update failed: $reason',
    versionComparison: (current, latest) => '$current → $latest',
    downloadButton: 'Download',
    downloading: 'Downloading installer...',
    cancelButton: 'Cancel',
    installButton: 'Install Update',
    openFolderButton: 'Open Folder',
    openReleasePageButton: 'Release Page',
    detailsButton: 'Details',
    dialogTitleAvailable: 'Update Available',
    dialogTitleReady: 'Update Ready to Install',
    releaseNotesTitle: 'Release Notes',
    noReleaseNotes: 'No release notes provided.',
    installerLabel: 'Installer',
    noCompatibleAsset: 'No compatible installer found for this platform. Open the release page to download manually.',
    closeButton: 'Close',
    bannerAvailable: (version) => 'Update $version',
    bannerDownloading: (percent) => 'Downloading $percent',
    bannerReady: (version) => 'Ready $version',
    categoryAdded: 'Added',
    categoryChanged: 'Changed',
    categoryFixed: 'Fixed',
    categoryRemoved: 'Removed',
    categorySecurity: 'Security',
    categoryOther: 'Notes',
  );
}

/// Formats a byte count into a compact human-readable label (e.g. `24.8 MB`).
String formatUpdateBytes(int bytes) {
  if (bytes < 1024) {
    return '$bytes B';
  }
  final kb = bytes / 1024;
  if (kb < 1024) {
    return '${kb.toStringAsFixed(1)} KB';
  }
  final mb = kb / 1024;
  if (mb < 1024) {
    return '${mb.toStringAsFixed(1)} MB';
  }
  final gb = mb / 1024;
  return '${gb.toStringAsFixed(2)} GB';
}
