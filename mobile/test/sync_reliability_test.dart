import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/models.dart';
import 'package:mobile/companion_service.dart';
import 'package:mobile/local_state_store.dart';
import 'package:mobile/sync_service.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class TestPaths extends PathProviderPlatform {
  final String path;
  TestPaths(this.path);
  @override
  Future<String?> getApplicationDocumentsPath() async => path;
}

void main() {
  test('Desktop layout keeps its own revisions through Android sync', () {
    final local = SyncJson.parse('''{"papers":[{"id":"n","title":"local text","updatedAt":90,
      "desktopVisibility":{"visible":true,"updatedAt":10},
      "desktopPosition":{"xRatio":0.5,"yRatio":0.75,"updatedAt":30}}]}''');
    final remote = SyncJson.parse('''{"papers":[{"id":"n","title":"old text","updatedAt":80,
      "desktopVisibility":{"visible":false,"updatedAt":20},
      "desktopSize":{"width":425,"height":555,"updatedAt":22},
      "desktopPosition":{"xRatio":0.25,"yRatio":0.15,"updatedAt":15}}]}''');
    final paper = local.papers.single;
    final merged = DataMergeEngine.merge(local, remote).mergedState;
    expect(SyncJson.document(merged), SyncJson.document(DataMergeEngine.merge(remote, local).mergedState));
    SyncJson.apply(local, merged);
    expect(local.papers.single, same(paper));
    expect(paper.title, 'local text');
    expect(paper.isVisible, isTrue);
    final wire = SyncJson.paper(paper);
    expect(wire['desktopSize'], {'width': 425, 'height': 555, 'updatedAt': 22});
    expect(SyncJson.paperContent(paper).containsKey('desktopSize'), isFalse);
    expect(wire['desktopVisibility'], {'visible': false, 'updatedAt': 20});
    expect(wire['desktopPosition'], {'xRatio': 0.5, 'yRatio': 0.75, 'updatedAt': 30});
  });

  test('Open and edit switches are independent local settings', () {
    final state = AppState.fromJson({'syncEnabled': true});
    expect(SyncTrigger.values.every(state.allowsSync), isTrue);
    for (final open in [true, false]) {
      for (final edit in [true, false]) {
        state.syncOnOpen = open;
        state.syncOnChange = edit;
        final saved = AppState.fromJson(state.toJson());
        expect(saved.allowsSync(SyncTrigger.open), open);
        expect(saved.allowsSync(SyncTrigger.edit), edit);
        expect(saved.allowsSync(SyncTrigger.periodic), isTrue);
        expect(saved.allowsSync(SyncTrigger.manual), isTrue);
        saved.syncEnabled = false;
        expect(SyncTrigger.values.any(saved.allowsSync), isFalse);
        expect(SyncJson.document(state).keys, isNot(contains('syncOnOpen')));
        expect(SyncJson.document(state).keys, isNot(contains('syncOnChange')));
      }
    }
  });

  test('Widget data follows paper order and excludes deleted papers and credentials', () {
    final state = AppState(syncWebDavPassword: 'private-token', papers: [
      PaperData(id: 'todo', paperOrder: 1, items: [PaperItem(id: 'first'), PaperItem(id: 'gone', isDeleted: true)]),
      PaperData(id: 'note', paperOrder: 0, type: 'note', content: '纸' * 800),
      PaperData(id: 'removed', isDeleted: true),
    ]);
    final data = CompanionService.widgetData(state);
    final papers = data['papers'] as List;
    expect(papers.map((p) => p['id']), ['note', 'todo']);
    expect(papers.first['preview'], '纸' * 600);
    expect(papers.first['items'], isNull);
    expect(papers.last['items'].length, 1);
    expect(jsonEncode(data), isNot(contains('private-token')));
  });

  test('Reordering preserves independent content edits, legacy data and identity', () async {
    final dir = await Directory.systemTemp.createTemp('paper-order-');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/data.json');
    await file.writeAsString('{"papers":[{"id":"z","updatedAt":10},{"id":"a","updatedAt":10}]}');
    final store = LocalStateStore(file);
    final local = await store.load();
    expect(local.orderedPapers.map((p) => p.id), ['z', 'a']);
    final first = local.papers.first;
    final tracker = SyncChangeTracker()..capture(local);
    local.movePaper(0, 1);
    tracker.update(local);
    expect(first.updatedAt, 10);
    await store.save(local);
    final restored = await store.load();
    expect(restored.orderedPapers.map((p) => p.id), ['a', 'z']);
    final legacy = SyncJson.parse('{"papers":[{"id":"z","title":"edited","updatedAt":20}]}');
    final merged = DataMergeEngine.merge(legacy, SyncJson.parse(jsonEncode(SyncJson.document(restored))));
    SyncJson.apply(local, merged.mergedState);
    expect(local.orderedPapers.last, same(first));
    expect(first.title, 'edited');
    expect(first.paperOrder, 1);
    expect(local.nextPaperOrder, 2);
  });

  test('Concurrent paper moves have a deterministic whole-list tie break', () {
    final left = AppState(papers: [
      PaperData(id: 'a', paperOrder: 1, paperOrderUpdatedAt: 5),
      PaperData(id: 'b', paperOrder: 0, paperOrderUpdatedAt: 5),
    ]);
    final right = AppState.fromJson(left.toJson());
    right.papers.first.paperOrder = 0;
    right.papers.last.paperOrder = 1;
    final merged = DataMergeEngine.merge(left, right).mergedState;
    expect(merged.papers.map((p) => p.paperOrder), [0, 1]);
    expect(SyncJson.document(merged), SyncJson.document(DataMergeEngine.merge(right, left).mergedState));
  });

  test('Sync intervals are local, bounded and backward compatible', () {
    final state = AppState.fromJson({});
    expect(state.syncIntervalSeconds, 300);
    expect(state.syncBackgroundMinutes, 15);
    state.syncIntervalSeconds = 90;
    state.syncBackgroundMinutes = 45;
    final restored = AppState.fromJson(state.toJson());
    expect(restored.syncIntervalSeconds, 90);
    expect(restored.syncBackgroundMinutes, 45);
    expect(SyncJson.document(restored).keys, isNot(contains('syncIntervalSeconds')));
    expect(SyncJson.document(restored).keys, isNot(contains('syncBackgroundMinutes')));
    expect(AppState.fromJson({'syncIntervalSeconds': 0}).syncIntervalSeconds, 300);
    expect(AppState.fromJson({'syncBackgroundMinutes': 121}).syncBackgroundMinutes, 15);
  });

  test('WebDAV creates missing directory, rechecks, then revalidates without downloading', () async {
    final dir = await Directory.systemTemp.createTemp('papertodo-dav-');
    final previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = TestPaths(dir.path);
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final methods = <String>[];
    final conditions = <String?>[];
    server.listen((request) async {
      if (request.uri.path.endsWith('.knowledge.json')) {
        request.response.statusCode = 404;
        await request.response.close();
        return;
      }
      methods.add(request.method);
      conditions.add(request.headers.value('if-none-match') ?? request.headers.value('if-match'));
      await request.drain<void>();
      final index = methods.length - 1;
      const statuses = [409, 404, 201, 404, 201, 304, 304, 201];
      request.response.statusCode = index < statuses.length ? statuses[index] : 500;
      if (request.method == 'PUT') request.response.headers.set('etag', '"v1"');
      await request.response.close();
    });
    try {
      final state = AppState(syncEnabled: true, syncProvider: 'webdav',
          syncWebDavUrl: 'http://127.0.0.1:${server.port}/dav/', papers: [PaperData(id: 'local')]);
      for (var i = 0; i < 3; i++) {
        if (i == 2) state.papers.first.title = 'changed';
        final result = await SyncManager.sync(state);
        expect(result.success, isTrue, reason: result.message);
      }
      expect(methods, ['GET', 'PROPFIND', 'MKCOL', 'GET', 'PUT', 'GET', 'GET', 'PUT']);
      expect(conditions.skip(4), ['*', '"v1"', '"v1"', '"v1"']);
    } finally {
      PathProviderPlatform.instance = previous;
      await server.close(force: true);
      await dir.delete(recursive: true);
    }
  });

  test('Persistent 409 does not permit creation over an existing remote', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final methods = <String>[];
    server.listen((request) async {
      methods.add(request.method);
      request.response.statusCode = request.method == 'PROPFIND' ? 207 : 409;
      await request.response.close();
    });
    try {
      final provider = WebDavSyncProvider(url: 'http://127.0.0.1:${server.port}/dav/',
          username: '', password: '', remotePath: '');
      await expectLater(provider.downloadDataJson(), throwsA(isA<HttpException>()));
      expect(methods, ['GET', 'PROPFIND', 'GET']);
    } finally {
      await server.close(force: true);
    }
  });

  test('Incoming deletion records are data changes, not configuration cancellation', () async {
    final dir = await Directory.systemTemp.createTemp('papertodo-tombstone-test-');
    final previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = TestPaths(dir.path);
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    var knowledgeRequests = 0;
    server.listen((request) async {
      if (request.uri.path == '/api/v1/sync/knowledge') knowledgeRequests++;
      request.response.headers.contentType = ContentType.json;
      if (request.method == 'GET') {
        request.response.write(jsonEncode({'schemaVersion': 1, 'papers': [], 'syncTombstones': [
          {'id': 'removed-paper', 'type': 'paper', 'deletedAt': 1},
        ]}));
      } else { await request.drain<void>(); request.response.write('{}'); }
      await request.response.close();
    });
    try {
      final state = AppState(syncEnabled: true, syncProvider: 'custom', syncCustomServerUrl: 'http://127.0.0.1:${server.port}',
          papers: [PaperData(id: 'local-paper')]);
      final result = await SyncManager.sync(state);
      expect(result.success, isTrue);
      expect(result.message, '同步成功');
      expect(state.syncTombstones.single.id, 'removed-paper');
      expect(state.lastSyncTimeUtc, greaterThan(0));
      state.papers.add(PaperData(id: 'knowledge', type: 'knowledge', knowledgeNodes: [
        KnowledgeNode(id: 'kept-here', content: '只保留本机'),
      ]));
      final partial = await SyncManager.sync(state);
      expect(partial.success, isFalse);
      expect(partial.message, contains('此服务器不支持知识同步'));
      expect(knowledgeRequests, 0);
      final persisted = await SyncManager.loadLocalState();
      expect(persisted.papers.singleWhere((p) => p.id == 'knowledge').knowledgeNodes.single.content, '只保留本机');
    } finally {
      await server.close(force: true);
      PathProviderPlatform.instance = previous;
      await dir.delete(recursive: true);
    }
  });

  test('Knowledge and standard sync retry and fail independently', () async {
    final dir = await Directory.systemTemp.createTemp('papertodo-channel-test-');
    final previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = TestPaths(dir.path);
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    var knowledgeUp = false;
    var standardUp = true;
    var knowledgeGets = 0;
    final knowledgeConditions = <String?>[];
    final received = <String, List<Map<String, dynamic>>>{};
    const knowledgePath = '/api/v1/sync/knowledge';
    const standardPath = '/api/v1/sync';
    server.listen((request) async {
      final path = request.uri.path;
      final response = request.response;
      response.headers.contentType = ContentType.json;
      if (path == '/api/v1/ping') {
        response.write('{"app":"PaperTodo.SyncServer","capabilities":["knowledge"]}');
      } else if (path == knowledgePath && !knowledgeUp || path == standardPath && !standardUp) {
        response.statusCode = 503;
      } else if (request.method == 'GET') {
        if (path == knowledgePath && ++knowledgeGets > 1) {
          response.headers.set('etag', '"competing"');
          response.write('{"schemaVersion":2,"papers":[{"id":"from-other","type":"knowledge"}],"syncTombstones":[]}');
        } else {
          response.statusCode = 404;
        }
      } else {
        final raw = await utf8.decoder.bind(request).join();
        (received[path] ??= []).add(jsonDecode(raw) as Map<String, dynamic>);
        if (path == knowledgePath) {
          knowledgeConditions.add(request.headers.value('if-match') ?? request.headers.value('if-none-match'));
          if (knowledgeConditions.length == 1) response.statusCode = 412;
        }
      }
      await response.close();
    });
    try {
      final state = AppState(syncEnabled: true, syncProvider: 'custom',
        syncCustomServerUrl: 'http://127.0.0.1:${server.port}', syncCustomToken: 'private',
        papers: [
          PaperData(id: 'todo'),
          PaperData(id: 'knowledge', type: 'knowledge', knowledgeNodes: [
            KnowledgeNode(id: 'node', content: '原文', textVersion: {'installation': 1}),
          ]),
        ],
      );
      final first = await SyncManager.sync(state);
      expect(first.success, isFalse);
      expect(first.message, contains('常规内容已同步'));
      expect(received[standardPath]!.single['papers'].map((p) => p['id']), ['todo']);
      expect(received[standardPath]!.single.keys, unorderedEquals(['schemaVersion', 'papers', 'syncTombstones']));
      expect(state.papers.singleWhere((p) => p.id == 'knowledge').knowledgeNodes.single.content, '原文');
      knowledgeUp = true;
      standardUp = false;
      final second = await SyncManager.sync(state);
      expect(second.success, isFalse);
      expect(second.message, contains('知识纸片已同步'));
      expect(knowledgeConditions, ['*', '"competing"']);
      expect(received[knowledgePath]!.last['papers'].map((p) => p['id']), ['from-other', 'knowledge']);
      expect((await SyncManager.loadLocalState()).papers.map((p) => p.id),
          unorderedEquals(['todo', 'from-other', 'knowledge']));
    } finally {
      await server.close(force: true);
      PathProviderPlatform.instance = previous;
      await dir.delete(recursive: true);
    }
  });

  test('Failed upload is not reported successful and contains no credentials', () async {
    final dir = await Directory.systemTemp.createTemp('papertodo-sync-test-');
    final previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = TestPaths(dir.path);
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    String? payload;
    server.listen((request) async {
      if (request.method == 'GET') { request.response.statusCode = 404; }
      else { payload = await utf8.decoder.bind(request).join(); request.response.statusCode = 403; }
      await request.response.close();
    });
    try {
      final state = AppState(syncEnabled: true, syncProvider: 'custom', syncCustomToken: 'private-token',
          syncS3SecretKey: 'private-key', syncCustomServerUrl: 'http://127.0.0.1:${server.port}',
          papers: [PaperData(id: 'p', content: 'saved')]);
      final result = await SyncManager.sync(state);
      expect(result.success, isFalse);
      expect(state.lastSyncTimeUtc, 0);
      expect(payload, isNotNull);
      expect(payload, isNot(contains('private')));
      expect((await SyncManager.loadLocalState()).papers.single.content, 'saved');
    } finally {
      await server.close(force: true);
      PathProviderPlatform.instance = previous;
      await dir.delete(recursive: true);
    }
  });

  test('Corrupt data remains untouched and saving cannot silently reset it', () async {
    final dir = await Directory.systemTemp.createTemp('papertodo-corrupt-test-');
    try {
      final file = File('${dir.path}/data.json');
      const original = '{"papers":[{"id":"recoverable","content":"important"';
      await file.writeAsString(original);
      final store = LocalStateStore(file);
      await expectLater(store.load(), throwsA(isA<LocalStateLoadException>()));
      await expectLater(store.save(AppState()), throwsA(isA<LocalStateLoadException>()));
      expect(await file.readAsString(), original);
      final restored = await store.restore(jsonEncode(SyncJson.document(AppState(papers: [PaperData(id: 'restored', content: 'from backup')]))));
      expect(restored.papers.single.content, 'from backup');
      expect((await store.load()).papers.single.id, 'restored');
      final originals = await dir.list().where((entry) => entry.path.contains('.before-restore-')).toList();
      expect(originals, hasLength(1));
      expect(await File(originals.single.path).readAsString(), original);
    } finally { await dir.delete(recursive: true); }
  });

  test('Validated backup recovery and concurrent queued saves preserve latest edits', () async {
    final dir = await Directory.systemTemp.createTemp('papertodo-backup-test-');
    try {
      final file = File('${dir.path}/data.json');
      final store = LocalStateStore(file);
      final state = AppState(papers: [PaperData(id: 'p', content: 'one', updatedAt: 10)]);
      await store.save(state);
      final pending = <Future<void>>[];
      for (var i = 0; i < 12; i++) {
        state.papers[0]..content = '$i'..updatedAt = 20 + i;
        pending.add(store.save(state));
      }
      await Future.wait(pending);
      expect((await store.load()).papers.single.content, '11');
      await file.writeAsString('broken');
      final recovered = await store.load();
      expect(recovered.papers.single.content, '10');
      expect(recovered.recoveryMessage, isNotNull);
      expect(await file.readAsString(), 'broken');
      expect(await dir.list().any((entry) => entry.path.contains('.corrupt-')), isTrue);
      await store.save(recovered);
      expect((await store.load()).papers.single.content, '10');
    } finally { await dir.delete(recursive: true); }
  });

  test('Missing fields preserve canvas, explicit empty fields clear it, and references remain live', () {
    final paper = PaperData(id: 'p', updatedAt: 10, noteCanvasElements: [{'id': 'code', 'text': 'keep'}],
        items: [PaperItem(id: 'i', updatedAt: 10, todoColumnWidths: [0.3, 0.7])]);
    final state = AppState(papers: [paper]);
    final item = paper.items.single;
    final remote = SyncJson.parse('{"papers":[{"id":"p","content":"new","updatedAt":20,"items":[{"id":"i","done":true,"updatedAt":20}]}]}');
    final result = DataMergeEngine.merge(state, remote);
    SyncJson.apply(state, result.mergedState);
    expect(identical(state.papers.single, paper), isTrue);
    expect(identical(paper.items.single, item), isTrue);
    expect(paper.noteCanvasElements.single['text'], 'keep');
    expect(item.todoColumnWidths, [0.3, 0.7]);
    expect(paper.content, 'new');
    final deletion = SyncJson.parse('{"papers":[{"id":"p","updatedAt":30,"noteCanvasElements":[]}]}');
    expect(DataMergeEngine.merge(state, deletion).mergedState.papers.single.noteCanvasElements, isEmpty);
  });

  test('Item-only edits trigger upload; equal timestamps converge; old deletions remain', () {
    final a = AppState(papers: [PaperData(id: 'p', updatedAt: 10,
        items: [PaperItem(id: 'i', text: 'new', updatedAt: 20)])]);
    final b = AppState.fromJson(SyncJson.cloneMap(a.toJson()));
    b.papers[0].items[0]..text = 'old'..updatedAt = 10;
    expect(DataMergeEngine.merge(a, b).hasChangesToRemote, isTrue);
    a.syncTombstones.add(SyncTombstone(id: 'old-paper', type: 'paper', deletedAt: 1));
    expect(DataMergeEngine.merge(a, b).mergedState.syncTombstones.single.deletedAt, 1);
    a.papers[0].content = '中文😀'; b.papers[0].content = 'other';
    expect(SyncJson.canonical(SyncJson.document(DataMergeEngine.merge(a, b).mergedState)),
        SyncJson.canonical(SyncJson.document(DataMergeEngine.merge(b, a).mergedState)));
  });
}
