import 'features/planner/planner_reminders.dart';
import 'widgets/app_components.dart';
import 'features/planner/widget_bridge.dart';
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:receive_sharing_intent/receive_sharing_intent.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'app_info.dart';
import 'utils/record_day.dart';
import 'features/planner/planner_screen.dart';
import 'features/files/data/file_library_service.dart';
import 'features/files/presentation/files_screen.dart';
import 'models/time_event.dart';
import 'screens/event_list_screen.dart';
import 'screens/note_list_screen.dart';
import 'screens/statistics_screen.dart';
import 'screens/todo_screen.dart';
import 'screens/welcome_screen.dart';
import 'theme/app_theme.dart';
import 'utils/app_localizations.dart';
import 'utils/app_preferences_service.dart';
import 'utils/cloud_sync_service.dart';
import 'utils/notification_service.dart';
import 'utils/persistence.dart';
import 'widgets/page_fab.dart';
import 'widgets/responsive_scaffold.dart';

const _welcomeSeenKey = 'welcome_seen_v3';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  }
  await NotificationService.instance.initialize();
  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<AppPreferences>(
      valueListenable: AppPreferencesService.instance.notifier,
      builder: (context, preferences, _) {
        final l10n = AppLocalizations(preferences);
        return MaterialApp(
          title: '$appDisplayName $appVersion',
          localizationsDelegates:
              FlutterQuillLocalizations.localizationsDelegates,
          locale: l10n.locale,
          supportedLocales: FlutterQuillLocalizations.supportedLocales,
          theme: AppTheme.light(
            still: preferences.stillMode,
            cardRadiusPercent: preferences.cardRadiusPercent,
          ),
          darkTheme: AppTheme.light(
            dark: true,
            still: preferences.stillMode,
            cardRadiusPercent: preferences.cardRadiusPercent,
          ),
          themeAnimationDuration: preferences.stillMode
              ? Duration.zero
              : kThemeAnimationDuration,
          builder: (context, child) {
            final media = MediaQuery.of(context);
            return MediaQuery(
              data: media.copyWith(
                disableAnimations:
                    preferences.stillMode || media.disableAnimations,
                textScaler: _InterfaceScale(
                  media.textScaler,
                  preferences.uiPercent,
                ),
              ),
              child: RecordDayClock(
                hour: preferences.lateRollover ? 4 : 0,
                child: child!,
              ),
            );
          },
          themeMode: preferences.darkMode == null
              ? ThemeMode.system
              : preferences.darkMode!
              ? ThemeMode.dark
              : ThemeMode.light,
          home: AppBootstrap(appTitle: l10n.appName),
        );
      },
    );
  }
}

class AppBootstrap extends StatefulWidget {
  const AppBootstrap({super.key, required this.appTitle});

  final String appTitle;

  @override
  State<AppBootstrap> createState() => _AppBootstrapState();
}

class _AppBootstrapState extends State<AppBootstrap> {
  bool? _showWelcome;

  @override
  void initState() {
    super.initState();
    _loadWelcomeState();
  }

  Future<void> _loadWelcomeState() async {
    final prefs = await SharedPreferences.getInstance();
    await AppPreferencesService.instance.load();
    if (!mounted) {
      return;
    }
    setState(() {
      _showWelcome = !(prefs.getBool(_welcomeSeenKey) ?? false);
    });
  }

  Future<void> _dismissWelcome() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_welcomeSeenKey, true);
    if (!mounted) {
      return;
    }
    setState(() {
      _showWelcome = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final showWelcome = _showWelcome;
    if (showWelcome == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (showWelcome) {
      return WelcomeScreen(onContinue: _dismissWelcome);
    }
    return MyHomePage(title: widget.appTitle);
  }
}

class MyHomePage extends StatefulWidget {
  const MyHomePage({super.key, required this.title});

  final String title;

  @override
  State<MyHomePage> createState() => _MyHomePageState();
}

class _MyHomePageState extends State<MyHomePage> with WidgetsBindingObserver {
  static const _foregroundSyncInterval = Duration(minutes: 1);

  final FileLibraryService _fileLibraryService = FileLibraryService();
  final GlobalKey<NoteListScreenState> _notesKey =
      GlobalKey<NoteListScreenState>();
  final GlobalKey<TodoScreenState> _todosKey = GlobalKey<TodoScreenState>();
  final GlobalKey<FilesScreenState> _filesKey = GlobalKey<FilesScreenState>();
  final PageFabController _fabController = PageFabController();
  late final PageController _pageController;
  int _currentIndex = 0;
  List<TimeEvent> _events = [];
  Set<String> _selectedIds = {};
  bool _isSelectionMode = false;
  bool _isLoading = true;
  bool _isRefreshingCurrentPage = false;
  bool _isResyncingPageAfterResize = false;
  Size? _lastViewSize;
  Timer? _foregroundSyncTimer;
  Timer? _navigationTimer;
  int _eventGeneration = 0;
  bool _refreshQueued = false;
  void _refreshAfterNavigation() {
    _navigationTimer?.cancel();
    _navigationTimer = Timer(const Duration(milliseconds: 300), () {
      if (mounted &&
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        unawaited(_refreshCurrentPage(force: false));
      }
    });
  }

  StreamSubscription<List<SharedMediaFile>>? _shareSubscription;

  @override
  void initState() {
    super.initState();
    _pageController = PageController();
    WidgetsBinding.instance.addObserver(this);
    _bootstrap();
    if (Platform.isAndroid || Platform.isMacOS) {
      MatrixWidgetBridge.channel.setMethodCallHandler((call) async {
        if (call.method == 'habitChanged') {
          CloudSyncService.instance.plannerRevision.value++;
          CloudSyncService.instance.scheduleSync();
        }
        if (call.method == 'available') await _openWidgetAction();
      });
      WidgetsBinding.instance.addPostFrameCallback((_) => _openWidgetAction());
    }
    _listenForSharedContent();
    _startForegroundSync();
  }

  void _startForegroundSync() {
    _foregroundSyncTimer?.cancel();
    if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    _foregroundSyncTimer = Timer.periodic(_foregroundSyncInterval, (_) {
      if (Platform.isMacOS) unawaited(PlanReminders.refreshMac(daily: true));
      unawaited(_refreshCurrentPage(force: false));
    });
  }

  @override
  void dispose() {
    if (Platform.isAndroid || Platform.isMacOS) {
      MatrixWidgetBridge.channel.setMethodCallHandler(null);
    }
    WidgetsBinding.instance.removeObserver(this);
    _fabController.dispose();
    _pageController.dispose();
    _foregroundSyncTimer?.cancel();
    _navigationTimer?.cancel();
    _shareSubscription?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foregroundSyncTimer?.cancel();
    _navigationTimer?.cancel();
    if (state == AppLifecycleState.resumed) {
      _startForegroundSync();
      if (Platform.isMacOS) unawaited(PlanReminders.refreshMac());
      unawaited(_refreshCurrentPage(force: false));
    }
  }

  MaterialPageRoute<void>? _widgetRoute;
  Future<void> _openWidgetAction() async {
    if (!mounted) return;
    final action = await MatrixWidgetBridge.channel.invokeMethod<String>(
      'consume',
    );
    if (action == null || !mounted) return;
    final nav = Navigator.of(context);
    final old = _widgetRoute;
    if (old != null && old.isActive) {
      nav.popUntil(
        (route) =>
            route == old ||
            route.isFirst ||
            route.popDisposition == RoutePopDisposition.doNotPop,
      );
      if (old.isCurrent) nav.removeRoute(old);
    }
    unawaited(
      nav.push<void>(
        _widgetRoute = MaterialPageRoute<void>(
          settings: const RouteSettings(name: '/matrix-widget'),
          builder: (_) => Scaffold(
            appBar: AppBar(title: Text(context.l10n.planMatrix)),
            body: PlannerScreen(widgetAction: action),
          ),
        ),
      ),
    );
  }

  Future<void> _bootstrap() async {
    await _loadEvents();
    if (Platform.isMacOS) {
      unawaited(MatrixWidgetBridge.refresh());
      unawaited(PlanReminders.refreshMac());
    }
    unawaited(_syncAndReload());
  }

  Future<void> _syncAndReload() async {
    await CloudSyncService.instance.syncNow();
    await _loadEvents();
  }

  Future<void> _refreshEntries({bool force = true}) async {
    await CloudSyncService.instance.syncNow(force: force);
    await _loadEvents();
  }

  Future<void> _refreshCurrentPage({bool force = true}) async {
    if (_isRefreshingCurrentPage) {
      _refreshQueued = true;
      return;
    }
    if (_isSelectionMode) {
      return;
    }
    _isRefreshingCurrentPage = true;
    try {
      switch (_currentIndex) {
        case 0:
        case 1:
          await _refreshEntries(force: force);
        case 2:
          await _notesKey.currentState?.refreshFromCloud(force: force);
        case 3:
          await _todosKey.currentState?.refreshFromCloud(force: force);
        case 4:
          await _filesKey.currentState?.refreshFromCloud(force: force);
        case 5:
          await CloudSyncService.instance.syncNow(force: force);
      }
    } finally {
      _isRefreshingCurrentPage = false;
      if (mounted && _refreshQueued) {
        _refreshQueued = false;
        _refreshAfterNavigation();
      }
    }
  }

  Future<void> _loadEvents() async {
    final request = ++_eventGeneration;
    final events = await PersistenceService().loadEvents();
    if (!mounted || request != _eventGeneration) {
      return;
    }
    setState(() {
      _events = events;
      _isLoading = false;
    });
  }

  void _listenForSharedContent() {
    if (!Platform.isAndroid && !Platform.isIOS) {
      return;
    }
    _shareSubscription = ReceiveSharingIntent.instance.getMediaStream().listen(
      _handleSharedMedia,
    );
    unawaited(
      ReceiveSharingIntent.instance.getInitialMedia().then((media) {
        if (media.isNotEmpty) {
          _handleSharedMedia(media);
          ReceiveSharingIntent.instance.reset();
        }
      }),
    );
  }

  Future<void> _handleSharedMedia(List<SharedMediaFile> media) async {
    if (media.isEmpty) {
      return;
    }
    var imported = 0;
    try {
      for (final item in media) {
        if (item.type == SharedMediaType.text ||
            item.type == SharedMediaType.url) {
          final text = item.path.trim();
          if (text.isEmpty) {
            continue;
          }
          await _fileLibraryService.addSharedText(text);
        } else {
          await _fileLibraryService.addFile(item.path, mimeType: item.mimeType);
        }
        imported++;
      }
      await _filesKey.currentState?.refresh();
      if (!mounted || imported == 0) {
        return;
      }
      _navigateToFilesTab();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.addedItemsToFiles(imported))),
      );
    } on FileLibraryException catch (error) {
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.localizeError(error.message))),
      );
    }
  }

  void _navigateToFilesTab() {
    const filesIndex = 4;
    if (_currentIndex == filesIndex) {
      return;
    }
    _onNavigate(filesIndex);
  }

  Future<bool> _addEvent(TimeEvent event) async {
    try {
      await PersistenceService().addEvent(event);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              context.l10n.ui(
                '保存失败，已保留输入，请重试',
                'Save failed. Your changes are preserved. Try again.',
                '保存に失敗しました。入力内容は残っています。再試行してください。',
              ),
            ),
          ),
        );
      }
      return false;
    }
    if (mounted) {
      _eventGeneration++;
      setState(
        () => _events = [event, ..._events.where((e) => e.id != event.id)],
      );
    }
    return true;
  }

  void _deleteSelected(Set<String> selectedIds) {
    setState(() {
      _selectedIds = selectedIds;
    });
  }

  void _toggleSelectionMode() {
    setState(() {
      _isSelectionMode = !_isSelectionMode;
      if (!_isSelectionMode) {
        _selectedIds.clear();
      }
    });
  }

  Future<void> _performDelete() async {
    if (_selectedIds.isEmpty) {
      return;
    }

    final shouldDelete =
        await showDialog<bool>(
          context: context,
          builder: (context) => MiuixPrompt(
            title: Text(context.l10n.deleteSelectedEntries),
            content: Text(
              context.l10n.deleteEntriesMessage(_selectedIds.length),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(false),
                child: Text(context.l10n.cancel),
              ),
              FilledButton(
                onPressed: () => Navigator.of(context).pop(true),
                child: Text(context.l10n.delete),
              ),
            ],
          ),
        ) ??
        false;

    if (!shouldDelete || !mounted) {
      return;
    }

    final ids = Set<String>.of(_selectedIds);
    try {
      await PersistenceService().deleteEvents(ids);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              context.l10n.ui(
                '删除失败，请重试',
                'Delete failed. Try again.',
                '削除できませんでした。再試行してください。',
              ),
            ),
          ),
        );
      }
      return;
    }
    if (!mounted) return;
    _eventGeneration++;
    setState(() {
      _events = _events.where((event) => !ids.contains(event.id)).toList();
      _selectedIds.clear();
      _isSelectionMode = false;
    });
  }

  void _selectPage(int index) {
    if (_isResyncingPageAfterResize && index != _currentIndex) {
      return;
    }
    if (index != _currentIndex) {
      if (_isSelectionMode && _currentIndex == 0 && index != 0) {
        _toggleSelectionMode();
      }
      setState(() {
        _currentIndex = index;
      });
      _refreshAfterNavigation();
    }
    _fabController.setCurrentPage(index);
  }

  void _onNavigate(int index) {
    if (index == _currentIndex) {
      return;
    }
    if (_isSelectionMode && _currentIndex == 0 && index != 0) {
      _toggleSelectionMode();
    }
    setState(() {
      _currentIndex = index;
    });
    _refreshAfterNavigation();
    if (_pageController.hasClients &&
        (MediaQuery.disableAnimationsOf(context) ||
            ((_pageController.page ?? 0) - index).abs() > 1.01)) {
      _pageController.jumpToPage(index);
      _fabController.setCurrentPage(index);
    } else if (_pageController.hasClients) {
      unawaited(
        _pageController
            .animateToPage(
              index,
              duration: AppTheme.medium,
              curve: AppTheme.motionCurve,
            )
            .whenComplete(() {
              if (mounted && _currentIndex == index) {
                _fabController.setCurrentPage(index);
              }
            }),
      );
    } else {
      _fabController.setCurrentPage(index);
    }
  }

  void _syncPageAfterSizeChange(Size viewSize) {
    final previousSize = _lastViewSize;
    _lastViewSize = viewSize;
    if (previousSize == null || previousSize == viewSize) {
      return;
    }

    final expectedIndex = _currentIndex;
    _isResyncingPageAfterResize = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      if (_pageController.hasClients) {
        final page = _pageController.page;
        if (page == null || (page - expectedIndex).abs() > 0.01) {
          _pageController.jumpToPage(expectedIndex);
        }
      }
      _isResyncingPageAfterResize = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    final l10n = context.l10n;
    _syncPageAfterSizeChange(MediaQuery.sizeOf(context));
    final screens = [
      EventListScreen(
        events: _events,
        onAdd: _addEvent,
        onRefresh: () => _refreshEntries(force: true),
        onDeleteSelected: _deleteSelected,
        onPerformDelete: _performDelete,
        isSelectionMode: _isSelectionMode,
        selectedIds: _selectedIds,
        onToggleSelectionMode: _toggleSelectionMode,
        fabController: _fabController,
        pageIndex: 0,
      ),
      StatisticsScreen(
        active: _currentIndex == 1,
        events: _events,
        onRefresh: () => _refreshEntries(force: true),
      ),
      NoteListScreen(
        key: _notesKey,
        fabController: _fabController,
        pageIndex: 2,
      ),
      TodoScreen(key: _todosKey, fabController: _fabController, pageIndex: 3),
      FilesScreen(key: _filesKey, fabController: _fabController, pageIndex: 4),
      const PlannerScreen(),
    ];

    final navItems = [
      NavigationRailDestination(
        icon: const Icon(Icons.view_agenda_outlined),
        selectedIcon: const Icon(Icons.view_agenda),
        label: Text(l10n.navEntries),
      ),
      NavigationRailDestination(
        icon: const Icon(Icons.query_stats_outlined),
        selectedIcon: const Icon(Icons.query_stats),
        label: Text(l10n.navInsights),
      ),
      NavigationRailDestination(
        icon: const Icon(Icons.sticky_note_2_outlined),
        selectedIcon: const Icon(Icons.sticky_note_2),
        label: Text(l10n.navNotes),
      ),
      NavigationRailDestination(
        icon: const Icon(Icons.checklist_outlined),
        selectedIcon: const Icon(Icons.checklist),
        label: Text(l10n.navTasks),
      ),
      NavigationRailDestination(
        icon: const Icon(Icons.folder_copy_outlined),
        selectedIcon: const Icon(Icons.folder_copy),
        label: Text(l10n.navFiles),
      ),
      NavigationRailDestination(
        icon: const Icon(Icons.dashboard_outlined),
        selectedIcon: const Icon(Icons.dashboard),
        label: Text(l10n.navPlan),
      ),
    ];

    return PopScope(
      canPop: !(_currentIndex == 0 && _isSelectionMode),
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop && _currentIndex == 0 && _isSelectionMode) {
          _toggleSelectionMode();
        }
      },
      child: ResponsiveScaffold(
        currentIndex: _currentIndex,
        onDestinationSelected: _onNavigate,
        destinations: navItems,
        mobileItems: [
          BottomNavigationBarItem(
            icon: const Icon(Icons.view_agenda_outlined),
            activeIcon: const Icon(Icons.view_agenda),
            label: l10n.navEntries,
          ),
          BottomNavigationBarItem(
            icon: const Icon(Icons.query_stats_outlined),
            activeIcon: const Icon(Icons.query_stats),
            label: l10n.navInsights,
          ),
          BottomNavigationBarItem(
            icon: const Icon(Icons.sticky_note_2_outlined),
            activeIcon: const Icon(Icons.sticky_note_2),
            label: l10n.navNotes,
          ),
          BottomNavigationBarItem(
            icon: const Icon(Icons.checklist_outlined),
            activeIcon: const Icon(Icons.checklist),
            label: l10n.navTasks,
          ),
          BottomNavigationBarItem(
            icon: const Icon(Icons.folder_copy_outlined),
            activeIcon: const Icon(Icons.folder_copy),
            label: l10n.navFiles,
          ),
          BottomNavigationBarItem(
            icon: const Icon(Icons.dashboard_outlined),
            activeIcon: const Icon(Icons.dashboard),
            label: l10n.navPlan,
          ),
        ],
        body: PageView(
          controller: _pageController,
          onPageChanged: _selectPage,
          children: screens,
        ),
        floatingActionButton: PageFabHost(controller: _fabController),
      ),
    );
  }
}

class _InterfaceScale extends TextScaler {
  const _InterfaceScale(this.system, this.percent);
  final TextScaler system;
  final int percent;
  @override
  double scale(double fontSize) => system.scale(fontSize) * percent / 100;
  @override
  double get textScaleFactor => scale(16) / 16;
}
