import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:recordmytime/features/files/presentation/file_detail_screen.dart';
import 'package:recordmytime/features/planner/planner_entry.dart';
import 'package:recordmytime/features/planner/planner_screen.dart';
import 'package:recordmytime/models/file_item.dart';
import 'package:recordmytime/models/time_event.dart';
import 'package:recordmytime/models/note_item.dart';
import 'package:recordmytime/screens/note_editor_screen.dart';
import 'package:recordmytime/screens/settings_screen.dart';
import 'package:recordmytime/theme/app_theme.dart';
import 'package:recordmytime/utils/app_preferences_service.dart';
import 'package:recordmytime/utils/record_day.dart';
import 'package:recordmytime/widgets/schedule_timeline.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final export = Platform.environment['STUDIO_PREVIEW'] == '1';
  final boundary = GlobalKey();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({
      'interface_language_mode': 'english',
    });
    await AppPreferencesService.instance.load();
    if (!export) return;
    final cjk = rootBundle.load('assets/fonts/NotoSerifCJKsc-Regular.otf');
    for (final family in [
      'Roboto',
      'NotoSerif',
      'NotoSerifSC',
      'sans-serif',
      'Ahem',
    ]) {
      await (FontLoader(family)..addFont(cjk)).load();
    }
    await (FontLoader(
      'MaterialIcons',
    )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  });
  Future<void> show(
    WidgetTester t,
    Widget child, {
    bool dark = false,
    double scale = 1,
  }) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(555, 385);
    addTearDown(t.view.reset);
    await t.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: MaterialApp(
          localizationsDelegates:
              FlutterQuillLocalizations.localizationsDelegates,
          debugShowCheckedModeBanner: false,
          theme: AppTheme.light(dark: dark, still: true),
          builder: (c, body) => MediaQuery(
            data: MediaQuery.of(c).copyWith(
              disableAnimations: true,
              textScaler: TextScaler.linear(scale),
            ),
            child: body!,
          ),
          home: Scaffold(body: child),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  Future<void> snap(WidgetTester t, String name) async {
    expect(t.takeException(), isNull);
    if (!export) return;
    await t.runAsync(() async {
      final image =
          await (boundary.currentContext!.findRenderObject()
                  as RenderRepaintBoundary)
              .toImage();
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      await File('previews/$name.png').writeAsBytes(data!.buffer.asUint8List());
      image.dispose();
    });
  }

  test('day boundary, zero due, completion and explicit choice', () {
    final d = HabitDisclosure(), today = RecordDay.today;
    expect(d.collapsed(today, 0, 0), isFalse);
    expect(d.collapsed(today, 3, 3), isTrue);
    expect(d.collapsed(today, 4, 3), isFalse);
    expect(d.collapsed(today, 2, 2), isTrue);
    d.toggle(today, 2, 2);
    expect(d.collapsed(today, 2, 1), isFalse);
    expect(d.collapsed(today, 2, 2), isFalse);
    expect(d.collapsed(shiftDay(today, 1), 2, 2), isTrue);
  });
  testWidgets('3/3 auto-fold, reopen, changes and long quadrant', (t) async {
    final today = RecordDay.today;
    final items = [
      for (int i = 0; i < 3; i++)
        PlanEntry.fresh(true, 0, today)
          ..id = i + 1
          ..data['title'] = 'Reading $i',
      for (int i = 0; i < 15; i++)
        PlanEntry.fresh(false, 0, today)
          ..id = 10 + i
          ..data['title'] = 'Review $i',
    ];
    final disclosure = HabitDisclosure();
    Future<void> refresh() async => show(
      t,
      PlannerScreen(disclosure: disclosure, loadEntries: () async => items),
      dark: true,
    );
    final row = find.byKey(const ValueKey('habit-disclosure'));
    await refresh();
    expect(find.text('Reading 0'), findsOneWidget);
    for (final h in items.take(3)) {
      h.logs[dateKey(today)] = {'count': 1};
    }
    await refresh();
    expect(find.text('Reading 0'), findsNothing);
    expect(find.byTooltip('Sync planner'), findsNothing);
    final add = find.byTooltip('Add habit');
    expect(
      t.getTopLeft(row).dy - t.getBottomLeft(add).dy,
      greaterThanOrEqualTo(12),
    );
    await snap(t, 'planner-complete');
    items.first.logs.clear();
    await refresh();
    expect(find.text('Reading 0'), findsOneWidget);
    items.first.logs[dateKey(today)] = {'count': 1};
    await refresh();
    await t.tap(row);
    await t.pumpAndSettle();
    await refresh();
    expect(find.text('Reading 0'), findsOneWidget);
    await snap(t, 'planner-open');
    t.view.physicalSize = const Size(940, 680);
    await t.pumpAndSettle();
    expect(
      t.getTopLeft(find.text('Reading 0')).dy,
      t.getTopLeft(find.text('Reading 1')).dy,
    );
    await snap(t, 'planner-columns');
    t.view.physicalSize = const Size(555, 385);
    await t.pumpAndSettle();
    await t.tap(row);
    await t.pumpAndSettle();
    final more = find.text('Show all').first;
    await t.ensureVisible(more);
    await t.pumpAndSettle();
    await t.tap(more);
    await t.pumpAndSettle();
    final list = find.byType(ListView).last;
    await t.drag(list, const Offset(0, -2400));
    await t.pumpAndSettle();
    expect(find.text('Review 14').hitTestable(), findsWidgets);
    await snap(t, 'quadrant-end');
  });
  final monday = DateTime(2026, 12, 14, 12);
  final long = '长期项目 Planning • ' * 45;
  Widget timeline(bool week) => SingleChildScrollView(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: ScheduleTimeline(
        date: monday,
        week: week,
        events: [
          for (int i = 0; i < (week ? 7 : 1); i++)
            TimeEvent(
              id: '$i',
              hours: 1,
              minutes: 10,
              description: week ? 'Review $i' : long,
              note: 'end of record',
              addedAt: monday.add(Duration(days: i)),
              type: EventType.work,
            ),
        ],
        tag: (_) => 'Work',
        color: (_) => AppTheme.primary,
        duration: (_) => '1h 10m',
      ),
    ),
  );
  testWidgets('hover constrained, keyboard and tap reveal full text', (
    t,
  ) async {
    await show(t, timeline(false), scale: 1.25);
    final block = find.byKey(const ValueKey('timeline-0'));
    final mouse = await t.createGesture(kind: ui.PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(t.getCenter(block));
    await t.pumpAndSettle();
    await t.pump(const Duration(seconds: 1));
    await t.pumpAndSettle();
    final hint = find.textContaining('10:50–12:00');
    expect(t.getSize(hint).width, lessThanOrEqualTo(320));
    await snap(t, 'timeline-hover');
    await mouse.removePointer();
    await t.pumpAndSettle();
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await t.pumpAndSettle();
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pumpAndSettle();
    expect(find.byType(SelectableText), findsOneWidget);
    expect(
      t.widget<SelectableText>(find.byType(SelectableText)).data,
      contains(long.trim()),
    );
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    await t.tap(block);
    await t.pumpAndSettle();
    final dialogScroll = find
        .descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(Scrollable),
        )
        .first;
    await t.drag(dialogScroll, const Offset(0, -2400));
    await t.pumpAndSettle();
    expect(
      t.state<ScrollableState>(dialogScroll).position.pixels,
      greaterThan(0),
    );
    await snap(t, 'timeline-detail');
  });
  testWidgets('seven days reachable vertically with full times', (t) async {
    await show(t, timeline(true), dark: true, scale: 1.3);
    await snap(t, 'week-start');
    for (int i = 0; i < 7; i++) {
      final day = find.byKey(ValueKey('agenda-$i'));
      await t.ensureVisible(day);
      await t.pumpAndSettle();
      expect(find.text('Review $i').hitTestable(), findsOneWidget);
      expect(
        find.descendant(of: day, matching: find.text('10:50')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: day, matching: find.text('12:00')),
        findsOneWidget,
      );
    }
    await snap(t, 'week-end');
    t.view.physicalSize = const Size(1420, 840);
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('agenda-0')), findsNothing);
    for (var i = 0; i < 7; i++) {
      expect(find.byKey(ValueKey('timeline-$i')).hitTestable(), findsOneWidget);
    }
    await snap(t, 'week-wide');
  });
  testWidgets('no image path: OCR remains reachable', (t) async {
    final now = DateTime.now();
    final file = await t.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('ocr-view-');
      addTearDown(() => dir.delete(recursive: true));
      return File(
        '${dir.path}/scan.md',
      ).writeAsString('OCR unchanged #@ ~ 123');
    });
    final item = FileItem(
      id: 'image',
      title: 'Study notes',
      kind: FileItemKind.image,
      mimeType: 'image/png',
      originalUrl: '',
      localPath: '',
      markdownPath: file!.path,
      plainTextPreview: '',
      sizeBytes: 0,
      createdAt: now,
      updatedAt: now,
      tags: const [],
    );
    await show(t, FileDetailScreen(item: item));
    expect(find.textContaining('No local image path'), findsOneWidget);
    await snap(t, 'missing-image');
    await t.tap(find.text('OCR Text').last);
    for (var i = 0; i < 50; i++) {
      await t.pump();
      if (find.byType(CircularProgressIndicator).evaluate().isEmpty) break;
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
    await t.pumpAndSettle();
    expect(
      find.textContaining('OCR unchanged', findRichText: true),
      findsWidgets,
    );
    expect(file.readAsStringSync(), 'OCR unchanged #@ ~ 123');
  });
  testWidgets('settings headings and aligned labels', (t) async {
    await show(t, const SettingsScreen());
    final size = find.text('Interface text size'),
        radius = find.text('Card corners');
    final scroll = find.byType(Scrollable).first;
    await t.scrollUntilVisible(radius, 180, scrollable: scroll);
    await t.ensureVisible(size);
    await t.pumpAndSettle();
    expect(t.getTopLeft(size).dx, t.getTopLeft(radius).dx);
    expect(
      t.getTopLeft(find.text('Note editor font size')).dx,
      t.getTopLeft(radius).dx,
    );
    final value = find.descendant(
      of: find.ancestor(
        of: find.text('Note editor font size'),
        matching: find.byType(ListTile),
      ),
      matching: find.text('18'),
    );
    expect(t.widget<Text>(value).style!.fontSize, greaterThanOrEqualTo(16));
    expect(AppPreferencesService.instance.notifier.value.noteFontSize, 18);
    await snap(t, 'appearance');
    await t.scrollUntilVisible(find.text('About'), 180, scrollable: scroll);
    await t.pumpAndSettle();
    await snap(t, 'about');
  });
  testWidgets('editor margins retain document across toggles', (t) async {
    final now = DateTime.now();
    await show(
      t,
      NoteEditorScreen(
        initialNote: NoteItem(
          id: 'test',
          title: 'Project notes',
          deltaJson:
              r'[{"insert":"Working notes\nReview the design at small window sizes.\n"}]',
          plainTextPreview: 'Working notes',
          createdAt: now,
          updatedAt: now,
        ),
      ),
    );
    final editor = find.byType(QuillEditor);
    final text = t
        .widget<QuillEditor>(editor)
        .controller
        .document
        .toPlainText();
    await snap(t, 'outline-open');
    await t.tap(find.byIcon(Icons.menu_open));
    await t.pumpAndSettle();
    expect(
      t.widget<QuillEditor>(editor).controller.document.toPlainText(),
      text,
    );
    await snap(t, 'outline-closed');
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(milliseconds: 500));
  });
}
