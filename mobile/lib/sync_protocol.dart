import 'dart:convert';
import 'models.dart';

part 'knowledge_sync.dart';

enum SyncChannel { standard, knowledge }

class SyncJson {
  static const devicePaperFields = {
    'x', 'y', 'width', 'height', 'isVisible', 'alwaysOnTop', 'isCollapsed',
    'isPinnedToDesktop', 'textZoom', 'capsuleSide', 'capsuleMonitorDeviceName',
  };
  static Map<String, dynamic> cloneMap(Map<String, dynamic> value) =>
      Map<String, dynamic>.from(jsonDecode(jsonEncode(value)) as Map);
  static Map<String, dynamic> item(PaperItem value) {
    final json = value.toJson();
    if (value.presentSyncFields != null) {
      json.removeWhere((key, _) => !value.presentSyncFields!.contains(key));
    }
    return json;
  }
  static Map<String, dynamic> paper(PaperData value, {bool includeItems = true}) {
    final json = value.toJson();
    if (value.presentSyncFields != null) {
      json.removeWhere((key, _) => !value.presentSyncFields!.contains(key));
    }
    json.removeWhere((key, _) => devicePaperFields.contains(key) || key == 'items');
    json.remove('knowledgeNodes');
    json.remove('knowledgeConflicts');
    if (value.type == 'knowledge' && includeItems) {
      if (value.presentSyncFields?.contains('knowledgeNodes') != false) {
        final nodes = [...value.knowledgeNodes]..sort((a, b) => a.id.compareTo(b.id));
        json['knowledgeNodes'] = nodes.map(KnowledgeSync.node).toList();
      }
      if (value.knowledgeConflicts.isNotEmpty) {
        final conflicts = [...value.knowledgeConflicts]
          ..sort((a, b) => KnowledgeSync.conflictKey(a).compareTo(KnowledgeSync.conflictKey(b)));
        json['knowledgeConflicts'] = conflicts.map((conflict) => conflict.toJson()).toList();
      }
    }
    if (includeItems) {
      final items = [...value.items]..sort((a, b) => a.id.compareTo(b.id));
      json['items'] = items.map(item).toList();
    }
    return json;
  }
  static Map<String, dynamic> paperContent(PaperData value) =>
      paper(value, includeItems: false)
        ..remove('paperOrder')
        ..remove('paperOrderUpdatedAt')
        ..remove('desktopVisibility')
        ..remove('desktopPosition')
        ..remove('desktopSize');

  // Desktop layout is carried through mobile sync without applying it to the
  // phone's interface. Use the same tie-breaks as the Windows merge.
  static void mergeDesktopLayout(PaperData paper, PaperData? local, PaperData? remote) {
    for (final key in ['desktopVisibility', 'desktopPosition', 'desktopSize']) {
      Map? read(PaperData? source) {
        final value = source?.extraFields[key];
        if (value is! Map || value['updatedAt'] is! int || value['updatedAt'] <= 0) return null;
        if (key == 'desktopVisibility') return value['visible'] is bool ? value : null;
        if (key == 'desktopSize') {
          final w = value['width'], h = value['height'];
          return w is num && h is num && w.isFinite && h.isFinite &&
              w >= 220 && h >= 160 ? value : null;
        }
        final x = value['xRatio'], y = value['yRatio'];
        return x is num && y is num && x.isFinite && y.isFinite &&
            x >= 0 && x <= 1 && y >= 0 && y <= 1 ? value : null;
      }

      final a = read(local);
      final b = read(remote);
      var winner = a ?? b;
      if (a != null && b != null) {
        final tieWins = key == 'desktopVisibility'
            ? b['visible'] == true && a['visible'] == false
            : key == 'desktopSize'
            ? b['width'] > a['width'] || b['width'] == a['width'] && b['height'] > a['height']
            : b['xRatio'] > a['xRatio'] || b['xRatio'] == a['xRatio'] && b['yRatio'] > a['yRatio'];
        if (b['updatedAt'] > a['updatedAt'] ||
            b['updatedAt'] == a['updatedAt'] && tieWins) {
          winner = b;
        }
      }
      if (winner == null) {
        paper.extraFields.remove(key);
      } else {
        paper.extraFields[key] = cloneMap(winner.cast<String, dynamic>());
      }
    }
  }

  static String tombstoneKey(SyncTombstone t) => '${t.type}:${t.parentPaperId ?? ''}:${t.id}';
  static bool isKnowledgeDeletion(SyncTombstone t) => t.type == 'knowledgePaper' || t.type == 'knowledgeNode';
  static bool _inChannel(bool knowledge, SyncChannel? channel) =>
      channel == null || knowledge == (channel == SyncChannel.knowledge);

  static Map<String, dynamic> document(AppState state, {SyncChannel? channel}) {
    final papers = state.papers.where((p) => _inChannel(p.type == 'knowledge', channel)).toList()
      ..sort((a, b) => a.id.compareTo(b.id));
    final tombstones = state.syncTombstones.where((t) => _inChannel(isKnowledgeDeletion(t), channel)).toList()
      ..sort((a, b) => tombstoneKey(a).compareTo(tombstoneKey(b)));
    return {
      'schemaVersion': channel == SyncChannel.knowledge ||
          channel == null && (papers.any((p) => p.type == 'knowledge') || tombstones.any(isKnowledgeDeletion)) ? 2 : 1,
      'papers': papers.map((p) => paper(p)).toList(),
      'syncTombstones': tombstones.map((t) {
        final json = t.toJson();
        if (t.type != 'knowledgeNode' && t.deleteVersion.isEmpty) json.remove('deleteVersion');
        if (t.recoveryNodes.isEmpty) json.remove('recoveryNodes');
        return json;
      }).toList(),
    };
  }
  static void validate(Map<String, dynamic> root) {
    if (root['papers'] is! List) throw const FormatException('缺少纸片列表，原数据未修改。');
    final paperIds = <String>{};
    for (final raw in root['papers'] as List) {
      if (raw is! Map || raw['id'] is! String || (raw['id'] as String).isEmpty ||
          !paperIds.add(raw['id'] as String)) {
        throw const FormatException('纸片标识缺失或重复，原数据未修改。');
      }
      if (raw['items'] != null && raw['items'] is! List) throw const FormatException('待办列表格式无效。');
      final itemIds = <String>{};
      for (final entry in (raw['items'] as List? ?? [])) {
        if (entry is! Map || entry['id'] is! String || (entry['id'] as String).isEmpty ||
            !itemIds.add(entry['id'] as String)) {
          throw const FormatException('待办标识缺失或重复，原数据未修改。');
        }
      }
      if (raw['type'] == 'knowledge' && raw.containsKey('knowledgeNodes') && raw['knowledgeNodes'] is! List ||
          raw['knowledgeNodes'] != null && raw['knowledgeNodes'] is! List) {
        throw const FormatException('知识节点列表格式无效。');
      }
      final nodeIds = <String>{};
      for (final node in raw['knowledgeNodes'] as List? ?? []) {
        if (node is! Map || node['id'] is! String || (node['id'] as String).trim().isEmpty ||
            !nodeIds.add(node['id'] as String)) {
          throw const FormatException('知识节点标识缺失或重复，原数据未修改。');
        }
      }
    }
    if (root['syncTombstones'] != null && root['syncTombstones'] is! List) {
      throw const FormatException('删除记录格式无效。');
    }
  }
  static AppState parse(String text, {SyncChannel? channel}) {
    final root = Map<String, dynamic>.from(jsonDecode(text) as Map);
    validate(root);
    if (channel == SyncChannel.knowledge && root['schemaVersion'] != 2) {
      throw const FormatException('知识同步版本不受支持。');
    }
    final state = AppState.fromJson({'papers': root['papers'], 'syncTombstones': root['syncTombstones'] ?? []});
    final papers = root['papers'] as List;
    for (var n = 0; n < state.papers.length; n++) {
      final raw = Map<String, dynamic>.from(papers[n] as Map);
      final p = state.papers[n];
      if (!_inChannel(p.type == 'knowledge', channel)) {
        throw const FormatException('纸片属于另一条同步通道。');
      }
      p.presentSyncFields = raw.keys.toSet();
      p.updatedAt = raw['updatedAt'] as int? ?? 0;
      final items = raw['items'] as List? ?? [];
      for (var i = 0; i < p.items.length; i++) {
        final itemRaw = Map<String, dynamic>.from(items[i] as Map);
        p.items[i].presentSyncFields = itemRaw.keys.toSet();
        p.items[i].updatedAt = itemRaw['updatedAt'] as int? ?? p.updatedAt;
      }
      final nodes = raw['knowledgeNodes'] as List? ?? [];
      for (var i = 0; i < p.knowledgeNodes.length; i++) {
        final node = Map<String, dynamic>.from(nodes[i] as Map);
        p.knowledgeNodes[i].presentSyncFields = node.keys.toSet();
      }
    }
    if (state.syncTombstones.any((t) => !_inChannel(isKnowledgeDeletion(t), channel))) {
      throw const FormatException('删除记录属于另一条同步通道。');
    }
    if (state.syncTombstones.any((t) => isKnowledgeDeletion(t) &&
        (t.id.trim().isEmpty || t.type == 'knowledgeNode' && (t.parentPaperId?.trim().isEmpty ?? true)))) {
      throw const FormatException('知识删除记录缺少节点或纸片标识。');
    }
    return state;
  }
  static String canonical(dynamic value) {
    String stringKey(String text) =>
        's${text.codeUnits.map((c) => c.toRadixString(16).padLeft(4, '0')).join()}';
    if (value == null) return 'null';
    if (value is String) return stringKey(value);
    if (value is Map) {
      final keys = value.keys.cast<String>().toList()..sort();
      return '{${keys.map((k) => '${stringKey(k)}:${canonical(value[k])}').join(',')}}';
    }
    if (value is List) return '[${value.map(canonical).join(',')}]';
    if (value is double && value == value.truncateToDouble()) return value.toInt().toString();
    return value.toString();
  }
  static Map<String, dynamic> mergeFields(
      Map<String, dynamic> local, Map<String, dynamic> remote, int localTime, int remoteTime) {
    final remoteWins = remoteTime > localTime ||
        remoteTime == localTime && canonical(remote).compareTo(canonical(local)) > 0;
    return cloneMap(remoteWins ? {...local, ...remote} : {...remote, ...local});
  }
  // Dialogs and editors hold these objects. Preserve their identities during sync.
  static void apply(AppState state, AppState merged) {
    final existing = {for (final p in state.papers) p.id: p};
    state.papers = merged.papers.map((incoming) {
      final target = existing[incoming.id];
      if (target == null) return PaperData.fromJson(cloneMap(incoming.toJson()));
      final oldItems = {for (final i in target.items) i.id: i};
      target.items = incoming.items.map((value) {
        final item = oldItems[value.id] ?? PaperItem(id: value.id);
        item
          ..text = value.text
          ..done = value.done
          ..order = value.order
          ..updatedAt = value.updatedAt
          ..isDeleted = value.isDeleted
          ..linkedNoteId = value.linkedNoteId
          ..dueAtLocal = value.dueAtLocal
          ..todoColumnCount = value.todoColumnCount
          ..todoExtraColumns = [...value.todoExtraColumns]
          ..todoColumnWidths = [...value.todoColumnWidths]
          ..reminderIntervalValue = value.reminderIntervalValue
          ..reminderIntervalUnit = value.reminderIntervalUnit
          ..extraFields = cloneMap(value.extraFields)
          ..presentSyncFields = null;
        return item;
      }).toList();
      final oldNodes = {for (final node in target.knowledgeNodes) node.id: node};
      target.knowledgeNodes = incoming.knowledgeNodes.map((value) {
        final node = oldNodes[value.id] ?? KnowledgeNode(id: value.id);
        return node
          ..parentId = value.parentId
          ..order = value.order
          ..placement = value.placement
          ..title = value.title
          ..content = value.content
          ..summary = value.summary
          ..textVersion = Map.of(value.textVersion)
          ..moveVersion = Map.of(value.moveVersion)
          ..extraFields = cloneMap(value.extraFields)
          ..presentSyncFields = null;
      }).toList();
      final oldElements = <Object?, Map>{
        for (final element in target.noteCanvasElements.whereType<Map>())
          if (element['id'] != null) element['id']: element,
      };
      final elements = (jsonDecode(jsonEncode(incoming.noteCanvasElements)) as List).map((value) {
        final element = value is Map ? oldElements[value['id']] : null;
        if (element == null || value is! Map) return value;
        if (element is Map<String, String>) {
          if (value.entries.any((entry) => entry.key is! String || entry.value is! String)) return value;
          return element..clear()..addAll(value.cast<String, String>());
        }
        return element..clear()..addAll(value);
      }).toList();
      target
        ..paperOrder = incoming.paperOrder
        ..paperOrderUpdatedAt = incoming.paperOrderUpdatedAt
        ..type = incoming.type
        ..title = incoming.title
        ..content = incoming.content
        ..updatedAt = incoming.updatedAt
        ..isDeleted = incoming.isDeleted
        ..noteCanvasElements = elements
        ..knowledgeConflicts = incoming.knowledgeConflicts.map((c) => KnowledgeConflict.fromJson(cloneMap(c.toJson()))).toList()
        ..extraFields = cloneMap(incoming.extraFields)
        ..presentSyncFields = null;
      return target;
    }).toList();
    state.syncTombstones = merged.syncTombstones.map((t) => SyncTombstone.fromJson(t.toJson())).toList();
  }
}

class DataMergeEngine {
  static DataMergeResult merge(AppState local, AppState remote, {SyncChannel? channel}) {
    final tombstones = <String, SyncTombstone>{};
    void add(SyncTombstone t) {
      if (t.id.isEmpty) return;
      final key = SyncJson.tombstoneKey(t);
      final previous = tombstones[key];
      if (previous == null) {
        tombstones[key] = SyncTombstone.fromJson(SyncJson.cloneMap(t.toJson()));
        return;
      }
      tombstones[key] = SyncTombstone.fromJson(
          SyncJson.mergeFields(previous.toJson(), t.toJson(), previous.deletedAt, t.deletedAt))
        ..deleteVersion = KnowledgeSync.join([previous.deleteVersion, t.deleteVersion])
        ..recoveryNodes = KnowledgeSync.recoveryUnion([
          ...previous.recoveryNodes,
          ...SyncTombstone.fromJson(SyncJson.cloneMap(t.toJson())).recoveryNodes,
        ]);
    }
    for (final state in [local, remote]) {
      for (final t in state.syncTombstones) { add(t); }
      for (final p in state.papers) {
        final paperChannel = p.type == 'knowledge' ? SyncChannel.knowledge : SyncChannel.standard;
        if (channel != null && paperChannel != channel) continue;
        if (p.isDeleted) {
          add(SyncTombstone(id: p.id,
            type: p.type == 'knowledge' ? 'knowledgePaper' : 'paper', deletedAt: p.updatedAt));
        }
        for (final i in p.items.where((i) => i.isDeleted)) {
          add(SyncTombstone(id: i.id, parentPaperId: p.id, deletedAt: i.updatedAt));
        }
      }
    }
    bool deleted(String type, String id, String? parent, int timestamp) =>
        tombstones.values.any((t) => t.type == type && t.id == id &&
            (type == 'paper' || t.parentPaperId == null || t.parentPaperId!.isEmpty || t.parentPaperId == parent) &&
            t.deletedAt >= timestamp);
    int max(int a, int b) => a > b ? a : b;
    final locals = {for (final p in local.papers) p.id: p};
    final remotes = {for (final p in remote.papers) p.id: p};
    // Use a single tie-break for the entire ordering on both clients.
    var preferRemoteOrder = false;
    for (final id in locals.keys.where(remotes.containsKey).toList()..sort()) {
      final a = locals[id]!;
      final b = remotes[id]!;
      if (a.paperOrder != null && b.paperOrder != null && a.paperOrder != b.paperOrder &&
          a.paperOrderUpdatedAt == b.paperOrderUpdatedAt) {
        preferRemoteOrder = b.paperOrder! < a.paperOrder!;
        break;
      }
    }
    final papers = <PaperData>[];
    for (final id in {...locals.keys, ...remotes.keys}) {
      final a = locals[id];
      final b = remotes[id];
      final knowledge = (a ?? b!).type == 'knowledge';
      if (a != null && b != null && (a.type == 'knowledge') != (b.type == 'knowledge')) {
        throw const FormatException('同一纸片出现在两条同步通道中。');
      }
      final paperChannel = knowledge ? SyncChannel.knowledge : SyncChannel.standard;
      if (channel != null && paperChannel != channel) {
        if (a != null) papers.add(PaperData.fromJson(SyncJson.cloneMap(a.toJson())));
        continue;
      }
      if (!knowledge && deleted('paper', id, null, max(a?.updatedAt ?? 0, b?.updatedAt ?? 0))) continue;
      final fields = a != null && b != null
          ? SyncJson.mergeFields(SyncJson.paperContent(a),
              SyncJson.paperContent(b), a.updatedAt, b.updatedAt)
          : SyncJson.paper(a ?? b!, includeItems: false);
      final p = PaperData.fromJson({...SyncJson.cloneMap((a ?? b!).toJson()), ...fields});
      if (a != null && b != null && b.paperOrder != null &&
          (a.paperOrder == null || b.paperOrderUpdatedAt > a.paperOrderUpdatedAt ||
              b.paperOrderUpdatedAt == a.paperOrderUpdatedAt && preferRemoteOrder)) {
        p.paperOrder = b.paperOrder;
        p.paperOrderUpdatedAt = b.paperOrderUpdatedAt;
      }
      SyncJson.mergeDesktopLayout(p, a, b);
      p.isDeleted = false;
      if (knowledge) {
        KnowledgeSync.merge(p, a, b, tombstones);
        if (!tombstones.containsKey('knowledgePaper::$id')) papers.add(p);
        continue;
      }
      final ai = {for (final i in a?.items ?? <PaperItem>[]) i.id: i};
      final bi = {for (final i in b?.items ?? <PaperItem>[]) i.id: i};
      final items = <PaperItem>[];
      for (final itemId in {...ai.keys, ...bi.keys}) {
        final x = ai[itemId];
        final y = bi[itemId];
        if (deleted('item', itemId, id, max(x?.updatedAt ?? 0, y?.updatedAt ?? 0))) continue;
        final item = PaperItem.fromJson(x != null && y != null
            ? SyncJson.mergeFields(SyncJson.item(x), SyncJson.item(y), x.updatedAt, y.updatedAt)
            : SyncJson.cloneMap((x ?? y!).toJson()));
        item.isDeleted = false;
        items.add(item);
      }
      items.sort((x, y) {
        final order = x.order.compareTo(y.order);
        return order != 0 ? order : x.id.compareTo(y.id);
      });
      p.items = items;
      papers.add(p);
    }
    final merged = AppState.fromJson(SyncJson.cloneMap(local.toJson()))
      ..papers = papers
      ..syncTombstones = tombstones.values.toList();
    final content = SyncJson.canonical(SyncJson.document(merged, channel: channel));
    return DataMergeResult(
      mergedState: merged,
      hasChangesToLocal: content != SyncJson.canonical(SyncJson.document(local, channel: channel)),
      hasChangesToRemote: content != SyncJson.canonical(SyncJson.document(remote, channel: channel)),
    );
  }
}

typedef _KnowledgeSnapshot = ({
  String text,
  String move,
  Map<String, int> textVersion,
  Map<String, int> moveVersion,
  String textConflicts,
  String moveConflicts,
});

class SyncChangeTracker {
  Map<String, ({String content, int time, String? parent})> _baseline = {};
  Map<(String, String), _KnowledgeSnapshot> _knowledge = {};
  Map<(String, String), _KnowledgeSnapshot> _knowledgeState(AppState state) {
    final entries = <(String, String), _KnowledgeSnapshot>{};
    for (final paper in state.papers.where((p) => p.type == 'knowledge')) {
      final conflicts = <(String, String), List<String>>{};
      for (final conflict in paper.knowledgeConflicts) {
        (conflicts[(conflict.nodeId, conflict.kind)] ??= []).add(KnowledgeSync.conflictKey(conflict));
      }
      for (final node in paper.knowledgeNodes) {
        String groupConflicts(String kind) =>
            ((conflicts[(node.id, kind)] ?? <String>[])..sort()).join('\n');
        entries[(paper.id, node.id)] = (
          text: SyncJson.canonical(KnowledgeSync.group(node, 'text')),
          move: SyncJson.canonical(KnowledgeSync.group(node, 'move')),
          textVersion: Map.of(node.textVersion),
          moveVersion: Map.of(node.moveVersion),
          textConflicts: groupConflicts('text'),
          moveConflicts: groupConflicts('move'),
        );
      }
    }
    return entries;
  }

  String _paperKey(PaperData paper) => '${paper.type == 'knowledge' ? 'knowledgePaper' : 'paper'}:${paper.id}';

  Map<String, ({String content, int time, String? parent})> _snapshot(AppState state) {
    String fingerprint(Map<String, dynamic> map) {
      map.remove('updatedAt');
      return SyncJson.canonical(map);
    }
    return {
      for (final p in state.papers) ...{
        _paperKey(p): (content: fingerprint(SyncJson.paperContent(p)), time: p.updatedAt, parent: null),
        for (final i in p.items)
          'item:${i.id}': (content: fingerprint(SyncJson.item(i)), time: i.updatedAt, parent: p.id),
      },
    };
  }
  void capture(AppState state) {
    _baseline = _snapshot(state);
    _knowledge = _knowledgeState(state);
  }
  void update(AppState state) {
    final snapshot = _snapshot(state);
    final now = DateTime.now().millisecondsSinceEpoch;
    final currentNodes = _knowledgeState(state);
    for (final paper in state.papers.where((p) => p.type == 'knowledge')) {
      for (final node in paper.knowledgeNodes) {
        final current = currentNodes[(paper.id, node.id)]!;
        final old = _knowledge[(paper.id, node.id)];
        if (old == null || current.text != old.text || current.textConflicts != old.textConflicts) {
          if (old == null ? node.textVersion.isEmpty : !KnowledgeSync.dominates(node.textVersion, old.textVersion)) {
            node.textVersion = KnowledgeSync.advance(state.knowledgeActorId, [node.textVersion, old?.textVersion ?? {}]);
          }
          paper.knowledgeConflicts.removeWhere((c) => c.nodeId == node.id && c.kind == 'text');
        }
        if (old == null || current.move != old.move || current.moveConflicts != old.moveConflicts) {
          if (old == null ? node.moveVersion.isEmpty : !KnowledgeSync.dominates(node.moveVersion, old.moveVersion)) {
            node.moveVersion = KnowledgeSync.advance(state.knowledgeActorId, [node.moveVersion, old?.moveVersion ?? {}]);
          }
          paper.knowledgeConflicts.removeWhere((c) => c.nodeId == node.id && c.kind == 'move');
        }
      }
    }
    final knownDeletions = {
      for (final t in state.syncTombstones.where((t) => t.type == 'knowledgeNode')) (t.parentPaperId, t.id): t,
    };
    for (final entry in _knowledge.entries.where((e) => !currentNodes.containsKey(e.key))) {
      final (paper, node) = entry.key;
      final previous = knownDeletions[entry.key];
      final lastSeen = KnowledgeSync.join([entry.value.textVersion, entry.value.moveVersion]);
      if (previous == null) {
        state.syncTombstones.add(SyncTombstone(
          type: 'knowledgeNode', id: node, parentPaperId: paper, deletedAt: now,
          deleteVersion: KnowledgeSync.advance(state.knowledgeActorId, [lastSeen]),
        ));
      } else if (!KnowledgeSync.dominates(previous.deleteVersion, lastSeen)) {
        previous.deleteVersion = KnowledgeSync.advance(state.knowledgeActorId, [lastSeen, previous.deleteVersion]);
      }
    }
    int next(int previous, int current) {
      final floor = (previous > current ? previous : current) + 1;
      return now > floor ? now : floor;
    }
    for (final p in state.papers) {
      final key = _paperKey(p);
      final old = _baseline[key];
      if (old != null && old.content != snapshot[key]!.content) p.updatedAt = next(old.time, p.updatedAt);
      for (final i in p.items) {
        final old = _baseline['item:${i.id}'];
        if (old != null && old.content != snapshot['item:${i.id}']!.content) i.updatedAt = next(old.time, i.updatedAt);
      }
    }
    for (final entry in _baseline.entries.where((e) => !snapshot.containsKey(e.key))) {
      final split = entry.key.indexOf(':');
      final type = entry.key.substring(0, split);
      final id = entry.key.substring(split + 1);
      final matches = state.syncTombstones.where((t) => t.id == id && t.type == type && t.parentPaperId == entry.value.parent);
      if (matches.isEmpty) {
        state.syncTombstones.add(SyncTombstone(id: id, type: type, parentPaperId: entry.value.parent,
            deletedAt: next(entry.value.time, entry.value.time)));
      } else {
        matches.first.deletedAt = next(entry.value.time, matches.first.deletedAt);
      }
    }
    capture(state);
  }
}
