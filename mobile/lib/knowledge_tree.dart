import 'dart:convert';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:unorm_dart/unorm_dart.dart' as unicode;

import 'models.dart';

String normalizeKnowledge(String value) {
  final normalized = value.codeUnits.every((code) => code < 128)
      ? value
      : unicode.nfkc(value);
  return normalized
      .toLowerCase()
      .replaceAll(RegExp(r'\s+', unicode: true), ' ')
      .trim();
}

String knowledgeTitle(String content) {
  final first = content.trim().split(RegExp(r'[\r\n。！？!?]')).firstOrNull ?? '';
  final title = first.trim().isEmpty ? content.trim() : first.trim();
  return String.fromCharCodes(title.runes.take(80));
}

// Older clients may store a separate title and summary, or derive a title
// from the first sentence. Display each distinct part only once.
String knowledgeText(KnowledgeNode node) {
  final title = node.title.trim();
  final body = node.content.trim();
  return {
    if (title.isNotEmpty &&
        title != knowledgeTitle(body) &&
        !body.startsWith(title))
      title,
    if (body.isNotEmpty) body,
    if (node.summary.trim().isNotEmpty) node.summary.trim(),
  }.join('\n\n');
}

class KnowledgeTree {
  final PaperData paper;
  late final byId = {for (final node in paper.knowledgeNodes) node.id: node};
  late final pending = {
    ...KnowledgeSync.pendingInView(paper),
    for (final node in byId.values)
      if (node.placement == 'pending') node.id,
  };
  late final children = _groupChildren();
  late final semanticInputs = {
    for (final node in byId.values)
      node.id: [node.title, node.content, node.summary, pathLabel(node.id)],
  };
  late final semanticKeys = {
    for (final entry in semanticInputs.entries)
      entry.key: sha256
          .convert(utf8.encode(jsonEncode(entry.value)))
          .toString(),
  };

  KnowledgeTree(this.paper);

  Map<String?, List<KnowledgeNode>> _groupChildren() {
    final result = <String?, List<KnowledgeNode>>{};
    for (final node in byId.values) {
      if (pending.contains(node.id)) continue;
      (result[node.parentId] ??= []).add(node);
    }
    for (final group in result.values) {
      group.sort((a, b) {
        final order = a.order.compareTo(b.order);
        return order == 0 ? a.id.compareTo(b.id) : order;
      });
    }
    return result;
  }

  List<KnowledgeNode> path(String nodeId) {
    final result = <KnowledgeNode>[];
    var node = byId[nodeId];
    while (node != null) {
      result.add(node);
      final parent = node.parentId;
      node = parent == null || pending.contains(node.id) ? null : byId[parent];
    }
    return result.reversed.toList();
  }

  String pathLabel(String nodeId, {bool includeNode = true}) => [
    paper.title,
    for (final node in path(nodeId))
      if (includeNode || node.id != nodeId) node.title,
  ].where((title) => title.isNotEmpty).join(' › ');

  bool isPendingBranch(String nodeId) {
    final ancestors = path(nodeId);
    return ancestors.isNotEmpty && pending.contains(ancestors.first.id);
  }

  List<String> branch(String id) {
    final result = <String>[];
    final stack = [id];
    while (stack.isNotEmpty) {
      final next = stack.removeLast();
      result.add(next);
      stack.addAll((children[next] ?? []).reversed.map((node) => node.id));
    }
    return result;
  }

  bool canMove(String id, String? target) {
    if (!byId.containsKey(id)) return false;
    var parent = target;
    final visited = <String>{};
    while (parent != null) {
      if (parent == id || !visited.add(parent)) return false;
      final node = byId[parent];
      if (node == null) return false;
      parent = node.parentId;
    }
    return true;
  }
}

class KnowledgeEdit {
  final AppState state;
  final PaperData paper;
  KnowledgeEdit(this.state, this.paper);

  Map<String, int> _next(Map<String, int> version) => {
    ...version,
    state.knowledgeActorId: (version[state.knowledgeActorId] ?? 0) + 1,
  };

  KnowledgeNode add({
    required String title,
    String content = '',
    String summary = '',
    String? parent,
    String placement = 'manual',
    String? after,
  }) {
    if (parent != null &&
        !paper.knowledgeNodes.any((node) => node.id == parent)) {
      throw StateError('目标分支已变化');
    }
    final node = KnowledgeNode(
      title: title,
      content: content,
      summary: summary,
      parentId: parent,
      placement: placement,
      order: _order(parent, placement: placement, after: after),
      textVersion: _next({}),
      moveVersion: _next({}),
    );
    paper.knowledgeNodes.add(node);
    return node;
  }

  void text(KnowledgeNode node, String title, String content, String summary) {
    if (node.title == title &&
        node.content == content &&
        node.summary == summary) {
      return;
    }
    node
      ..title = title
      ..content = content
      ..summary = summary
      ..textVersion = _next(node.textVersion);
  }

  void move(
    KnowledgeNode node,
    String? parent, {
    String placement = 'manual',
    String? after,
  }) {
    if (!KnowledgeTree(paper).canMove(node.id, parent)) {
      throw StateError('无法移动到该位置');
    }
    final rank = _order(
      parent,
      placement: placement,
      after: after,
      excluding: node.id,
    );
    node
      ..parentId = parent
      ..placement = placement
      ..order = rank
      ..moveVersion = _next(node.moveVersion);
  }

  int _order(
    String? parent, {
    required String placement,
    String? after,
    String? excluding,
  }) {
    final siblings =
        paper.knowledgeNodes
            .where(
              (node) =>
                  node.id != excluding &&
                  node.parentId == parent &&
                  (node.placement == 'pending') == (placement == 'pending'),
            )
            .toList()
          ..sort(
            (a, b) => a.order == b.order
                ? a.id.compareTo(b.id)
                : a.order.compareTo(b.order),
          );
    if (siblings.isEmpty) return 1024;
    final before = after == null
        ? siblings.length - 1
        : siblings.indexWhere((node) => node.id == after);
    if (before < 0) throw StateError('相邻节点已变化');
    if (before == siblings.length - 1) return siblings.last.order + 1024;
    var lower = siblings[before].order;
    var upper = siblings[before + 1].order;
    if (upper - lower <= 1) {
      for (var index = 0; index < siblings.length; index++) {
        final node = siblings[index];
        final rank = (index + 1) * 1024;
        if (node.order != rank) {
          node
            ..order = rank
            ..moveVersion = _next(node.moveVersion);
        }
      }
      lower = siblings[before].order;
      upper = siblings[before + 1].order;
    }
    return lower + ((upper - lower) ~/ 2);
  }

  void delete(KnowledgeNode node, {required bool descendants}) {
    final tree = KnowledgeTree(paper);
    final ids = descendants ? tree.branch(node.id).toSet() : {node.id};
    if (!descendants) {
      for (final child in tree.children[node.id] ?? <KnowledgeNode>[]) {
        final promoteTo = tree.pending.contains(node.id) ? null : node.parentId;
        move(
          child,
          promoteTo,
          placement: tree.pending.contains(node.id) ? 'pending' : 'manual',
        );
      }
    }
    _remove(ids);
  }

  void deletePaper() {
    _remove(paper.knowledgeNodes.map((node) => node.id).toSet());
    state.recordDeletedPaper(paper.id, knowledge: true);
    state.papers.removeWhere((candidate) => candidate.id == paper.id);
  }

  void _remove(Set<String> ids) {
    final conflicts = <String, List<KnowledgeConflict>>{};
    for (final conflict in paper.knowledgeConflicts) {
      (conflicts[conflict.nodeId] ??= []).add(conflict);
    }
    for (final removed in paper.knowledgeNodes.where(
      (candidate) => ids.contains(candidate.id),
    )) {
      final alternatives = conflicts[removed.id] ?? const [];
      var covered = joinKnowledgeVersions(
        removed.textVersion,
        removed.moveVersion,
      );
      for (final alternative in alternatives) {
        covered = joinKnowledgeVersions(
          covered,
          joinKnowledgeVersions(
            alternative.candidate.textVersion,
            alternative.candidate.moveVersion,
          ),
        );
      }
      state.syncTombstones.add(
        SyncTombstone(
          id: removed.id,
          type: 'knowledgeNode',
          parentPaperId: paper.id,
          deleteVersion: _next(covered),
        ),
      );
    }
    paper.knowledgeNodes.removeWhere((candidate) => ids.contains(candidate.id));
    paper.knowledgeConflicts.removeWhere(
      (conflict) => ids.contains(conflict.nodeId),
    );
  }

  void resolve(KnowledgeConflict selected) {
    final active = paper.knowledgeNodes.firstWhere(
      (node) => node.id == selected.nodeId,
    );
    final alternatives = paper.knowledgeConflicts.where(
      (conflict) =>
          conflict.nodeId == selected.nodeId && conflict.kind == selected.kind,
    );
    final candidate = selected.candidate;
    if (selected.kind == 'text') {
      active
        ..title = candidate.title
        ..content = candidate.content
        ..summary = candidate.summary
        ..textVersion = _next(
          alternatives.fold(
            active.textVersion,
            (version, conflict) =>
                joinKnowledgeVersions(version, conflict.candidate.textVersion),
          ),
        );
    } else {
      if (!KnowledgeTree(paper).canMove(active.id, candidate.parentId)) {
        throw StateError('原位置已不可用');
      }
      active
        ..parentId = candidate.parentId
        ..placement = candidate.placement
        ..order = candidate.order
        ..moveVersion = _next(
          alternatives.fold(
            active.moveVersion,
            (version, conflict) =>
                joinKnowledgeVersions(version, conflict.candidate.moveVersion),
          ),
        );
    }
    paper.knowledgeConflicts.removeWhere(
      (conflict) =>
          conflict.nodeId == selected.nodeId && conflict.kind == selected.kind,
    );
  }

  List<KnowledgeNode> recover(Iterable<KnowledgeNode> deleted) {
    final originals = <String, KnowledgeNode>{
      for (final node in deleted) node.id: node,
    };
    final recovered = {
      for (final node in originals.values)
        node.id: add(
          title: node.title,
          content: node.content,
          summary: node.summary,
          placement: 'pending',
        ),
    };
    for (final old in originals.values) {
      final node = recovered[old.id]!;
      final parent =
          recovered[old.parentId]?.id ??
          paper.knowledgeNodes
              .where((candidate) => candidate.id == old.parentId)
              .firstOrNull
              ?.id;
      if (parent != null && KnowledgeTree(paper).canMove(node.id, parent)) {
        move(node, parent);
      }
      node.extraFields = {...old.extraFields}..remove('id');
    }
    return recovered.values.toList();
  }

  bool undo(List<KnowledgeNode> before, List<KnowledgeNode> after) {
    final prior = {for (final node in before) node.id: node};
    final changed = {for (final node in after) node.id: node};
    final current = {for (final node in paper.knowledgeNodes) node.id: node};
    final restored = <KnowledgeNode>[];
    final removed = <KnowledgeNode>[];
    final text = <(KnowledgeNode, KnowledgeNode)>[];
    final placement = <(KnowledgeNode, KnowledgeNode)>[];
    for (final id in {...prior.keys, ...changed.keys}) {
      final old = prior[id];
      final expected = changed[id];
      final live = current[id];
      if (old == null) {
        if (live == null ||
            _textKey(live) != _textKey(expected!) ||
            _moveKey(live) != _moveKey(expected)) {
          return false;
        }
        removed.add(live);
      } else if (expected == null) {
        if (live != null) return false;
        restored.add(old);
      } else {
        if (_textKey(old) != _textKey(expected)) {
          if (live == null || _textKey(live) != _textKey(expected)) {
            return false;
          }
          text.add((live, old));
        }
        if (_moveKey(old) != _moveKey(expected)) {
          if (live == null || _moveKey(live) != _moveKey(expected)) {
            return false;
          }
          placement.add((live, old));
        }
      }
    }
    final recovery = recover(restored);
    final replacements = {
      for (var i = 0; i < restored.length; i++) restored[i].id: recovery[i].id,
    };
    for (final (node, old) in text) {
      this.text(node, old.title, old.content, old.summary);
    }
    for (final (node, old) in placement) {
      final parent = replacements[old.parentId] ?? old.parentId;
      if (!KnowledgeTree(paper).canMove(node.id, parent)) return false;
      node
        ..parentId = parent
        ..order = old.order
        ..placement = old.placement
        ..moveVersion = _next(node.moveVersion);
    }
    for (final node in removed) {
      delete(node, descendants: false);
    }
    return true;
  }
}

String _textKey(KnowledgeNode node) => SyncJson.canonical([
  node.title,
  node.content,
  node.summary,
  node.textVersion,
]);
String _moveKey(KnowledgeNode node) => SyncJson.canonical([
  node.parentId,
  node.order,
  node.placement,
  node.moveVersion,
]);
String knowledgeSnapshot(KnowledgeNode node) =>
    jsonEncode([_textKey(node), _moveKey(node)]);

class KnowledgeMatch {
  final KnowledgeNode node;
  final String path;
  final String snippet;
  final double score;
  final bool exact;
  final bool lexical;
  final bool semantic;
  const KnowledgeMatch(
    this.node,
    this.path,
    this.snippet,
    this.score, {
    this.exact = false,
    this.lexical = true,
    this.semantic = false,
  });
}

final _han = RegExp(r'\p{Script=Han}+', unicode: true);
final _technical = RegExp(r'[a-z0-9_]+(?:(?:[.-][a-z0-9_]+)+|\+\+|#)?');
final _completeTerm = RegExp(
  r'^[a-z][a-z0-9_]*(?:\+\+|#|(?:[ .-][a-z0-9_]+)+)?$',
);

Set<String> _tokens(String input) {
  final result = <String>{
    for (final match in _technical.allMatches(input)) match[0]!,
  };
  for (final match in _han.allMatches(input)) {
    final letters = match[0]!.runes.toList();
    for (var i = 0; i < letters.length - 1; i++) {
      result.add(String.fromCharCodes(letters.skip(i).take(2)));
    }
    if (letters.length == 1) result.add(match[0]!);
  }
  return result;
}

class KnowledgeSearchIndex {
  final KnowledgeTree tree;
  late final documents = {
    for (final node in tree.byId.values)
      node.id: (
        fields: [
          node.title,
          tree.pathLabel(node.id),
          node.content,
          node.summary,
        ].map(normalizeKnowledge).toList(),
        path: tree.pathLabel(node.id),
        display: knowledgeText(node),
      ),
  };
  late final tokens = {
    for (final entry in documents.entries)
      entry.key: entry.value.fields.map(_tokens).toList(),
  };
  KnowledgeSearchIndex(this.tree);

  List<KnowledgeMatch> search(String query, {String? exclude, int limit = 30}) {
    final needle = normalizeKnowledge(query);
    if (needle.isEmpty) return [];
    final queryTokens = _tokens(needle);
    final result = <KnowledgeMatch>[];
    for (final document in documents.entries) {
      final node = tree.byId[document.key]!;
      if (node.id == exclude ||
          (exclude != null && tree.isPendingBranch(node.id))) {
        continue;
      }
      final fields = document.value.fields;
      final exact = fields[0] == needle;
      var score = exact ? 1000.0 : 0.0;
      const weights = [24, 9, 4, 3];
      final tokenFields = tokens[node.id]!;
      for (var i = 0; i < fields.length; i++) {
        final field = fields[i];
        final hits = queryTokens
            .where(
              (token) =>
                  tokenFields[i].contains(token) ||
                  (token.runes.length == 1 &&
                      _han.hasMatch(token) &&
                      field.contains(token)),
            )
            .length;
        final phrase =
            field.contains(needle) &&
            !(_completeTerm.hasMatch(needle) &&
                queryTokens.length == 1 &&
                hits == 0);
        if (phrase) score += weights[i] * 2;
        if (hits > 0) score += weights[i] * hits / queryTokens.length;
      }
      if (score == 0) continue;
      final body = document.value.display;
      final location = body.toLowerCase().indexOf(needle);
      final start = math.max(0, location - 28);
      result.add(
        KnowledgeMatch(
          node,
          document.value.path,
          body.substring(start, math.min(start + 130, body.length)),
          score,
          exact: exact,
        ),
      );
    }
    result.sort(
      (a, b) => a.score == b.score
          ? a.node.id.compareTo(b.node.id)
          : b.score.compareTo(a.score),
    );
    return result.take(limit).toList();
  }

  KnowledgeNode? duplicate(String original) {
    final needle = normalizeKnowledge(original);
    return tree.byId.values
        .where(
          (node) =>
              node.content.isNotEmpty &&
              (documents[node.id]?.fields[2] ??
                      normalizeKnowledge(node.content)) ==
                  needle,
        )
        .firstOrNull;
  }

  KnowledgeNode? unambiguousParent(String original, {String? exclude}) {
    final normalized = normalizeKnowledge(original);
    final words = _tokens(normalized);
    final matches = <KnowledgeNode>[];
    for (final node in tree.byId.values) {
      if (node.id == exclude ||
          tree.isPendingBranch(node.id) ||
          tree.paper.knowledgeConflicts.any(
            (conflict) => conflict.nodeId == node.id,
          )) {
        continue;
      }
      final title = normalizeKnowledge(node.title);
      if (title.length < 3 ||
          const {
            'todo',
            'note',
            'java',
            'test',
            'api',
            '其他',
            '基础',
            '简介',
          }.contains(title)) {
        continue;
      }
      final isTerm = _completeTerm.hasMatch(title)
          ? (title.contains(RegExp(r'[ .-]'))
                ? normalized.contains(title)
                : words.contains(title))
          : _han.stringMatch(title) == title && normalized.contains(title);
      if (isTerm) matches.add(node);
    }
    return matches.length == 1 ? matches.single : null;
  }
}

List<KnowledgeMatch> fuseKnowledgeMatches(
  List<KnowledgeMatch> lexical,
  List<KnowledgeMatch> semantic,
) {
  final matches = <String, KnowledgeMatch>{};
  for (final (route, isLexical) in [
    (lexical.take(30), true),
    (semantic.take(30), false),
  ]) {
    var rank = 0;
    for (final match in route) {
      final previous = matches[match.node.id];
      matches[match.node.id] = KnowledgeMatch(
        match.node,
        match.path,
        previous?.snippet ?? match.snippet,
        (previous?.score ?? 0) + 1 / (61 + rank++),
        exact: match.exact || previous?.exact == true,
        lexical: isLexical || previous?.lexical == true,
        semantic: !isLexical || previous?.semantic == true,
      );
    }
  }
  return matches.values.toList()..sort((a, b) {
    if (a.exact != b.exact) return a.exact ? -1 : 1;
    return a.score == b.score
        ? a.node.id.compareTo(b.node.id)
        : b.score.compareTo(a.score);
  });
}
