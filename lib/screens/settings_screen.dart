import 'dart:io' show Platform;
import '../widgets/bedtime_settings.dart';
import '../widgets/notification_settings.dart';
import '../features/files/presentation/ocr_controls.dart';
import '../widgets/miuix_controls.dart';
import 'dart:async';

import 'package:flutter/material.dart';

import '../app_info.dart';
import '../features/planner/planner_reminders.dart';
import '../models/ai_settings.dart';
import '../models/sync_settings.dart';
import '../theme/app_theme.dart';
import '../utils/ai_settings_service.dart';
import '../utils/app_localizations.dart';
import '../utils/app_preferences_service.dart';
import '../utils/cloud_sync_service.dart';
import '../utils/data_backup_service.dart';
import '../utils/pocketbase_auth_service.dart';
import '../utils/sync_settings_service.dart';
import '../widgets/app_components.dart';
import '../widgets/responsive_scaffold.dart';

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context) =>
      const ScaffoldMessenger(child: _SettingsPage());
}

class _SettingsPage extends StatefulWidget {
  const _SettingsPage();
  @override
  State<_SettingsPage> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<_SettingsPage> {
  final SyncSettingsService _settingsService = SyncSettingsService();
  final AiSettingsService _aiSettingsService = AiSettingsService();
  final AppPreferencesService _preferencesService =
      AppPreferencesService.instance;
  final PocketBaseAuthService _authService = PocketBaseAuthService();
  final DataBackupService _backupService = DataBackupService();

  late final TextEditingController _serverController;
  late final TextEditingController _usernameController;
  late final TextEditingController _passwordController;
  late final TextEditingController _aiBaseUrlController;
  late final TextEditingController _aiApiKeyController;
  late final TextEditingController _aiModelController;

  bool _isLoading = true;
  bool _isSubmitting = false;
  bool _isExportingData = false;
  bool _isImportingData = false;
  bool _obscurePassword = true;
  bool _obscureAiApiKey = true;
  PocketBaseSession? _session;
  AppPreferences _preferences = const AppPreferences(
    interfaceLanguageMode: InterfaceLanguageMode.chinese,
  );

  @override
  void initState() {
    super.initState();
    _serverController = TextEditingController();
    _usernameController = TextEditingController();
    _passwordController = TextEditingController();
    _aiBaseUrlController = TextEditingController();
    _aiApiKeyController = TextEditingController();
    _aiModelController = TextEditingController();
    _loadSettings();
  }

  @override
  void dispose() {
    _serverController.dispose();
    _usernameController.dispose();
    _passwordController.dispose();
    _aiBaseUrlController.dispose();
    _aiApiKeyController.dispose();
    _aiModelController.dispose();
    super.dispose();
  }

  Future<void> _loadSettings() async {
    final results = await Future.wait<Object>([
      _settingsService.load(),
      _aiSettingsService.load(),
      _preferencesService.load(),
    ]);
    final settings = results[0] as SyncSettings;
    final aiSettings = results[1] as AiSettings;
    final preferences = results[2] as AppPreferences;
    if (!mounted) {
      return;
    }
    setState(() {
      _serverController.text = settings.serverUrl;
      _usernameController.text = settings.username;
      _passwordController.text = settings.password;
      _aiBaseUrlController.text = aiSettings.baseUrl;
      _aiApiKeyController.text = aiSettings.apiKey;
      _aiModelController.text = aiSettings.model;
      _preferences = preferences;
      _session = PocketBaseSession(
        serverUrl: settings.serverUrl.trim(),
        username: settings.username.trim(),
        isLoggedIn: false,
      );
      _isLoading = false;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_loadSession(settings));
    });
  }

  Future<void> _loadSession(SyncSettings settings) async {
    final session = await _authService.loadSession(settings);
    if (!mounted) {
      return;
    }
    setState(() {
      _session = session;
    });
  }

  SyncSettings get _currentSettings => SyncSettings(
    serverUrl: _serverController.text,
    username: _usernameController.text,
    password: _passwordController.text,
  );

  AiSettings get _currentAiSettings => AiSettings(
    baseUrl: _aiBaseUrlController.text,
    apiKey: _aiApiKeyController.text,
    model: _aiModelController.text,
  );

  Future<void> _saveOnly() async {
    await _settingsService.save(_currentSettings);
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(context.l10n.serverConfigSaved)));
  }

  Future<void> _saveAiSettings() async {
    await _aiSettingsService.save(_currentAiSettings);
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(context.l10n.aiConfigSaved)));
  }

  Future<void> _savePreferences(AppPreferences preferences) async {
    final dayChanged = preferences.lateRollover != _preferences.lateRollover;
    await _preferencesService.save(preferences);
    if (dayChanged && Platform.isAndroid) {
      await BedtimeSettings.refreshDayBoundary();
    }
    if (!mounted) {
      return;
    }
    setState(() {
      _preferences = preferences;
    });
    if (dayChanged) {
      try {
        await PlanReminders.refreshHabitDays();
      } catch (_) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                context.l10n.ui(
                  '换日设置已保存，习惯提醒未刷新',
                  'Day boundary saved. Habit reminders were not updated.',
                  '日付の切り替え設定を保存しましたが、習慣の通知は更新されませんでした。',
                ),
              ),
            ),
          );
        }
        return;
      }
    }
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 1),
          content: Text(context.l10n.preferencesSaved),
        ),
      );
  }

  Future<void> _loginOrAskRegister() async {
    final l10n = context.l10n;
    final settings = _currentSettings;
    if (!settings.isConfigured) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.enterServerFirst)));
      return;
    }

    setState(() {
      _isSubmitting = true;
    });

    try {
      final result = await _authService.login(settings);
      await _applyLoginSuccess(settings, result, successMessage: l10n.signedIn);
    } on PocketBaseCredentialException {
      if (!mounted) {
        return;
      }
      final shouldRegister =
          await showDialog<bool>(
            context: context,
            builder: (context) => MiuixPrompt(
              title: Text(l10n.signInFailed),
              content: Text(l10n.signInFailedBody(settings.username.trim())),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(context).pop(false),
                  child: Text(l10n.cancel),
                ),
                FilledButton(
                  onPressed: () => Navigator.of(context).pop(true),
                  child: Text(l10n.createAccount),
                ),
              ],
            ),
          ) ??
          false;

      if (!shouldRegister) {
        return;
      }

      final result = await _authService.registerAndLogin(settings);
      await _applyLoginSuccess(
        settings,
        result,
        successMessage: l10n.accountCreated,
      );
    } on PocketBaseAuthException catch (error) {
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.localizeError(error.message))),
      );
    } on CloudSyncException catch (error) {
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.localizeError(error.message))),
      );
    } finally {
      if (mounted) {
        setState(() {
          _isSubmitting = false;
        });
      }
    }
  }

  Future<void> _applyLoginSuccess(
    SyncSettings settings,
    PocketBaseAuthResult result, {
    required String successMessage,
  }) async {
    final normalizedSettings = settings.copyWith(serverUrl: result.serverUrl);
    await _settingsService.save(normalizedSettings);
    await CloudSyncService.instance.syncNow(throwOnError: true);
    final session = await _authService.loadSession(normalizedSettings);
    if (!mounted) {
      return;
    }
    setState(() {
      _serverController.text = result.serverUrl;
      _session = session;
    });
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(successMessage)));
  }

  Future<void> _logout() async {
    final settings = _currentSettings;
    if (settings.serverUrl.trim().isNotEmpty) {
      await _authService.logout(
        settings.serverUrl,
        username: settings.username,
      );
    }
    if (!mounted) {
      return;
    }
    setState(() {
      _session = PocketBaseSession(
        serverUrl: settings.serverUrl.trim(),
        username: settings.username.trim(),
        isLoggedIn: false,
      );
    });
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(context.l10n.signedOut)));
  }

  Future<void> _exportAllData() async {
    if (_isExportingData || _isImportingData) {
      return;
    }
    setState(() {
      _isExportingData = true;
    });
    try {
      final result = await _backupService.exportAllData();
      if (!mounted || result == null) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.dataExported(result.path))),
      );
    } on DataBackupException catch (error) {
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.localizeError(error.message))),
      );
    } finally {
      if (mounted) {
        setState(() {
          _isExportingData = false;
        });
      }
    }
  }

  Future<void> _importAllData() async {
    if (_isExportingData || _isImportingData) {
      return;
    }
    final confirmed =
        await showDialog<bool>(
          context: context,
          builder: (context) => MiuixPrompt(
            title: Text(context.l10n.importAllDataTitle),
            content: Text(context.l10n.importAllDataBody),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(false),
                child: Text(context.l10n.cancel),
              ),
              FilledButton(
                onPressed: () => Navigator.of(context).pop(true),
                child: Text(context.l10n.importAllData),
              ),
            ],
          ),
        ) ??
        false;
    if (!confirmed || !mounted) {
      return;
    }

    setState(() {
      _isImportingData = true;
    });
    try {
      final result = await _backupService.importAllData();
      if (!mounted || result == null) {
        return;
      }
      await showDialog<void>(
        context: context,
        builder: (context) => MiuixPrompt(
          title: Text(context.l10n.dataImported),
          content: Text(context.l10n.dataImportedBody),
          actions: [
            FilledButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(context.l10n.ok),
            ),
          ],
        ),
      );
    } on DataBackupException catch (error) {
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.localizeError(error.message))),
      );
    } finally {
      if (mounted) {
        setState(() {
          _isImportingData = false;
        });
      }
    }
  }

  Widget _panelHeader({
    required IconData icon,
    required Color color,
    required String title,
    required String body,
  }) {
    return Row(
      children: [
        Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.14),
            borderRadius: BorderRadius.circular(999),
          ),
          child: Icon(icon, color: color),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: Theme.of(
                  context,
                ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 3),
              Text(
                body,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: AppTheme.resolve(context, AppTheme.muted),
                  height: 1.35,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _appearanceSwitch() => MiuixSwitchTile(
    secondary: const Icon(Icons.dark_mode_outlined),
    title: Text(context.l10n.ui('深色模式', 'Dark mode', 'ダークモード')),
    value:
        _preferences.darkMode ??
        Theme.of(context).brightness == Brightness.dark,
    onChanged: (value) =>
        _savePreferences(_preferences.copyWith(darkMode: value)),
  );
  Widget _aboutHeading() => Align(
    alignment: AlignmentDirectional.centerStart,
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Semantics(
        header: true,
        child: Text(
          context.l10n.ui('关于应用', 'About', 'このアプリについて'),
          style: Theme.of(context).textTheme.titleMedium,
        ),
      ),
    ),
  );
  List<Widget> _notificationPanels() => [
    if (Platform.isAndroid || Platform.isMacOS) ...[
      const SizedBox(height: 12),
      const NotificationSettings(),
    ],
    if (Platform.isAndroid) ...[
      const SizedBox(height: 12),
      const BedtimeSettings(),
    ],
  ];

  Widget _appearancePanel() => AppPanel(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Text(
            context.l10n.ui('界面与显示', 'Appearance', '外観'),
            style: Theme.of(context).textTheme.titleMedium,
          ),
        ),
        ..._appearanceControls(),
        ListTile(
          leading: const Icon(Icons.rounded_corner),
          title: Text(context.l10n.ui('卡片圆角', 'Card corners', 'カードの角丸')),
          trailing: DropdownButton<int>(
            value: _preferences.cardRadiusPercent,
            items: [
              for (var n = 0; n <= 100; n += 10)
                DropdownMenuItem(value: n, child: Text('$n%')),
            ],
            onChanged: (n) {
              if (n != null) {
                _savePreferences(_preferences.copyWith(cardRadiusPercent: n));
              }
            },
          ),
        ),
      ],
    ),
  );
  List<Widget> _appearanceControls() => [
    _appearanceSwitch(),
    const OcrControls(),
    MiuixSwitchTile(
      secondary: const Icon(Icons.nights_stay_outlined),
      title: Text(
        context.l10n.ui('凌晨 4 点换日', 'Start the day at 4 AM', '午前4時に日付を切り替える'),
      ),
      subtitle: Text(
        context.l10n.ui(
          '开启后，00:00–03:59 计入前一天',
          'Count entries before 04:00 toward the previous day',
          '午前4時より前の記録は前日分として扱います',
        ),
      ),
      value: _preferences.lateRollover,
      onChanged: (v) =>
          _savePreferences(_preferences.copyWith(lateRollover: v)),
    ),
    MiuixSwitchTile(
      secondary: const Icon(Icons.motion_photos_off_outlined),
      title: Text(
        context.l10n.ui(
          '墨水屏 · 关闭界面动效',
          'E-ink · reduce motion',
          '電子ペーパー・動きを減らす',
        ),
      ),
      value: _preferences.stillMode,
      onChanged: (v) => _savePreferences(_preferences.copyWith(stillMode: v)),
    ),
    ListTile(
      leading: const Icon(Icons.format_size),
      title: Text(context.l10n.ui('界面字号', 'Interface text size', '画面の文字サイズ')),
      trailing: DropdownButton<int>(
        value: _preferences.uiPercent,
        items: [
          90,
          100,
          110,
          120,
          130,
          140,
        ].map((n) => DropdownMenuItem(value: n, child: Text('$n%'))).toList(),
        onChanged: (v) {
          if (v != null) {
            _savePreferences(_preferences.copyWith(uiPercent: v));
          }
        },
      ),
    ),

    _fontSizeSetting(),
  ];
  Widget _fontSizeSetting() {
    final label = context.l10n.ui(
      '笔记编辑字号',
      'Note editor font size',
      'ノート編集の文字サイズ',
    );
    return ListTile(
      title: Text(label),
      leading: const Icon(Icons.format_size),
      trailing: Text(
        '${_preferences.noteFontSize}',
        style: Theme.of(context).textTheme.titleMedium?.copyWith(
          fontWeight: FontWeight.w600,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
      onTap: () async {
        final key = GlobalKey<FormState>();
        var input = '${_preferences.noteFontSize}';
        final size = await showDialog<int>(
          context: context,
          builder: (dialog) {
            void submit() {
              if (key.currentState!.validate()) {
                Navigator.of(dialog).pop(int.parse(input.trim()));
              }
            }

            return MiuixPrompt(
              title: Text(label),
              content: Form(
                key: key,
                child: TextFormField(
                  autofocus: true,
                  initialValue: input,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(hintText: '10–48'),
                  onChanged: (v) => input = v,
                  onFieldSubmitted: (_) => submit(),
                  validator: (v) {
                    final n = int.tryParse(v?.trim() ?? '');
                    return n == null || n < 10 || n > 48
                        ? context.l10n.ui(
                            '请输入 10–48 的整数',
                            'Enter an integer from 10 to 48',
                            '10〜48の整数を入力',
                          )
                        : null;
                  },
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialog).pop(),
                  child: Text(context.l10n.cancel),
                ),
                FilledButton(onPressed: submit, child: Text(context.l10n.save)),
              ],
            );
          },
        );
        if (mounted && size != null) {
          await _savePreferences(_preferences.copyWith(noteFontSize: size));
        }
      },
    );
  }

  Widget _buildDataBackupPanel() {
    final isBusy = _isExportingData || _isImportingData;
    return AppPanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _panelHeader(
            icon: Icons.inventory_2_outlined,
            color: AppTheme.resolve(context, AppTheme.copper),
            title: context.l10n.localBackup,
            body: context.l10n.localBackupBody,
          ),
          const SizedBox(height: AppTheme.space3),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: isBusy ? null : _exportAllData,
              icon: const Icon(Icons.file_download_outlined),
              label: Text(
                _isExportingData
                    ? context.l10n.exportingData
                    : context.l10n.exportAllData,
              ),
            ),
          ),
          const SizedBox(height: AppTheme.space2),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: isBusy ? null : _importAllData,
              icon: const Icon(Icons.file_upload_outlined),
              label: Text(
                _isImportingData
                    ? context.l10n.importingData
                    : context.l10n.importAllData,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDesktopSettings(PocketBaseSession? session, bool isLoggedIn) {
    return AdaptiveWorkspace(
      primaryFlex: 5,
      secondaryFlex: 5,
      primary: ListView(
        children: [
          SectionHeader(
            eyebrow: context.l10n.ui('控制面板', 'Control panel', 'コントロールパネル'),
            title: context.l10n.syncSettingsTitle,
            description: context.l10n.syncSettingsDescription,
          ),
          const SizedBox(height: AppTheme.space3),
          AppPanel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _panelHeader(
                  icon: isLoggedIn
                      ? Icons.cloud_done_outlined
                      : Icons.cloud_off_outlined,
                  color: isLoggedIn
                      ? AppTheme.resolve(context, AppTheme.primary)
                      : AppTheme.resolve(context, AppTheme.copper),
                  title: isLoggedIn
                      ? context.l10n.syncOnline
                      : context.l10n.syncNotConnected,
                  body: isLoggedIn
                      ? context.l10n.signedInAs(session?.username ?? '')
                      : context.l10n.syncNotConnectedBody,
                ),
                if ((session?.serverUrl ?? '').isNotEmpty) ...[
                  const SizedBox(height: AppTheme.space2),
                  AppChip(
                    icon: Icons.dns_outlined,
                    label: session!.serverUrl,
                    color: AppTheme.resolve(context, AppTheme.steel),
                  ),
                ],
                const SizedBox(height: AppTheme.space3),
                TextField(
                  controller: _serverController,
                  keyboardType: TextInputType.url,
                  decoration: InputDecoration(
                    labelText: context.l10n.serverUrl,
                    hintText: '47.100.10.10:8090 or https://example.com',
                  ),
                ),
                const SizedBox(height: AppTheme.space2),
                TextField(
                  controller: _usernameController,
                  decoration: InputDecoration(labelText: context.l10n.username),
                ),
                const SizedBox(height: AppTheme.space2),
                TextField(
                  controller: _passwordController,
                  obscureText: _obscurePassword,
                  decoration: InputDecoration(
                    labelText: context.l10n.password,
                    suffixIcon: IconButton(
                      tooltip: _obscurePassword
                          ? context.l10n.showPassword
                          : context.l10n.hidePassword,
                      onPressed: () {
                        setState(() {
                          _obscurePassword = !_obscurePassword;
                        });
                      },
                      icon: Icon(
                        _obscurePassword
                            ? Icons.visibility_off
                            : Icons.visibility,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: AppTheme.space3),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: _isSubmitting ? null : _saveOnly,
                        child: Text(context.l10n.save),
                      ),
                    ),
                    const SizedBox(width: AppTheme.space2),
                    Expanded(
                      child: FilledButton(
                        onPressed: _isSubmitting ? null : _loginOrAskRegister,
                        child: Text(
                          _isSubmitting
                              ? context.l10n.connecting
                              : context.l10n.connect,
                        ),
                      ),
                    ),
                  ],
                ),
                if (isLoggedIn) ...[
                  const SizedBox(height: AppTheme.space2),
                  SizedBox(
                    width: double.infinity,
                    child: TextButton.icon(
                      onPressed: _isSubmitting ? null : _logout,
                      icon: const Icon(Icons.logout),
                      label: Text(context.l10n.signOut),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: AppTheme.space3),
          AppPanel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _panelHeader(
                  icon: Icons.tune_outlined,
                  color: AppTheme.resolve(context, AppTheme.steel),
                  title: context.l10n.interfaceLanguage,
                  body: context.l10n.interfaceLanguageBody,
                ),
                const SizedBox(height: AppTheme.space3),
                MiuixSegments<InterfaceLanguageMode>(
                  segments: [
                    ButtonSegment(
                      value: InterfaceLanguageMode.chinese,
                      label: Text(context.l10n.chineseUi),
                    ),
                    ButtonSegment(
                      value: InterfaceLanguageMode.english,
                      label: Text(context.l10n.englishUi),
                    ),
                    ButtonSegment(
                      value: InterfaceLanguageMode.japanese,
                      label: Text(context.l10n.japaneseUi),
                    ),
                  ],
                  selected: {_preferences.interfaceLanguageMode},
                  onSelectionChanged: (selection) {
                    _savePreferences(
                      _preferences.copyWith(
                        interfaceLanguageMode: selection.first,
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
          const SizedBox(height: AppTheme.space3),
          _appearancePanel(),
          ..._notificationPanels(),
          const SizedBox(height: 12),
          _buildDataBackupPanel(),
        ],
      ),
      secondary: ListView(
        children: [
          const SizedBox(height: AppTheme.space6),
          AppPanel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _panelHeader(
                  icon: Icons.auto_awesome_outlined,
                  color: AppTheme.resolve(context, AppTheme.primary),
                  title: context.l10n.aiService,
                  body: context.l10n.aiServiceBody,
                ),
                const SizedBox(height: AppTheme.space3),
                TextField(
                  controller: _aiBaseUrlController,
                  keyboardType: TextInputType.url,
                  decoration: InputDecoration(
                    labelText: context.l10n.aiBaseUrl,
                    hintText: AiSettings.defaultBaseUrl,
                  ),
                ),
                const SizedBox(height: AppTheme.space2),
                TextField(
                  controller: _aiModelController,
                  decoration: InputDecoration(
                    labelText: context.l10n.model,
                    hintText: AiSettings.defaultModel,
                  ),
                ),
                const SizedBox(height: AppTheme.space2),
                TextField(
                  controller: _aiApiKeyController,
                  obscureText: _obscureAiApiKey,
                  decoration: InputDecoration(
                    labelText: context.l10n.apiKey,
                    suffixIcon: IconButton(
                      tooltip: _obscureAiApiKey
                          ? context.l10n.showApiKey
                          : context.l10n.hideApiKey,
                      onPressed: () {
                        setState(() {
                          _obscureAiApiKey = !_obscureAiApiKey;
                        });
                      },
                      icon: Icon(
                        _obscureAiApiKey
                            ? Icons.visibility_off
                            : Icons.visibility,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: AppTheme.space3),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: _saveAiSettings,
                    icon: const Icon(Icons.save_outlined),
                    label: Text(context.l10n.saveAiSettings),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: AppTheme.space3),
          AppPanel(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Column(
              children: [
                _aboutHeading(),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    Icons.info_outline,
                    color: AppTheme.resolve(context, AppTheme.primary),
                  ),
                  title: Text(context.l10n.version),
                  subtitle: const Text(appVersion),
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    Icons.person_outline,
                    color: AppTheme.resolve(context, AppTheme.primary),
                  ),
                  title: Text(context.l10n.developer),
                  subtitle: const Text(appDeveloperName),
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    Icons.code_outlined,
                    color: AppTheme.resolve(context, AppTheme.primary),
                  ),
                  title: Text(context.l10n.githubRepository),
                  subtitle: const Text(appGithubUrl),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    final session = _session;
    final isLoggedIn = session?.isLoggedIn ?? false;

    return Scaffold(
      appBar: AppBar(title: Text(context.l10n.settings)),
      body: SafeArea(
        child: isDesktopLayout(context)
            ? _buildDesktopSettings(session, isLoggedIn)
            : ListView(
                padding: const EdgeInsets.fromLTRB(
                  AppTheme.pagePadding,
                  8,
                  AppTheme.pagePadding,
                  28,
                ),
                children: [
                  PageIntro(
                    eyebrow: context.l10n.ui(
                      '控制面板',
                      'Control panel',
                      'コントロールパネル',
                    ),
                    title: context.l10n.syncSettingsTitle,
                    description: context.l10n.syncSettingsDescription,
                  ),
                  const SizedBox(height: 18),
                  AppPanel(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Container(
                              width: 44,
                              height: 44,
                              decoration: BoxDecoration(
                                color: isLoggedIn
                                    ? AppTheme.resolve(
                                        context,
                                        AppTheme.primarySoft,
                                      )
                                    : AppTheme.resolve(
                                        context,
                                        AppTheme.copperSoft,
                                      ),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Icon(
                                isLoggedIn
                                    ? Icons.cloud_done_outlined
                                    : Icons.cloud_off_outlined,
                                color: isLoggedIn
                                    ? AppTheme.resolve(
                                        context,
                                        AppTheme.primary,
                                      )
                                    : AppTheme.resolve(
                                        context,
                                        AppTheme.copper,
                                      ),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    isLoggedIn
                                        ? context.l10n.syncOnline
                                        : context.l10n.syncNotConnected,
                                    style: Theme.of(context)
                                        .textTheme
                                        .titleMedium
                                        ?.copyWith(fontWeight: FontWeight.w700),
                                  ),
                                  const SizedBox(height: 3),
                                  Text(
                                    isLoggedIn
                                        ? context.l10n.signedInAs(
                                            session?.username ?? '',
                                          )
                                        : context.l10n.syncNotConnectedBody,
                                    style: Theme.of(context)
                                        .textTheme
                                        .bodyMedium
                                        ?.copyWith(
                                          color: AppTheme.resolve(
                                            context,
                                            AppTheme.muted,
                                          ),
                                          height: 1.35,
                                        ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        if ((session?.serverUrl ?? '').isNotEmpty) ...[
                          const SizedBox(height: 12),
                          AppChip(
                            icon: Icons.dns_outlined,
                            label: session!.serverUrl,
                            color: AppTheme.resolve(context, AppTheme.steel),
                          ),
                        ],
                        const SizedBox(height: 18),
                        TextField(
                          controller: _serverController,
                          keyboardType: TextInputType.url,
                          decoration: InputDecoration(
                            labelText: context.l10n.serverUrl,
                            hintText:
                                '47.100.10.10:8090 or https://example.com',
                          ),
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          controller: _usernameController,
                          decoration: InputDecoration(
                            labelText: context.l10n.username,
                          ),
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          controller: _passwordController,
                          obscureText: _obscurePassword,
                          decoration: InputDecoration(
                            labelText: context.l10n.password,
                            suffixIcon: IconButton(
                              tooltip: _obscurePassword
                                  ? context.l10n.showPassword
                                  : context.l10n.hidePassword,
                              onPressed: () {
                                setState(() {
                                  _obscurePassword = !_obscurePassword;
                                });
                              },
                              icon: Icon(
                                _obscurePassword
                                    ? Icons.visibility_off
                                    : Icons.visibility,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 16),
                        Row(
                          children: [
                            Expanded(
                              child: OutlinedButton(
                                onPressed: _isSubmitting ? null : _saveOnly,
                                child: Text(context.l10n.save),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: FilledButton(
                                onPressed: _isSubmitting
                                    ? null
                                    : _loginOrAskRegister,
                                child: Text(
                                  _isSubmitting
                                      ? context.l10n.connecting
                                      : context.l10n.connect,
                                ),
                              ),
                            ),
                          ],
                        ),
                        if (isLoggedIn) ...[
                          const SizedBox(height: 12),
                          SizedBox(
                            width: double.infinity,
                            child: TextButton.icon(
                              onPressed: _isSubmitting ? null : _logout,
                              icon: const Icon(Icons.logout),
                              label: Text(context.l10n.signOut),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  _appearancePanel(),
                  ..._notificationPanels(),
                  const SizedBox(height: 12),
                  _buildDataBackupPanel(),
                  const SizedBox(height: 12),
                  AppPanel(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Container(
                              width: 44,
                              height: 44,
                              decoration: BoxDecoration(
                                color: AppTheme.resolve(
                                  context,
                                  AppTheme.steelSoft,
                                ),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Icon(
                                Icons.tune_outlined,
                                color: AppTheme.resolve(
                                  context,
                                  AppTheme.steel,
                                ),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    context.l10n.interfaceLanguage,
                                    style: Theme.of(context)
                                        .textTheme
                                        .titleMedium
                                        ?.copyWith(fontWeight: FontWeight.w700),
                                  ),
                                  const SizedBox(height: 3),
                                  Text(
                                    context.l10n.interfaceLanguageBody,
                                    style: Theme.of(context)
                                        .textTheme
                                        .bodyMedium
                                        ?.copyWith(
                                          color: AppTheme.resolve(
                                            context,
                                            AppTheme.muted,
                                          ),
                                          height: 1.35,
                                        ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 16),
                        Text(
                          context.l10n.interfaceLanguage,
                          style: Theme.of(context).textTheme.labelLarge,
                        ),
                        const SizedBox(height: 8),
                        MiuixSegments<InterfaceLanguageMode>(
                          segments: [
                            ButtonSegment(
                              value: InterfaceLanguageMode.chinese,
                              label: Text(context.l10n.chineseUi),
                            ),
                            ButtonSegment(
                              value: InterfaceLanguageMode.english,
                              label: Text(context.l10n.englishUi),
                            ),
                            ButtonSegment(
                              value: InterfaceLanguageMode.japanese,
                              label: Text(context.l10n.japaneseUi),
                            ),
                          ],
                          selected: {_preferences.interfaceLanguageMode},
                          onSelectionChanged: (selection) {
                            _savePreferences(
                              _preferences.copyWith(
                                interfaceLanguageMode: selection.first,
                              ),
                            );
                          },
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  AppPanel(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Container(
                              width: 44,
                              height: 44,
                              decoration: BoxDecoration(
                                color: AppTheme.resolve(
                                  context,
                                  AppTheme.primarySoft,
                                ),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Icon(
                                Icons.auto_awesome_outlined,
                                color: AppTheme.resolve(
                                  context,
                                  AppTheme.primary,
                                ),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    context.l10n.aiService,
                                    style: Theme.of(context)
                                        .textTheme
                                        .titleMedium
                                        ?.copyWith(fontWeight: FontWeight.w700),
                                  ),
                                  const SizedBox(height: 3),
                                  Text(
                                    context.l10n.aiServiceBody,
                                    style: Theme.of(context)
                                        .textTheme
                                        .bodyMedium
                                        ?.copyWith(
                                          color: AppTheme.resolve(
                                            context,
                                            AppTheme.muted,
                                          ),
                                          height: 1.35,
                                        ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 18),
                        TextField(
                          controller: _aiBaseUrlController,
                          keyboardType: TextInputType.url,
                          decoration: InputDecoration(
                            labelText: context.l10n.aiBaseUrl,
                            hintText: AiSettings.defaultBaseUrl,
                          ),
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          controller: _aiModelController,
                          decoration: InputDecoration(
                            labelText: context.l10n.model,
                            hintText: AiSettings.defaultModel,
                          ),
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          controller: _aiApiKeyController,
                          obscureText: _obscureAiApiKey,
                          decoration: InputDecoration(
                            labelText: context.l10n.apiKey,
                            suffixIcon: IconButton(
                              tooltip: _obscureAiApiKey
                                  ? context.l10n.showApiKey
                                  : context.l10n.hideApiKey,
                              onPressed: () {
                                setState(() {
                                  _obscureAiApiKey = !_obscureAiApiKey;
                                });
                              },
                              icon: Icon(
                                _obscureAiApiKey
                                    ? Icons.visibility_off
                                    : Icons.visibility,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 16),
                        SizedBox(
                          width: double.infinity,
                          child: FilledButton.icon(
                            onPressed: _saveAiSettings,
                            icon: const Icon(Icons.save_outlined),
                            label: Text(context.l10n.saveAiSettings),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  AppPanel(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                    child: Column(
                      children: [
                        _aboutHeading(),
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(
                            Icons.info_outline,
                            color: AppTheme.resolve(context, AppTheme.primary),
                          ),
                          title: Text(context.l10n.version),
                          subtitle: const Text(appVersion),
                        ),
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(
                            Icons.person_outline,
                            color: AppTheme.resolve(context, AppTheme.primary),
                          ),
                          title: Text(context.l10n.developer),
                          subtitle: const Text(appDeveloperName),
                        ),
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(
                            Icons.code_outlined,
                            color: AppTheme.resolve(context, AppTheme.primary),
                          ),
                          title: Text(context.l10n.githubRepository),
                          subtitle: const Text(appGithubUrl),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}
