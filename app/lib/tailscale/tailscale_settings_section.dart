import 'dart:async';

import 'package:flutter/material.dart';
import 'package:localsend_app/config/theme.dart';
import 'package:localsend_app/gen/strings.g.dart';
import 'package:localsend_app/provider/local_ip_provider.dart';
import 'package:localsend_app/provider/settings_provider.dart';
import 'package:localsend_app/provider/tv_provider.dart';
import 'package:localsend_app/tailscale/tailscale_discovery_service.dart';
import 'package:localsend_app/tailscale/tailscale_settings_provider.dart';
import 'package:localsend_app/util/native/platform_check.dart';
import 'package:localsend_app/widget/tv_focus_ring.dart';
import 'package:refena_flutter/refena_flutter.dart';

/// Restrained, native-styled Tailscale discovery settings block embedded
/// inside Settings -> Network.
///
/// On desktop platforms, discovery works out-of-the-box via the local
/// `tailscale` CLI while keeping OAuth Web API credentials tucked behind an
/// optional fallback toggle. On mobile platforms, OAuth credentials are shown
/// directly.
class TailscaleSettingsSection extends StatefulWidget {
  const TailscaleSettingsSection();

  @override
  State<TailscaleSettingsSection> createState() => _TailscaleSettingsSectionState();
}

class _TailscaleSettingsSectionState extends State<TailscaleSettingsSection> with Refena {
  final _tailnetController = TextEditingController();
  final _clientIdController = TextEditingController();
  final _clientSecretController = TextEditingController();

  bool _controllersInitialized = false;
  bool _showDesktopWebApiFallback = false;
  bool _obscureSecret = true;
  bool _testing = false;
  TailscaleConnectionTestResult? _testResult;

  @override
  void dispose() {
    _tailnetController.dispose();
    _clientIdController.dispose();
    _clientSecretController.dispose();
    super.dispose();
  }

  void _syncControllersIfNeeded(TailscaleSettingsState settings) {
    if (!settings.loaded || _controllersInitialized) {
      return;
    }
    _controllersInitialized = true;
    _tailnetController.text = settings.tailnet;
    _clientIdController.text = settings.clientId;
    _clientSecretController.text = settings.clientSecret;
    if (settings.clientId.isNotEmpty || settings.clientSecret.isNotEmpty || settings.tailnet.isNotEmpty) {
      _showDesktopWebApiFallback = true;
    }
  }

  Future<void> _runTestConnection() async {
    if (_testing) {
      return;
    }

    setState(() {
      _testing = true;
      _testResult = null;
    });

    final settings = ref.read(tailscaleSettingsProvider);
    final localIps = ref.read(localIpProvider).localIps.toSet();
    final result = await ref
        .read(tailscaleDiscoveryServiceProvider)
        .testConnection(
          settings.credentials,
          extraLocalIps: localIps,
        );

    if (!mounted) {
      return;
    }

    setState(() {
      _testing = false;
      _testResult = result;
    });

    if (result.success && settings.enabled) {
      unawaited(ref.global.dispatchAsync(StartTailscaleScan()));
    }
  }

  List<Widget> _buildOAuthFields(_TailscaleStrings strings) {
    return [
      _TailscaleEntry(
        label: strings.tailnet,
        child: TextFormField(
          controller: _tailnetController,
          textAlign: TextAlign.center,
          autocorrect: false,
          enableSuggestions: false,
          decoration: const InputDecoration(
            hintText: '-',
          ),
          onChanged: (value) async {
            if (_testResult != null) {
              setState(() => _testResult = null);
            }
            await ref.notifier(tailscaleSettingsProvider).setTailnet(value);
          },
        ),
      ),
      _TailscaleEntry(
        label: strings.clientId,
        child: TextFormField(
          controller: _clientIdController,
          textAlign: TextAlign.center,
          autocorrect: false,
          enableSuggestions: false,
          onChanged: (value) async {
            if (_testResult != null) {
              setState(() => _testResult = null);
            }
            ref.read(tailscaleDiscoveryServiceProvider).invalidateTokenCache();
            await ref.notifier(tailscaleSettingsProvider).setClientId(value);
          },
        ),
      ),
      _TailscaleEntry(
        label: strings.clientSecret,
        child: TextFormField(
          controller: _clientSecretController,
          obscureText: _obscureSecret,
          autocorrect: false,
          enableSuggestions: false,
          decoration: InputDecoration(
            suffixIcon: IconButton(
              icon: Icon(_obscureSecret ? Icons.visibility : Icons.visibility_off, size: 18),
              onPressed: () {
                setState(() => _obscureSecret = !_obscureSecret);
              },
            ),
          ),
          onChanged: (value) async {
            if (_testResult != null) {
              setState(() => _testResult = null);
            }
            ref.read(tailscaleDiscoveryServiceProvider).invalidateTokenCache();
            await ref.notifier(tailscaleSettingsProvider).setClientSecret(value);
          },
        ),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    // Watch locale so labels react immediately when language changes in settings.
    ref.watch(settingsProvider.select((s) => s.locale));
    final settings = ref.watch(tailscaleSettingsProvider);
    _syncControllersIfNeeded(settings);

    final isDesktop = checkPlatformIsDesktop();
    final strings = _TailscaleStrings.current();
    final theme = Theme.of(context);
    final borderRadius = theme.inputDecorationTheme.borderRadius;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Divider(height: 25),
        _TailscaleBooleanEntry(
          label: strings.title,
          value: settings.enabled,
          onChanged: (enabled) async {
            await ref.notifier(tailscaleSettingsProvider).setEnabled(enabled);
            if (enabled) {
              unawaited(ref.global.dispatchAsync(StartTailscaleScan()));
            }
          },
        ),
        AnimatedCrossFade(
          crossFadeState: settings.enabled ? CrossFadeState.showSecond : CrossFadeState.showFirst,
          duration: const Duration(milliseconds: 200),
          alignment: Alignment.topLeft,
          firstChild: const SizedBox.shrink(),
          secondChild: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (!isDesktop) ..._buildOAuthFields(strings),
              _TailscaleEntry(
                label: strings.connectionTest,
                child: TextButton(
                  style: TextButton.styleFrom(
                    backgroundColor: theme.inputDecorationTheme.fillColor,
                    shape: RoundedRectangleBorder(borderRadius: borderRadius),
                    foregroundColor: theme.colorScheme.onSurface,
                  ),
                  onPressed: _testing ? null : () async => await _runTestConnection(),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 5),
                    child: _testing
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : Text(
                            strings.testButton,
                            style: theme.textTheme.titleMedium,
                            textAlign: TextAlign.center,
                          ),
                  ),
                ),
              ),
              if (_testResult != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 15),
                  child: Text(
                    _testResult!.success
                        ? strings.connectedCount(_testResult!.onlineDeviceCount, _testResult!.method)
                        : strings.connectionFailed(_testResult!.errorMessage ?? ''),
                    style: TextStyle(
                      color: _testResult!.success ? theme.colorScheme.primary : theme.colorScheme.warning,
                    ),
                  ),
                ),
              if (isDesktop) ...[
                _TailscaleEntry(
                  label: strings.webApiFallback,
                  child: TextButton(
                    style: TextButton.styleFrom(
                      backgroundColor: theme.inputDecorationTheme.fillColor,
                      shape: RoundedRectangleBorder(borderRadius: borderRadius),
                      foregroundColor: theme.colorScheme.onSurface,
                    ),
                    onPressed: () {
                      setState(() => _showDesktopWebApiFallback = !_showDesktopWebApiFallback);
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 5),
                      child: Icon(_showDesktopWebApiFallback ? Icons.expand_less : Icons.expand_more),
                    ),
                  ),
                ),
                AnimatedCrossFade(
                  crossFadeState: _showDesktopWebApiFallback ? CrossFadeState.showSecond : CrossFadeState.showFirst,
                  duration: const Duration(milliseconds: 200),
                  alignment: Alignment.topLeft,
                  firstChild: const SizedBox.shrink(),
                  secondChild: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: _buildOAuthFields(strings),
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _TailscaleEntry extends StatelessWidget {
  final String label;
  final Widget child;

  const _TailscaleEntry({
    required this.label,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 15),
      child: Row(
        children: [
          Expanded(
            child: Text(label),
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

class _TailscaleBooleanEntry extends StatelessWidget {
  final String label;
  final bool value;
  final ValueChanged<bool> onChanged;

  const _TailscaleBooleanEntry({
    required this.label,
    required this.value,
    required this.onChanged,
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
      return _TailscaleEntry(
        label: label,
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

    return _TailscaleEntry(
      label: label,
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

class _TailscaleStrings {
  final String title;
  final String tailnet;
  final String clientId;
  final String clientSecret;
  final String connectionTest;
  final String testButton;
  final String webApiFallback;
  final String Function(int count, TailscaleDiscoveryMethod? method) connectedCount;
  final String Function(String reason) connectionFailed;

  const _TailscaleStrings({
    required this.title,
    required this.tailnet,
    required this.clientId,
    required this.clientSecret,
    required this.connectionTest,
    required this.testButton,
    required this.webApiFallback,
    required this.connectedCount,
    required this.connectionFailed,
  });

  static _TailscaleStrings current() {
    return switch (LocaleSettings.currentLocale) {
      AppLocale.zhCn => _zhCn,
      AppLocale.zhHk || AppLocale.zhTw => _zhTw,
      _ => _en,
    };
  }

  static final _zhCn = _TailscaleStrings(
    title: 'Tailscale 发现',
    tailnet: 'Tailnet',
    clientId: 'OAuth Client ID',
    clientSecret: 'OAuth Client Secret',
    connectionTest: '连接测试',
    testButton: '测试连接',
    webApiFallback: 'Web API 备用凭据',
    connectedCount: (count, method) => switch (method) {
      TailscaleDiscoveryMethod.cli => '连接成功（本机 CLI）：检测到 $count 台在线设备',
      TailscaleDiscoveryMethod.webApi => '连接成功（Web API）：检测到 $count 台在线设备',
      null => '连接成功：检测到 $count 台在线设备',
    },
    connectionFailed: (reason) => reason.isEmpty ? '连接失败' : '连接失败：$reason',
  );

  static final _zhTw = _TailscaleStrings(
    title: 'Tailscale 探索',
    tailnet: 'Tailnet',
    clientId: 'OAuth Client ID',
    clientSecret: 'OAuth Client Secret',
    connectionTest: '連線測試',
    testButton: '測試連線',
    webApiFallback: 'Web API 備用憑證',
    connectedCount: (count, method) => switch (method) {
      TailscaleDiscoveryMethod.cli => '連線成功（本機 CLI）：偵測到 $count 台線上裝置',
      TailscaleDiscoveryMethod.webApi => '連線成功（Web API）：偵測到 $count 台線上裝置',
      null => '連線成功：偵測到 $count 台線上裝置',
    },
    connectionFailed: (reason) => reason.isEmpty ? '連線失敗' : '連線失敗：$reason',
  );

  static final _en = _TailscaleStrings(
    title: 'Tailscale Discovery',
    tailnet: 'Tailnet',
    clientId: 'OAuth Client ID',
    clientSecret: 'OAuth Client Secret',
    connectionTest: 'Connection',
    testButton: 'Test',
    webApiFallback: 'Web API Fallback',
    connectedCount: (count, method) {
      final deviceText = count == 1 ? '1 online device detected' : '$count online devices detected';
      return switch (method) {
        TailscaleDiscoveryMethod.cli => 'Connected (Local CLI): $deviceText',
        TailscaleDiscoveryMethod.webApi => 'Connected (Web API): $deviceText',
        null => 'Connected: $deviceText',
      };
    },
    connectionFailed: (reason) => reason.isEmpty ? 'Connection failed' : 'Connection failed: $reason',
  );
}
