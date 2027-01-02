import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:recordmytime/models/time_event.dart';
import 'package:recordmytime/features/files/presentation/files_screen.dart';
import 'package:recordmytime/screens/event_list_screen.dart';
import 'package:recordmytime/screens/statistics_screen.dart';
import 'package:recordmytime/screens/note_list_screen.dart';
import 'package:recordmytime/screens/todo_screen.dart';
import 'package:recordmytime/theme/app_theme.dart';
import 'package:recordmytime/utils/app_localizations.dart';
import 'package:recordmytime/utils/app_preferences_service.dart';
import 'package:recordmytime/utils/local_database.dart';
import 'package:recordmytime/utils/record_day.dart';
import 'package:recordmytime/widgets/page_fab.dart';
import 'package:recordmytime/widgets/responsive_scaffold.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final export = Platform.environment['STUDIO_PREVIEW'] == '1';
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({
      'interface_language_mode': 'english',
    });
    await AppPreferencesService.instance.load();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
    final folder = await Directory.systemTemp.createTemp('studio-');
    await databaseFactory.setDatabasesPath(folder.path);
    const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathChannel, (_) async => folder.path);
    addTearDown(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pathChannel, null);
    });
    final db = await LocalDatabase.instance.database;
    addTearDown(() async {
      await db.close();
      await folder.delete(recursive: true);
    });
    final stamp = DateTime.now().toIso8601String();
    for (final title in [
      'Design review',
      'Interview notes',
      'Weekly journal',
    ]) {
      final fields = {
        'id': title,
        'title': title,
        'created_at': stamp,
        'updated_at': stamp,
        'plain_text_preview':
            'Collect the key decisions and follow up with the team on Friday.',
      };
      await db.insert('notes', {...fields, 'delta_json': '[]'});
      await db.insert('file_items', {
        ...fields,
        'kind':
            ['pdf', 'text', 'web'][[
              'Design review',
              'Interview notes',
              'Weekly journal',
            ].indexOf(title)],
      });
    }
    await db.insert('file_items', {
      'id': 'scan',
      'title': 'Scan',
      'kind': 'image',
      'created_at': stamp,
      'updated_at': DateTime.now()
          .add(const Duration(minutes: 1))
          .toIso8601String(),
      'plain_text_preview': '#@~ OCR noise',
      'markdown_path': 'test-only.md',
    });
    if (export) {
      for (final family in ['Roboto', 'sans-serif', 'Ahem']) {
        final loader = FontLoader(family);
        if (family == 'sans-serif') {
          loader.addFont(
            rootBundle.load('assets/fonts/NotoSerifCJKsc-Regular.otf'),
          );
        }
        for (final style in ['Arial', 'Arial Bold']) {
          loader.addFont(
            File(
              '/System/Library/Fonts/Supplemental/$style.ttf',
            ).readAsBytes().then((v) => ByteData.sublistView(v)),
          );
        }
        await loader.load();
      }
      await (FontLoader(
        'MaterialIcons',
      )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
    }
  });
  testWidgets('custom tag text remains legible on tinted surfaces', (t) async {
    for (final dark in [false, true]) {
      await t.pumpWidget(
        MaterialApp(
          themeAnimationDuration: Duration.zero,
          theme: AppTheme.light(dark: dark),
          home: Builder(
            builder: (c) {
              for (final color in [
                Colors.yellow,
                Colors.black,
                Colors.white,
                Colors.blue,
                Colors.pink,
              ]) {
                final a = AppTheme.tint(c, color).computeLuminance() + .05;
                final b = AppTheme.legible(c, color).computeLuminance() + .05;
                expect(a > b ? a / b : b / a, greaterThanOrEqualTo(4.5));
              }
              return const SizedBox();
            },
          ),
        ),
      );
    }
  });
  for (final spec in [
    (555.0, 385.0, false, 1.0, 'window'),
    (555.0, 385.0, true, 1.35, 'window-dark'),
    (390.0, 844.0, false, 1.0, 'phone'),
    (320.0, 700.0, true, 1.5, 'large'),
    (820.0, 580.0, false, 1.0, 'compact'),
    (1100.0, 740.0, false, 1.4, 'desktop-large'),
    (1360.0, 856.0, true, 1.0, 'wide'),
  ]) {
    testWidgets('workspace ${spec.$5}', (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = Size(spec.$1, spec.$2);
      addTearDown(t.view.reset);
      final key = GlobalKey();
      final events = [
        for (final (i, name) in [
          'Prototype review',
          'Reading group',
          'Lunch walk',
          'Team sync',
          'Research notes',
          'Planning',
        ].indexed)
          TimeEvent(
            id: '$i',
            hours: i.isEven ? 1 : 0,
            minutes: 15 + i * 4,
            description: name,
            note: i == 0
                ? (spec.$5 == 'window-dark'
                      ? '多行备注 Long record. ' * 90
                      : 'Review the revised navigation flow.')
                : '',
            addedAt: RecordDay.today.add(Duration(hours: 16 - i * 2)),
            type: EventType.values[i % 3],
            linkedTodoId: ['system-work', 'system-study', 'system-play'][i % 3],
          ),
      ];
      for (int index = 0; index < 5; index++) {
        final fab = PageFabController()..setCurrentPage(index);
        int? tapped;
        final body = [
          EventListScreen(
            events: events,
            onAdd: (_) async => true,
            onRefresh: () async {},
            onDeleteSelected: (_) {},
            onPerformDelete: () async {},
            isSelectionMode: false,
            selectedIds: {},
            onToggleSelectionMode: () {},
            fabController: fab,
            pageIndex: 0,
          ),
          StatisticsScreen(events: events, onRefresh: () async {}),
          NoteListScreen(fabController: fab, pageIndex: 2),
          TodoScreen(fabController: fab, pageIndex: 3),
          FilesScreen(fabController: fab, pageIndex: 4),
        ][index];
        await t.pumpWidget(
          RepaintBoundary(
            key: key,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: AppTheme.light(dark: spec.$3, still: true),
              builder: (c, child) => MediaQuery(
                data: MediaQuery.of(c).copyWith(
                  textScaler: TextScaler.linear(spec.$4),
                  disableAnimations: true,
                ),
                child: child!,
              ),
              home: Builder(
                builder: (c) => ResponsiveScaffold.workspace(
                  l10n: c.l10n,
                  currentIndex: index,
                  onDestinationSelected: (i) => tapped = i,
                  body: body,
                  floatingActionButton: PageFabHost(controller: fab),
                ),
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
        expect(t.takeException(), isNull, reason: 'page $index');
        if (index == 0) expect(find.text('5:30'), findsWidgets);
        if (index == 2 || index == 4) {
          expect(
            find.text(index == 4 ? 'Scan' : 'Design review'),
            findsWidgets,
          );
        }
        Future<void> snap(String suffix) async {
          if (!export) return;
          await t.runAsync(() async {
            final image =
                await (key.currentContext!.findRenderObject()
                        as RenderRepaintBoundary)
                    .toImage();
            final png = await image.toByteData(format: ui.ImageByteFormat.png);
            await File(
              'previews/${spec.$5}-${['entries', 'insights', 'notes', 'tasks', 'files'][index]}$suffix.png',
            ).writeAsBytes(png!.buffer.asUint8List());
            image.dispose();
          });
        }

        await snap('');
        if (index != 1) {
          final button = find.byType(FloatingActionButton);
          expect(button, findsOneWidget);
          final page = find.byWidget(body);
          void checkFloatingMargins() {
            expect(
              t.getBottomLeft(page).dy - t.getBottomLeft(button).dy,
              closeTo(16, 0.1),
            );
            expect(t.getBottomRight(button).dx, closeTo(spec.$1 - 16, 0.1));
          }

          checkFloatingMargins();
          if (spec.$5.startsWith('window')) {
            final scroll = find
                .descendant(of: page, matching: find.byType(Scrollable))
                .first;
            await t.drag(scroll, const Offset(0, -180));
            await t.pumpAndSettle();
            checkFloatingMargins();
            await snap('-scroll');
            if (index == 0) {
              await t.ensureVisible(find.text('Prototype review'));
              await t.pumpAndSettle();
              await t.tap(find.text('Prototype review'));
              await t.pumpAndSettle();
              expect(find.byType(Dialog), findsOneWidget);
              await snap('-detail');
              if (spec.$3) {
                final detail = find
                    .descendant(
                      of: find.byType(Dialog),
                      matching: find.byType(Scrollable),
                    )
                    .first;
                final position = t.state<ScrollableState>(detail).position;
                expect(position.maxScrollExtent, greaterThan(0));
                position.jumpTo(position.maxScrollExtent);
                await t.pumpAndSettle();
                await snap('-detail-end');
              }
              await t.tap(find.byIcon(Icons.close).last);
              await t.pumpAndSettle();
            }
          }
          if (index == 4) {
            expect(find.textContaining('OCR noise'), findsNothing);
            if (spec.$5 == 'window') {
              expect(find.textContaining('Source: OCR'), findsWidgets);
            }
          }
          if (spec.$5.startsWith('window')) {
            final viewport = find
                .descendant(of: page, matching: find.byType(Scrollable))
                .first;
            final position = t.state<ScrollableState>(viewport).position;
            position.jumpTo(position.maxScrollExtent);
            await t.pumpAndSettle();
            checkFloatingMargins();
            await snap('-end');
          }
        }
        if (spec.$5 == 'phone' && index == 1) {
          final work = find.text('Work').first;
          await t.ensureVisible(work);
          await t.pumpAndSettle();
          await t.tap(work);
          await t.pumpAndSettle();
          expect(find.textContaining('31%'), findsAtLeastNWidgets(2));
        }
        if (spec.$5 == 'phone' && index == 3) {
          await t.tap(find.text('AI planning'));
          await t.pumpAndSettle();
          expect(find.byType(FilledButton), findsWidgets);
        }
        await t.tap(
          spec.$5 == 'large'
              ? find.byTooltip('Planner')
              : find.text('Planner').last,
        );
        await t.pumpAndSettle();
        expect(tapped, 5);
        await t.pumpWidget(const SizedBox());
        fab.dispose();
      }
    });
  }
}
