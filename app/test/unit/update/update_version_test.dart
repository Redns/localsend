import 'package:localsend_app/provider/version_provider.dart';
import 'package:localsend_app/update/update_version.dart';
import 'package:test/test.dart';

void main() {
  group('normalizeVersionString', () {
    test('strips leading v and build metadata', () {
      expect(normalizeVersionString('v1.19.2-tailscale.2'), '1.19.2-tailscale.2');
      expect(normalizeVersionString('V1.19.2-tailscale.3+68'), '1.19.2-tailscale.3');
      expect(normalizeVersionString(' 1.19.2+67 '), '1.19.2');
    });
  });

  group('resolveAppDisplayVersion', () {
    test('uses explicit env override when provided', () {
      expect(
        resolveAppDisplayVersion(
          packageVersion: '1.19.2',
          envOverride: 'v1.19.2-tailscale.5',
        ),
        '1.19.2-tailscale.5',
      );
    });

    test('appends default tailscale suffix to plain pubspec version', () {
      expect(
        resolveAppDisplayVersion(
          packageVersion: '1.19.2',
          envOverride: '',
          defaultSuffix: 'tailscale.2',
        ),
        '1.19.2-tailscale.2',
      );
    });

    test('does not double-append tailscale suffix when already present', () {
      expect(
        resolveAppDisplayVersion(
          packageVersion: '1.19.2-tailscale.4',
          envOverride: '',
          defaultSuffix: 'tailscale.2',
        ),
        '1.19.2-tailscale.4',
      );
    });
  });

  group('VersionData', () {
    test('keeps base version for changelog and formats combinedString with tailscale version', () {
      final data = VersionData(
        version: '1.19.2',
        buildNumber: '67',
      );
      expect(data.version, '1.19.2');
      expect(data.displayVersion, '1.19.2-$defaultTailscaleVersionSuffix');
      expect(data.combinedString, '1.19.2-$defaultTailscaleVersionSuffix (67)');
    });
  });

  group('compareAppVersions & isRemoteVersionNewer', () {
    test('compares tailscale revision numerically', () {
      expect(isRemoteVersionNewer('v1.19.2-tailscale.3', '1.19.2-tailscale.2'), isTrue);
      expect(isRemoteVersionNewer('1.19.2-tailscale.10', '1.19.2-tailscale.2'), isTrue);
      expect(isRemoteVersionNewer('v1.19.2-tailscale.2', '1.19.2-tailscale.2'), isFalse);
      expect(isRemoteVersionNewer('v1.19.2-tailscale.1', '1.19.2-tailscale.2'), isFalse);
    });

    test('treats numbered tailscale revision as newer than bare tailscale suffix and plain base', () {
      expect(isRemoteVersionNewer('1.19.2-tailscale.1', '1.19.2-tailscale'), isTrue);
      expect(isRemoteVersionNewer('1.19.2-tailscale.1', '1.19.2'), isTrue);
      expect(isRemoteVersionNewer('1.19.2', '1.19.2-tailscale.1'), isFalse);
    });

    test('compares upstream base version before tailscale revision', () {
      expect(isRemoteVersionNewer('1.19.3-tailscale.1', '1.19.2-tailscale.99'), isTrue);
      expect(isRemoteVersionNewer('1.20.0-tailscale.1', '1.19.9-tailscale.5'), isTrue);
      expect(isRemoteVersionNewer('1.19.1-tailscale.9', '1.19.2-tailscale.1'), isFalse);
    });
  });
}
