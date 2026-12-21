import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:mobile/main.dart';
import 'package:mobile/models.dart';
import 'package:mobile/sync_service.dart';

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

  testWidgets('Quick creation skips empty drafts and saves phone notes hidden on desktop', (tester) async {
    final file = File('${directory.path}/data.json');
    await tester.runAsync(() => file.writeAsString(jsonEncode(AppState(mobileViewMode: 'compact').toJson())));
    await tester.pumpWidget(const PaperTodoApp());
    await finishLoading(tester);
    await tester.tap(find.byType(FloatingActionButton));
    await tester.pumpAndSettle();
    expect(find.text('添加新待办...'), findsOneWidget);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.text('暂无纸片'), findsOneWidget);
    await tester.tap(find.widgetWithText(Tab, '便签'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(FloatingActionButton));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 550));
    await tester.enterText(find.byType(TextField), '速记内容');
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('4 字'), findsOneWidget);
    await tester.tap(find.byTooltip('撤销'));
    await tester.pump();
    expect(find.text('速记内容'), findsNothing);
    await tester.tap(find.byTooltip('重做'));
    await tester.pumpAndSettle();
    expect(find.text('速记内容'), findsOneWidget);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await finishLoading(tester);
    AppState? saved;
    SyncManager.loadLocalState().then((value) => saved = value);
    for (var i = 0; i < 100 && saved == null; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
      await tester.pump();
    }
    final paper = saved!.papers.single;
    expect(paper.content, '速记内容');
    expect(paper.extraFields['desktopVisibility']['visible'], false);
    expect(paper.isVisible, isTrue);
  });

  testWidgets('Revisiting a tab keeps its list and limits layout of long notes', (tester) async {
    final file = File('${directory.path}/data.json');
    final long = '笔记' * 20000;
    final state = AppState(mobileViewMode: 'compact', papers: [
      PaperData(id: 'memo', type: 'note', title: '会议记录', content: long),
      PaperData(id: 'todo', title: '采购'),
      PaperData(id: 'map', type: 'knowledge', title: '网络技术'),
    ]);
    await tester.runAsync(() => file.writeAsString(jsonEncode(state.toJson())));
    await tester.pumpWidget(const PaperTodoApp());
    await finishLoading(tester);
    Future<void> switchTo(String tab) async {
      await tester.tap(find.widgetWithText(Tab, tab));
      await tester.pumpAndSettle();
    }
    await switchTo('便签');
    final card = find.byKey(const ValueKey('compact-memo'));
    final element = tester.element(card);
    expect(find.text(long), findsNothing);
    expect(find.text('笔记' * 120), findsOneWidget);
    await switchTo('知识');
    expect(find.text('网络技术'), findsOneWidget);
    await switchTo('待办');
    await switchTo('便签');
    expect(tester.element(card), same(element));
    await tester.tap(find.text('会议记录'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField)).controller?.text, long);
    await tester.pumpWidget(const SizedBox.shrink());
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
    final origin = tester.getRect(find.byKey(const ValueKey('compact-note')));
    await tester.tap(find.text('项目记录'));
    await tester.pump();
    final surface = find.byKey(const ValueKey('paper-expansion'));
    expect(tester.getRect(surface), origin);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 110));
    final expanding = tester.getRect(surface);
    expect(expanding.height, greaterThan(origin.height));
    expect(expanding.height, lessThan(720));
    expect(find.byType(BackButton), findsOneWidget);
    expect(find.widgetWithText(Tab, '便签'), findsOneWidget);
    await tester.pumpAndSettle();
    final editor = find.byType(TextField);
    expect(tester.widget<TextField>(editor).controller?.text, '验收会议摘录');
    expect(find.byType(BottomSheet), findsNothing);
    await tester.enterText(editor, '验收会议纪要\n第二行');
    await tester.tap(find.byType(BackButton));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 180));
    expect(tester.getRect(surface).height, lessThan(720));
    expect(tester.getRect(surface).height, greaterThan(origin.height));
    expect(find.byType(BackButton), findsOneWidget);
    expect(find.widgetWithText(Tab, '便签'), findsOneWidget);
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
    await tester.tap(find.byType(Checkbox));
    await tester.pump();
    expect(find.byKey(const ValueKey('todo-burst')), findsOneWidget);
    expect(find.text('已完成'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('todo-burst')), findsNothing);
    await tester.tap(find.byType(Checkbox));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('todo-burst')), findsNothing);
    await tester.tap(find.text('购买牛奶'));
    await tester.pumpAndSettle();
    expect(find.text('编辑待办内容'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Collapsing a parent also collapses its descendants in both views', (tester) async {
    await tester.binding.setSurfaceSize(const Size(400, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final file = File('${directory.path}/data.json');
    await tester.runAsync(() => file.writeAsString(jsonEncode(AppState(
      mobileViewMode: 'compact',
      papers: [PaperData(id: 'map', type: 'knowledge', title: '学习笔记', knowledgeNodes: [
        KnowledgeNode(id: 'a', title: '父节点', placement: 'manual'),
        KnowledgeNode(id: 'b', parentId: 'a', title: '子节点', placement: 'manual'),
        KnowledgeNode(id: 'c', parentId: 'b', title: '孙节点', placement: 'manual'),
      ])],
    ).toJson())));
    await tester.pumpWidget(const PaperTodoApp());
    await finishLoading(tester);
    Future<void> tap(Finder target) async {
      await tester.tap(target);
      await tester.pumpAndSettle();
    }
    await tap(find.widgetWithText(Tab, '知识'));
    await tester.tap(find.text('学习笔记'));
    await finishLoading(tester);
    await tester.pumpAndSettle();
    await tap(find.text('父节点'));
    await tap(find.text('子节点'));
    expect(find.text('孙节点'), findsOneWidget);
    await tap(find.byTooltip('折叠分支').first);
    await tap(find.text('父节点'));
    expect(find.text('子节点'), findsOneWidget);
    expect(find.text('孙节点'), findsNothing);
    await tap(find.text('子节点'));
    expect(find.text('孙节点'), findsOneWidget);

    await tap(find.byTooltip('导图'));
    await tap(find.byTooltip('适应窗口'));
    expect(find.text('孙节点'), findsOneWidget);
    await tap(find.byTooltip('折叠分支').at(1));
    expect(find.text('子节点'), findsNothing);
    await tap(find.byTooltip('展开分支'));
    expect(find.text('子节点'), findsOneWidget);
    expect(find.text('孙节点'), findsNothing);
    await tap(find.byTooltip('展开分支'));
    expect(find.text('孙节点'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Small map ignores tree collapse and keeps zoom on selection', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final file = File('${directory.path}/data.json');
    const long = '知识说明。\n在小屏幕上需要完整显示多个段落，并保留每一个知识点的适用条件和例外。';
    await tester.runAsync(() => file.writeAsString(jsonEncode(AppState(
      mobileViewMode: 'compact',
      papers: [PaperData(id: 'map', type: 'knowledge', title: '架构笔记', knowledgeNodes: [
        KnowledgeNode(id: 'a', title: '架构', placement: 'manual'),
        KnowledgeNode(id: 'b', parentId: 'a', title: '知识说明', content: long, placement: 'manual'),
      ])],
    ).toJson())));
    await tester.pumpWidget(const PaperTodoApp());
    await finishLoading(tester);
    await tester.tap(find.widgetWithText(Tab, '知识'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('架构笔记'));
    await finishLoading(tester);
    await tester.pumpAndSettle();
    expect(find.text(long), findsNothing);
    await tester.tap(find.text('架构'));
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(find.text(long), findsOneWidget);
    await tester.tap(find.text('架构'));
    await tester.pump();
    expect(find.text(long), findsNothing);
    await tester.tap(find.text('架构'));
    await tester.pump();
    expect(find.text(long), findsOneWidget);
    await tester.tap(find.byTooltip('折叠分支'));
    await tester.pumpAndSettle();
    expect(find.text(long), findsNothing);
    await tester.tap(find.text('架构'));
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(find.text(long), findsOneWidget);
    await tester.tap(find.text('全部收起'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('全部展开'));
    await tester.pumpAndSettle();
    expect(find.text(long), findsOneWidget);
    await tester.tap(find.text('全部收起'));
    await tester.pumpAndSettle();
    expect(find.text(long), findsNothing);
    await tester.tap(find.byTooltip('导图'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('展开分支'), findsNothing);
    await tester.tap(find.byTooltip('适应窗口'));
    await tester.pumpAndSettle();
    final transform = tester.widget<InteractiveViewer>(find.byType(InteractiveViewer)).transformationController!;
    final scale = transform.value.entry(0, 0);
    final branch = find.byTooltip('折叠分支').last;
    final at = tester.getCenter(branch);
    await tester.tap(branch);
    await tester.pumpAndSettle();
    expect(find.text(long), findsNothing);
    expect(transform.value.entry(0, 0), scale);
    expect((tester.getCenter(find.byTooltip('展开分支')) - at).distance, lessThan(1));
    await tester.tap(find.byTooltip('展开分支'));
    await tester.pumpAndSettle();
    expect(transform.value.entry(0, 0), scale);
    final previous = transform.value.clone();
    expect(tester.widget<Text>(find.text(long)).maxLines, isNull);
    await tester.tap(find.text(long));
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(find.byTooltip('编辑知识点'), findsOneWidget);
    expect(transform.value, previous);
    await tester.tap(find.byTooltip('定位节点'));
    await tester.pumpAndSettle();
    expect(transform.value.entry(0, 0), greaterThanOrEqualTo(0.85));
    await tester.drag(find.byType(InteractiveViewer), const Offset(-2500, -1800));
    await tester.pumpAndSettle();
    expect(tester.getRect(find.byType(InteractiveViewer)).overlaps(tester.getRect(find.text(long))), isTrue);
    await tester.tap(find.byTooltip('树形'));
    await tester.pumpAndSettle();
    expect(find.text(long), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Create a knowledge paper, record, locate, and switch to its map', (tester) async {
    await tester.binding.setSurfaceSize(const Size(400, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final file = File('${directory.path}/data.json');
    await tester.runAsync(() => file.writeAsString(jsonEncode(AppState(
      mobileViewMode: 'compact',
      papers: [PaperData(id: 'todo', title: '已有待办')],
    ).toJson())));
    await tester.pumpWidget(const PaperTodoApp());
    await finishLoading(tester);
    expect(find.widgetWithText(Tab, '知识'), findsOneWidget);
    await tester.tap(find.widgetWithText(Tab, '知识'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(FloatingActionButton));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '并发笔记');
    await tester.tap(find.text('创建'));
    for (var i = 0; i < 100 && find.byTooltip('搜索纸片').evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(find.byTooltip('搜索纸片'), findsOneWidget);
    await finishLoading(tester);
    await tester.pumpAndSettle();
    const original = 'volatile 保证可见性\ncount++ 仍可能丢失更新';
    await tester.enterText(find.byType(TextField), original);
    await tester.tap(find.byTooltip('发送'));
    await finishLoading(tester);
    expect(find.text('volatile 保证可见性'), findsNothing);
    expect(find.text(original), findsOneWidget);
    await tester.tap(find.byTooltip('搜索纸片'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'count++');
    await tester.pumpAndSettle(const Duration(milliseconds: 220));
    expect(find.text('volatile 保证可见性'), findsNothing);
    expect(find.text(original), findsOneWidget);
    expect(find.textContaining('› volatile'), findsNothing);
    await tester.tap(find.text(original));
    await tester.pumpAndSettle();
    expect(find.text(original), findsOneWidget);
    await tester.tap(find.byTooltip('导图'));
    await tester.pumpAndSettle();
    expect(find.byType(InteractiveViewer), findsOneWidget);
    expect(find.byTooltip('适应窗口'), findsOneWidget);
    await tester.tap(find.byTooltip('返回搜索结果'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField)).controller?.text, 'count++');

    final saved = await tester.runAsync(() async =>
      AppState.fromJson(jsonDecode(await file.readAsString())));
    final knowledge = saved!.papers.singleWhere((paper) => paper.type == 'knowledge');
    expect(knowledge.knowledgeNodes.single.content, original);
    final oldCopy = File('${file.path}.before-knowledge.json');
    final backup = await tester.runAsync(() async => SyncJson.parse(await oldCopy.readAsString()));
    expect(backup?.papers.single.title, '已有待办');
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('纸片操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('撤销'));
    for (var i = 0; i < 100 && find.text('已撤销').evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(find.text('已撤销'), findsOneWidget);
    final undone = await tester.runAsync(() async =>
      AppState.fromJson(jsonDecode(await file.readAsString())));
    expect(undone!.papers.singleWhere((paper) => paper.type == 'knowledge').knowledgeNodes, isEmpty);
    expect(undone.syncTombstones.singleWhere((entry) => entry.type == 'knowledgeNode').id,
      knowledge.knowledgeNodes.single.id);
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
      PaperData(id: 'todo', title: '关联待办', items: [
        PaperItem(id: 'item', text: '待办内容'),
        PaperItem(id: 'done', text: '已完成的事项', order: 1, done: true),
      ]),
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
    expect(tester.getTopLeft(find.text('从小组件添加')).dy,
        lessThan(tester.getTopLeft(find.text('待办内容')).dy));
    expect(tester.getTopLeft(find.text('待办内容')).dy,
        lessThan(tester.getTopLeft(find.text('已完成')).dy));
    await tester.tap(find.text('已完成的事项'));
    await tester.pumpAndSettle();
    expect(find.text('已完成'), findsNothing);
    final list = tester.widget<SliverReorderableList>(find.byType(SliverReorderableList));
    expect(list.itemCount, 3);
    list.onReorderItem!(2, 1);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('从小组件添加')).dy,
        lessThan(tester.getTopLeft(find.text('已完成的事项')).dy));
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
      final savedItems = saved?.papers.where((p) => p.id == 'todo').first.items;
      if (saved?.papers.where((p) => p.id == 'note').first.title == '改名后的笔记' &&
          savedItems?.length == 3 && savedItems?[1].text == '已完成的事项' &&
          savedItems?[1].done == false) {
        break;
      }
    }
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
      await tester.pump();
    }
    expect(saved?.papers.where((p) => p.id == 'note').first.title, '改名后的笔记');
    final todos = saved?.papers.where((p) => p.id == 'todo').first.items;
    expect(todos?.map((item) => item.text), ['从小组件添加', '已完成的事项', '待办内容']);
    expect(todos?.map((item) => item.order), [0, 1, 2]);
    expect(todos?[1].done, isFalse);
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
