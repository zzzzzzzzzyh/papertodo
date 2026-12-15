import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
    expect(find.widgetWithText(Tab, '全部'), findsNothing);
    expect(find.widgetWithText(Tab, '待办'), findsOneWidget);
    await tester.tap(find.widgetWithText(Tab, '便签'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '会议');
    await tester.pumpAndSettle();
    expect(find.text('购物计划'), findsNothing);
    await tester.tap(find.text('项目记录'));
    await tester.pumpAndSettle();
    final editor = find.byType(TextField);
    expect(tester.widget<TextField>(editor).controller?.text, '验收会议摘录');
    expect(find.byType(BottomSheet), findsNothing);
    await tester.enterText(editor, '验收会议纪要\n第二行');
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    AppState? saved;
    for (var i = 0; i < 80; i++) {
      await tester.pump(const Duration(milliseconds: 20));
      saved = await tester.runAsync<AppState?>(() async {
        await Future<void>.delayed(const Duration(milliseconds: 15));
        if (!await file.exists()) return null;
        return AppState.fromJson(jsonDecode(await file.readAsString()));
      });
      if (saved?.papers.first.content == '验收会议纪要\n第二行') break;
    }
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
      await tester.pump();
    }
    expect(saved?.papers.first.content, '验收会议纪要\n第二行');
    expect(tester.widget<TextField>(find.byType(TextField)).controller?.text, '会议');
    await tester.tap(find.byTooltip('清除搜索'));
    await tester.tap(find.widgetWithText(Tab, '待办'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('购物计划'));
    await tester.pumpAndSettle();
    expect(find.byType(Checkbox), findsOneWidget);
    await tester.tap(find.text('购买牛奶'));
    await tester.pumpAndSettle();
    expect(find.text('编辑待办内容'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Widget opens the selected paper at startup and again while running', (tester) async {
    const channel = MethodChannel('com.papertodo.mobile/widget_navigation');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    String? pending = 'note';
    var add = false;
    messenger.setMockMethodCallHandler(channel, (_) async {
      final id = pending;
      pending = null;
      return id == null ? null : {'paperId': id, 'add': add};
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final file = File('${directory.path}/data.json');
    await tester.runAsync(() => file.writeAsString(jsonEncode(AppState(papers: [
      PaperData(id: 'note', type: 'note', title: '关联笔记', content: '笔记正文'),
      PaperData(id: 'todo', title: '关联待办', items: [PaperItem(id: 'item', text: '待办内容')]),
    ]).toJson())));
    await tester.pumpWidget(const PaperTodoApp());
    await finishLoading(tester);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField)).controller?.text, '笔记正文');
    expect(find.byType(BottomSheet), findsNothing);
    await tester.tap(find.text('关联笔记'));
    await tester.pumpAndSettle();
    expect(find.text('修改标题'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, '改名后的笔记');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('改名后的笔记'), findsOneWidget);

    pending = 'todo';
    add = true;
    await messenger.handlePlatformMessage(channel.name,
      channel.codec.encodeMethodCall(const MethodCall('openPaper')), (_) {});
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '从小组件添加');
    await tester.tap(find.text('添加'));
    await tester.pumpAndSettle();

    // Closing the add dialog leaves the associated paper open.
    expect(find.text('关联待办'), findsOneWidget);
    expect(find.text('待办内容'), findsOneWidget);
    expect(find.text('从小组件添加'), findsOneWidget);
    final list = tester.widget<ReorderableListView>(find.byType(ReorderableListView));
    list.onReorderItem!(1, 0);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('从小组件添加')).dy,
        lessThan(tester.getTopLeft(find.text('待办内容')).dy));
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(Tab, '全部'), findsOneWidget);
    AppState? saved;
    for (var i = 0; i < 100; i++) {
      await tester.pump(const Duration(milliseconds: 20));
      saved = await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 15));
        return AppState.fromJson(jsonDecode(await file.readAsString()));
      });
      if (saved?.papers.where((p) => p.id == 'note').first.title == '改名后的笔记' &&
          saved?.papers.where((p) => p.id == 'todo').first.items.first.text == '从小组件添加') {
        break;
      }
    }
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
      await tester.pump();
    }
    expect(saved?.papers.where((p) => p.id == 'note').first.title, '改名后的笔记');
    final todos = saved?.papers.where((p) => p.id == 'todo').first.items;
    expect(todos?.map((item) => item.text), ['从小组件添加', '待办内容']);
    expect(todos?.map((item) => item.order), [0, 1]);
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
