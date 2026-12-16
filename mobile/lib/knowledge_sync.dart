part of 'sync_protocol.dart';

class KnowledgeSync {
  static const _textFields = ['title', 'content', 'summary'];
  static const _moveFields = ['parentId', 'order', 'placement'];
  static List<String> fields(String kind) => kind == 'text' ? _textFields : _moveFields;
  static String _versionKey(String kind) => kind == 'text' ? 'textVersion' : 'moveVersion';
  static Map<String, int> version(KnowledgeNode node, String kind) =>
      kind == 'text' ? node.textVersion : node.moveVersion;

  static Map<String, int> join(Iterable<Map<String, int>> versions) {
    final result = <String, int>{};
    for (final vector in versions) {
      for (final entry in vector.entries) {
        if (entry.value > (result[entry.key] ?? 0)) result[entry.key] = entry.value;
      }
    }
    return result;
  }

  static bool covers(Map<String, int> a, Map<String, int> b) =>
      b.entries.every((entry) => (a[entry.key] ?? 0) >= entry.value);

  static bool dominates(Map<String, int> a, Map<String, int> b) =>
      covers(a, b) && !covers(b, a);

  static Map<String, int> advance(String actor, Iterable<Map<String, int>> versions) {
    final result = join(versions);
    result[actor] = (result[actor] ?? 0) + 1;
    return result;
  }

  static Map<String, dynamic> node(KnowledgeNode value) {
    final json = value.toJson();
    final present = value.presentSyncFields;
    if (present != null) json.removeWhere((key, _) => !present.contains(key));
    return json;
  }

  static Map<String, dynamic> group(KnowledgeNode value, String kind) {
    final json = node(value);
    return {
      for (final field in fields(kind))
        if (json.containsKey(field)) field: json[field],
    };
  }

  static String _candidateKey(KnowledgeNode node, String kind) =>
      SyncJson.canonical(group(node, kind)) + SyncJson.canonical(version(node, kind));

  static String conflictKey(KnowledgeConflict conflict) =>
      '${conflict.nodeId}:${conflict.kind}:${_candidateKey(conflict.candidate, conflict.kind)}';

  static int _compare(KnowledgeNode a, KnowledgeNode b, String kind) {
    if (kind == 'move') {
      if ((a.placement == 'manual') != (b.placement == 'manual')) {
        return a.placement == 'manual' ? -1 : 1;
      }
      final parent = (a.parentId ?? '').compareTo(b.parentId ?? '');
      if (parent != 0) return parent;
      final order = a.order.compareTo(b.order);
      if (order != 0) return order;
    }
    return _candidateKey(a, kind).compareTo(_candidateKey(b, kind));
  }

  static void _mergeGroup(
    Map<String, dynamic> output,
    String id,
    String kind,
    Iterable<KnowledgeNode> candidates,
    List<KnowledgeConflict> conflicts,
  ) {
    final defaults = group(KnowledgeNode(id: id), kind);
    for (final field in fields(kind)) {
      if (output.containsKey(field)) defaults[field] = output[field];
    }
    KnowledgeNode complete(KnowledgeNode node) => KnowledgeNode.fromJson({
      ...defaults,
      ...group(node, kind),
      'id': id,
      _versionKey(kind): version(node, kind),
    });
    final all = {
      for (final node in candidates.map(complete)) _candidateKey(node, kind): node,
    }.values;
    final frontier = all.where((node) =>
        !all.any((other) => dominates(version(other, kind), version(node, kind)))).toList()
      ..sort((a, b) => _compare(a, b, kind));
    output.addAll(group(frontier.first, kind));
    output[_versionKey(kind)] = join(all.map((node) => version(node, kind)));
    if (frontier.length <= 1) return;
    for (final alternative in frontier) {
      conflicts.add(KnowledgeConflict(nodeId: id, kind: kind, candidate: KnowledgeNode.fromJson({
        ...group(alternative, kind),
        'id': id,
        _versionKey(kind): version(alternative, kind),
      })));
    }
  }

  static List<KnowledgeNode> recoveryUnion(Iterable<KnowledgeNode> nodes) {
    final byText = <String, KnowledgeNode>{};
    for (final item in nodes) {
      final key = _candidateKey(item, 'text');
      final previous = byText[key];
      if (previous == null ||
          SyncJson.canonical(node(item)).compareTo(SyncJson.canonical(node(previous))) < 0) {
        byText[key] = item;
      }
    }
    return [for (final key in byText.keys.toList()..sort()) byText[key]!];
  }

  static void merge(PaperData result, PaperData? local, PaperData? remote,
      Map<String, SyncTombstone> tombstones) {
    final left = {for (final n in local?.knowledgeNodes ?? <KnowledgeNode>[]) n.id: n};
    final right = {for (final n in remote?.knowledgeNodes ?? <KnowledgeNode>[]) n.id: n};
    Map<(String, String), List<KnowledgeNode>> conflictsByGroup(PaperData? paper) {
      final result = <(String, String), List<KnowledgeNode>>{};
      for (final conflict in paper?.knowledgeConflicts ?? <KnowledgeConflict>[]) {
        (result[(conflict.nodeId, conflict.kind)] ??= []).add(conflict.candidate);
      }
      return result;
    }
    final leftConflicts = conflictsByGroup(local);
    final rightConflicts = conflictsByGroup(remote);
    result.knowledgeNodes = [];
    result.knowledgeConflicts = [];
    for (final id in {...left.keys, ...right.keys}.toList()..sort()) {
      final a = left[id];
      final b = right[id];
      final output = a != null && b != null
          ? SyncJson.mergeFields(node(a), node(b), 0, 0)
          : node((a ?? b)!);
      Iterable<KnowledgeNode> candidates(String kind) sync* {
        if (a != null) yield* leftConflicts[(id, kind)] ?? [a];
        if (b != null) yield* rightConflicts[(id, kind)] ?? [b];
      }
      final conflicts = <KnowledgeConflict>[];
      _mergeGroup(output, id, 'text', candidates('text'), conflicts);
      _mergeGroup(output, id, 'move', candidates('move'), conflicts);
      final merged = KnowledgeNode.fromJson(SyncJson.cloneMap(output));
      final deleted = tombstones['knowledgeNode:${result.id}:$id'];
      if (deleted != null) {
        final texts = conflicts.where((c) => c.kind == 'text').map((c) => c.candidate).toList();
        deleted.recoveryNodes = recoveryUnion([
          ...deleted.recoveryNodes,
          for (final text in texts.isEmpty ? [merged] : texts)
            if (!covers(deleted.deleteVersion, text.textVersion))
              KnowledgeNode.fromJson(SyncJson.cloneMap({
                ...node(merged),
                ...group(text, 'text'),
                'textVersion': text.textVersion,
              })),
        ]);
      } else {
        result.knowledgeNodes.add(merged);
        result.knowledgeConflicts.addAll(conflicts);
      }
    }
  }

  static Set<String> pendingInView(PaperData paper) {
    final parents = {
      for (final node in paper.knowledgeNodes)
        node.id: node.placement == 'pending' ? null : node.parentId,
    };
    final visited = <String>{};
    final pending = <String>{};
    for (final entry in parents.entries) {
      if (entry.value != null && !parents.containsKey(entry.value)) pending.add(entry.key);
      final path = <String, int>{};
      String? current = entry.key;
      while (current != null && parents.containsKey(current) && !visited.contains(current)) {
        final start = path[current];
        if (start != null) {
          final cycle = path.keys.skip(start).toList()..sort();
          pending.add(cycle.last);
          break;
        }
        path[current] = path.length;
        current = parents[current];
      }
      visited.addAll(path.keys);
    }
    return pending;
  }
}
