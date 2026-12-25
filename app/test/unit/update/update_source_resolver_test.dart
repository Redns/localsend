import 'package:flutter/foundation.dart';
import 'package:localsend_app/update/update_models.dart';
import 'package:localsend_app/update/update_source_resolver.dart';
import 'package:test/test.dart';

void main() {
  group('normalizeGithubRepo', () {
    test('accepts owner/repo and full GitHub URLs', () {
      expect(normalizeGithubRepo('Redns/localsend'), 'Redns/localsend');
      expect(normalizeGithubRepo('https://github.com/Redns/localsend'), 'Redns/localsend');
      expect(normalizeGithubRepo('https://github.com/Redns/localsend.git'), 'Redns/localsend');
      expect(normalizeGithubRepo(''), defaultUpdateGithubRepoSlug);
    });

    test('formats GitHub repo values as full URLs for display', () {
      expect(formatGithubRepoUrl(''), 'https://github.com/Redns/localsend');
      expect(formatGithubRepoUrl('Redns/localsend'), 'https://github.com/Redns/localsend');
      expect(formatGithubRepoUrl('https://github.com/Redns/localsend/'), 'https://github.com/Redns/localsend');
      expect(formatGithubRepoUrl('https://github.com/Redns/localsend.git'), 'https://github.com/Redns/localsend');
    });

    test('rejects malformed repo inputs', () {
      expect(() => normalizeGithubRepo('just-one-segment'), throwsA(isA<UpdateException>()));
      expect(() => normalizeGithubRepo('owner/repo/extra'), throwsA(isA<UpdateException>()));
    });
  });

  group('applyMirrorUrl', () {
    final target = Uri.parse('https://github.com/Redns/localsend/releases/download/v1.19.2-tailscale.3/LocalSend.exe');

    test('applies prefix mirror with or without trailing slash', () {
      expect(
        applyMirrorUrl('https://ghfast.top', target).toString(),
        'https://ghfast.top/https://github.com/Redns/localsend/releases/download/v1.19.2-tailscale.3/LocalSend.exe',
      );
      expect(
        applyMirrorUrl('https://ghfast.top/', target).toString(),
        'https://ghfast.top/https://github.com/Redns/localsend/releases/download/v1.19.2-tailscale.3/LocalSend.exe',
      );
    });

    test('supports {url} and {encoded_url} templates', () {
      expect(
        applyMirrorUrl('https://worker.example.com/proxy?target={encoded_url}', target).toString(),
        'https://worker.example.com/proxy?target=${Uri.encodeComponent(target.toString())}',
      );
      expect(
        applyMirrorUrl('https://worker.example.com/dl/{url}', target).toString(),
        'https://worker.example.com/dl/${target.toString()}',
      );
    });

    test('does not double-wrap already mirrored prefix URL', () {
      final wrapped = applyMirrorUrl('https://ghfast.top/', target);
      expect(applyMirrorUrl('https://ghfast.top/', wrapped), wrapped);
    });

    test('rejects invalid mirror URL', () {
      expect(() => applyMirrorUrl('not-a-url', target), throwsA(isA<UpdateException>()));
    });
  });

  group('buildMetadataCandidates', () {
    test('builds official GitHub latest.json first with API fallback', () {
      final candidates = buildMetadataCandidates(
        const UpdateSettingsState(
          sourceType: UpdateSourceType.github,
          githubRepo: 'https://github.com/Redns/localsend',
        ),
      );
      expect(candidates.map((c) => c.uri.toString()).toList(), [
        'https://github.com/Redns/localsend/releases/latest/download/latest.json',
        'https://api.github.com/repos/Redns/localsend/releases/latest',
      ]);
      expect(candidates.every((c) => !c.applyMirrorToAssets), isTrue);
    });

    test('builds GitHub Mirror candidates with mirrored latest.json first', () {
      final candidates = buildMetadataCandidates(
        const UpdateSettingsState(
          sourceType: UpdateSourceType.githubMirror,
          githubRepo: 'https://github.com/Redns/localsend',
          githubMirrorUrl: 'https://ghfast.top/',
        ),
      );
      expect(candidates.map((c) => c.uri.toString()).toList(), [
        'https://ghfast.top/https://github.com/Redns/localsend/releases/latest/download/latest.json',
        'https://ghfast.top/https://api.github.com/repos/Redns/localsend/releases/latest',
        'https://api.github.com/repos/Redns/localsend/releases/latest',
      ]);
      expect(candidates.every((c) => c.applyMirrorToAssets), isTrue);
    });

    test('builds custom Cloudflare R2 / Worker candidates', () {
      final directJson = buildMetadataCandidates(
        const UpdateSettingsState(
          sourceType: UpdateSourceType.custom,
          customManifestUrl: 'https://r2.example.com/localsend/latest.json',
        ),
      );
      expect(directJson.map((c) => c.uri.toString()).toList(), [
        'https://r2.example.com/localsend/latest.json',
      ]);

      final dirRoot = buildMetadataCandidates(
        const UpdateSettingsState(
          sourceType: UpdateSourceType.custom,
          customManifestUrl: 'https://r2.example.com/localsend',
        ),
      );
      expect(dirRoot.map((c) => c.uri.toString()).toList(), [
        'https://r2.example.com/localsend',
        'https://r2.example.com/localsend/latest.json',
      ]);
    });
  });

  group('parseReleasePayload', () {
    test('parses GitHub Releases API JSON and rewrites asset URLs in mirror mode', () {
      final payload = <String, dynamic>{
        'tag_name': 'v1.19.2-tailscale.3',
        'published_at': '2026-12-24T12:00:00Z',
        'html_url': 'https://github.com/Redns/localsend/releases/tag/v1.19.2-tailscale.3',
        'body': 'Added auto-update',
        'assets': [
          {
            'name': 'LocalSend-1.19.2-windows-x86-64.exe',
            'browser_download_url': 'https://github.com/Redns/localsend/releases/download/v1.19.2-tailscale.3/LocalSend-1.19.2-windows-x86-64.exe',
            'size': 25000000,
            'digest': 'sha256:DEADBEEF0123',
          },
        ],
      };

      final release = parseReleasePayload(
        payload,
        baseUri: Uri.parse('https://api.github.com/repos/Redns/localsend/releases/latest'),
        mirrorUrl: 'https://ghfast.top/',
        applyMirrorToAssets: true,
      );

      expect(release.version, '1.19.2-tailscale.3');
      expect(release.tagName, 'v1.19.2-tailscale.3');
      expect(release.notes, 'Added auto-update');
      expect(release.assets, hasLength(1));
      expect(release.assets.first.sha256, 'deadbeef0123');
      expect(
        release.assets.first.downloadUrl.toString(),
        'https://ghfast.top/https://github.com/Redns/localsend/releases/download/v1.19.2-tailscale.3/LocalSend-1.19.2-windows-x86-64.exe',
      );
    });

    test('parses Cloudflare R2 / Worker latest.json with relative URLs and sha256', () {
      final payload = <String, dynamic>{
        'version': '1.19.2-tailscale.3',
        'tag_name': 'v1.19.2-tailscale.3',
        'notes': 'Worker distribution',
        'assets': [
          {
            'name': 'LocalSend-1.19.2-windows-x86-64.exe',
            'url': 'v1.19.2-tailscale.3/LocalSend-1.19.2-windows-x86-64.exe',
            'size': 1024,
            'sha256': 'ABCDEF1234',
          },
        ],
      };

      final release = parseReleasePayload(
        payload,
        baseUri: Uri.parse('https://updates.example.com/localsend/latest.json'),
      );

      expect(release.version, '1.19.2-tailscale.3');
      expect(
        release.assets.first.downloadUrl.toString(),
        'https://updates.example.com/localsend/v1.19.2-tailscale.3/LocalSend-1.19.2-windows-x86-64.exe',
      );
      expect(release.assets.first.sha256, 'abcdef1234');
    });
  });

  group('selectBestAsset', () {
    final releaseAssets = [
      UpdateAsset(name: 'latest.json', downloadUrl: Uri.parse('https://example.com/latest.json')),
      UpdateAsset(name: 'LocalSend-1.19.2-tailscale.4-windows-x86-64.exe', downloadUrl: Uri.parse('https://example.com/win.exe')),
      UpdateAsset(name: 'LocalSend-1.19.2-tailscale.4-windows-x86-64.zip', downloadUrl: Uri.parse('https://example.com/win.zip')),
      UpdateAsset(name: 'LocalSend-1.19.2-tailscale.4-macos.dmg', downloadUrl: Uri.parse('https://example.com/macos.dmg')),
      UpdateAsset(name: 'LocalSend-1.19.2-tailscale.4-android-arm64v8.apk', downloadUrl: Uri.parse('https://example.com/arm64.apk')),
      UpdateAsset(name: 'LocalSend-1.19.2-tailscale.4-android-arm32v7.apk', downloadUrl: Uri.parse('https://example.com/arm32.apk')),
      UpdateAsset(name: 'LocalSend-1.19.2-tailscale.4-android-x64.apk', downloadUrl: Uri.parse('https://example.com/x64.apk')),
      UpdateAsset(name: 'LocalSend-1.19.2-tailscale.4-linux-x86-64.AppImage', downloadUrl: Uri.parse('https://example.com/linux.AppImage')),
      UpdateAsset(name: 'LocalSend-1.19.2-tailscale.4-linux-x86-64.deb', downloadUrl: Uri.parse('https://example.com/linux.deb')),
      UpdateAsset(name: 'LocalSend-1.19.2-tailscale.4-linux-x86-64.tar.gz', downloadUrl: Uri.parse('https://example.com/linux.tar.gz')),
    ];

    test('selects exe for installed Windows and zip for portable Windows', () {
      final installed = selectBestAsset(
        releaseAssets,
        const UpdatePlatformTarget(platform: TargetPlatform.windows, arch: 'x64', isPortable: false),
      );
      expect(installed?.name, 'LocalSend-1.19.2-tailscale.4-windows-x86-64.exe');

      final portable = selectBestAsset(
        releaseAssets,
        const UpdatePlatformTarget(platform: TargetPlatform.windows, arch: 'x64', isPortable: true),
      );
      expect(portable?.name, 'LocalSend-1.19.2-tailscale.4-windows-x86-64.zip');
    });

    test('selects DMG for macOS', () {
      final mac = selectBestAsset(
        releaseAssets,
        const UpdatePlatformTarget(platform: TargetPlatform.macOS, arch: 'arm64'),
      );
      expect(mac?.name, 'LocalSend-1.19.2-tailscale.4-macos.dmg');
    });

    test('selects matching Android ABI APK', () {
      final arm64 = selectBestAsset(
        releaseAssets,
        const UpdatePlatformTarget(platform: TargetPlatform.android, arch: 'arm64', androidAbis: ['arm64-v8a', 'armeabi-v7a']),
      );
      expect(arm64?.name, 'LocalSend-1.19.2-tailscale.4-android-arm64v8.apk');

      final arm32 = selectBestAsset(
        releaseAssets,
        const UpdatePlatformTarget(platform: TargetPlatform.android, arch: 'arm32', androidAbis: ['armeabi-v7a']),
      );
      expect(arm32?.name, 'LocalSend-1.19.2-tailscale.4-android-arm32v7.apk');
    });

    test('selects Linux package matching environment', () {
      final appImage = selectBestAsset(
        releaseAssets,
        const UpdatePlatformTarget(platform: TargetPlatform.linux, arch: 'x64', isAppImage: true, hasDpkg: true),
      );
      expect(appImage?.name, 'LocalSend-1.19.2-tailscale.4-linux-x86-64.AppImage');

      final deb = selectBestAsset(
        releaseAssets,
        const UpdatePlatformTarget(platform: TargetPlatform.linux, arch: 'x64', hasDpkg: true),
      );
      expect(deb?.name, 'LocalSend-1.19.2-tailscale.4-linux-x86-64.deb');
    });

    test('returns null on iOS', () {
      final ios = selectBestAsset(
        releaseAssets,
        const UpdatePlatformTarget(platform: TargetPlatform.iOS, arch: 'arm64'),
      );
      expect(ios, isNull);
    });
  });
}
