import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:mobile/main.dart';
import 'package:mobile/models.dart';

class WidgetTestPaths extends PathProviderPlatform {
  final String path;
  WidgetTestPaths(this.path);
  @override
  Future<String?> getApplicationDocumentsPath() async => path;
}

Future<void> finishLoading(WidgetTester tester) async {
  for (var i = 0; i < 100; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump();
    if (find.byType(CircularProgressIndicator).evaluate().isEmpty) return;
  }
  fail('Local data did not finish loading');
}

void main() {
  late Directory directory;
  late PathProviderPlatform previous;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('papertodo-widget-test-');
    previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = WidgetTestPaths(directory.path);
  });
  tearDown(() async {
    PathProviderPlatform.instance = previous;
    await directory.delete(recursive: true);
  });

  testWidgets('Compact mode searches paper content and opens a focused detail view', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final file = File('${directory.path}/data.json');
    final state = AppState(mobileViewMode: 'compact', papers: [
      PaperData(id: 'note', title: '项目记录', type: 'note', content: '验收会议摘录'),
      PaperData(id: 'todo', title: '购物计划', items: [PaperItem(id: 'item', text: '购买牛奶')]),
    ]);
    await tester.runAsync(() => file.writeAsString(jsonEncode(state.toJson())));
    await tester.pumpWidget(const PaperTodoApp());
    await finishLoading(tester);
    expect(find.byType(Checkbox), findsNothing);
    await tester.enterText(find.byType(TextField), '会议');
    await tester.pumpAndSettle();
    expect(find.text('购物计划'), findsNothing);
    await tester.tap(find.text('项目记录'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('编辑笔记'), findsOneWidget);
    expect(find.text('验收会议摘录'), findsOneWidget);
    await tester.tap(find.byTooltip('编辑笔记'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
    await tester.tap(find.byIcon(Icons.close).last);
    await tester.pumpAndSettle();
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField)).controller?.text, '会议');
    await tester.tap(find.byTooltip('清除搜索'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('购物计划'));
    await tester.pumpAndSettle();
    expect(find.byType(Checkbox), findsOneWidget);
    await tester.tap(find.text('购买牛奶'));
    await tester.pumpAndSettle();
    expect(find.text('编辑待办内容'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Android sync settings expose both configured intervals', (tester) async {
    final state = AppState(syncEnabled: true, syncIntervalSeconds: 90, syncBackgroundMinutes: 45);
    await tester.pumpWidget(MaterialApp(home: SettingsScreen(state: state)));
    await tester.pumpAndSettle();
    expect(find.text('桌面组件关联纸片'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('数据云同步'), 250, scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    expect(find.text('打开应用时同步'), findsOneWidget);
    expect(find.text('修改内容后同步'), findsOneWidget);
    expect(find.text('前台同步间隔（秒，30–3600）'), findsOneWidget);
    expect(find.text('后台同步间隔（分钟，15–120）'), findsOneWidget);
    expect(find.text('90'), findsOneWidget);
    expect(find.text('45'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final mode in ['bookmark', 'flow']) {
    testWidgets('Drag paper handle in $mode mode and persist the order', (tester) async {
      final file = File('${directory.path}/data.json');
      await tester.runAsync(() => file.writeAsString(jsonEncode(AppState(
        mobileViewMode: mode,
        papers: [PaperData(id: 'z', title: '第一张'), PaperData(id: 'a', title: '第二张')],
      ).toJson())));
      await tester.pumpWidget(const PaperTodoApp());
      await finishLoading(tester);
      await tester.tap(find.byTooltip('纸片目录与排序'));
      await tester.pumpAndSettle();
      final handles = find.byIcon(Icons.drag_handle_rounded);
      expect(handles, findsNWidgets(2));
      final drag = await tester.startGesture(tester.getCenter(handles.first));
      await tester.pump();
      for (var i = 0; i < 6; i++) {
        await drag.moveBy(const Offset(0, 18));
        await tester.pump(const Duration(milliseconds: 60));
      }
      await tester.pumpAndSettle();
      await drag.up();
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(find.byKey(const ValueKey('a')).last).dy,
          lessThan(tester.getTopLeft(find.byKey(const ValueKey('z')).last).dy));
      AppState? saved;
      for (var i = 0; i < 80; i++) {
        await tester.pump(const Duration(milliseconds: 20));
        saved = await tester.runAsync<AppState?>(() async {
          await Future<void>.delayed(const Duration(milliseconds: 15));
          if (!await file.exists()) return null;
          return AppState.fromJson(jsonDecode(await file.readAsString()));
        });
        if ((saved?.papers.first.paperOrderUpdatedAt ?? 0) > 0) break;
      }
      // The atomic rename precedes the asynchronous unlock and close.
      for (var i = 0; i < 4; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
        await tester.pump();
      }
      await tester.pumpAndSettle();
      expect(saved?.orderedPapers.map((p) => p.id), ['a', 'z']);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('Edit a single-column todo by tapping its text', (tester) async {
    final file = File('${directory.path}/data.json');
    await tester.runAsync(() => file.writeAsString(jsonEncode(AppState(
      papers: [PaperData(id: 'paper', items: [PaperItem(id: 'item', text: '原来的待办')])],
    ).toJson())));
    await tester.pumpWidget(const PaperTodoApp());
    await finishLoading(tester);
    await tester.tap(find.text('原来的待办').first);
    await tester.pumpAndSettle();
    expect(find.text('编辑待办内容'), findsOneWidget);
    await tester.enterText(find.byType(TextFormField), '修改后的待办');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('修改后的待办'), findsWidgets);
    AppState? saved;
    for (var i = 0; i < 80; i++) {
      await tester.pump(const Duration(milliseconds: 20));
      saved = await tester.runAsync<AppState?>(() async {
        await Future<void>.delayed(const Duration(milliseconds: 15));
        if (!await file.exists()) return null;
        return AppState.fromJson(jsonDecode(await file.readAsString()));
      });
      if (saved?.papers.first.items.first.text == '修改后的待办') break;
    }
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
      await tester.pump();
    }
    expect(saved?.papers.first.items.first.text, '修改后的待办');
    expect(saved?.papers.first.items.first.done, isFalse);
    expect(saved?.papers.first.items.first.todoColumnCount, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('The real home screen loads saved papers', (tester) async {
    await tester.runAsync(() => File('${directory.path}/data.json').writeAsString(jsonEncode(AppState(
      papers: [PaperData(id: 'paper', title: '测试纸片', items: [PaperItem(id: 'item', text: '已有待办')])],
    ).toJson())));
    await tester.pumpWidget(const PaperTodoApp());
    await finishLoading(tester);
    expect(find.text('已有待办'), findsWidgets);
    expect(find.text('本地数据暂时无法读取'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Corrupt data shows recovery state instead of welcome papers', (tester) async {
    const corrupt = '{"papers":[{"content":"recoverable"';
    final file = File('${directory.path}/data.json');
    await tester.runAsync(() => file.writeAsString(corrupt));
    await tester.pumpWidget(const PaperTodoApp());
    await finishLoading(tester);
    expect(find.text('本地数据暂时无法读取'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
    expect(find.text('欢迎使用 PaperTodo 手机端'), findsNothing);
    expect(await tester.runAsync(() => file.readAsString()), corrupt);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
