import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderSliverList;

import 'knowledge_map.dart';
import 'knowledge_services.dart';
import 'knowledge_settings.dart';
import 'knowledge_tree.dart';
import 'models.dart';

typedef KnowledgeCommit =
    Future<void> Function(void Function(KnowledgeEdit edit));

class KnowledgePaperScreen extends StatefulWidget {
  final AppState state;
  final PaperData paper;
  final VoidCallback close;
  final VoidCallback rename;
  final VoidCallback delete;
  final KnowledgeCommit commit;

  const KnowledgePaperScreen({
    super.key,
    required this.state,
    required this.paper,
    required this.close,
    required this.rename,
    required this.delete,
    required this.commit,
  });

  @override
  State<KnowledgePaperScreen> createState() => _KnowledgePaperScreenState();
}

class _KnowledgePaperScreenState extends State<KnowledgePaperScreen>
    with WidgetsBindingObserver {
  final _input = TextEditingController();
  final _inputFocus = FocusNode();
  final _query = TextEditingController();
  final _scroll = ScrollController();
  final _searchScroll = ScrollController();
  final _transform = KnowledgeMapController();
  Set<String> _mapCollapsed = {};
  final _selectedRow = GlobalKey();
  final _treeSliver = GlobalKey();
  final _undo = <(List<KnowledgeNode>, List<KnowledgeNode>)>[];
  final _collapsed = <String>{};
  final _checked = <String>{};
  final _indexedKeys = <String, String>{};
  late KnowledgeTree _tree;
  late KnowledgeSearchIndex _searchIndex;
  String? _dataKey;
  String? _branch;
  String? _selected;
  String? _parentLock;
  String? _suggestionNode;
  String? _duplicate;
  String? _pendingSibling;
  String? _status;
  bool _rootLock = false;
  bool _pending = true;
  bool _map = false;
  bool _mapPositionSaved = false;
  bool _loading = true;
  bool _saving = false;
  bool _searching = false;
  bool _located = false;
  bool _onlyText = false;
  bool _selecting = false;
  bool _inForeground = true;
  bool _modelReady = false;
  bool _indexRunning = false;
  bool _indexRestart = false;
  String? _modelError;
  int _indexDone = 0;
  int _queryRevision = 0;
  int _indexRevision = 0;
  double? _treeOffset;
  double _resultOffset = 0;
  Set<String>? _preSearchCollapsed;
  String? _preSearchBranch;
  bool _preSearchPending = true;
  List<KnowledgeMatch> _matches = [];
  List<KnowledgeMatch> _placements = [];
  Timer? _debounce;
  Timer? _viewSave;
  KnowledgePreferences _settings = KnowledgePreferences();
  KnowledgeAi? _ai;
  bool _aiAutomatic = false;
  KnowledgeProposal? _proposal;
  VoidCallback? _retryAi;

  String get _viewKey => 'paper:${widget.paper.id}';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    KnowledgeDevice.changes.addListener(_preferencesChanged);
    _stateChanged();
    _scroll.addListener(_scheduleViewSave);
    unawaited(_restore());
  }

  @override
  void didUpdateWidget(KnowledgePaperScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_stateChanged()) {
      _scheduleIndex();
      if (_searching) _scheduleQuery(immediate: true);
    }
  }

  bool _stateChanged() {
    final key = widget.paper.knowledgeNodes
        .map((node) => '${node.id}:${knowledgeSnapshot(node)}')
        .join('|');
    final full = '${widget.paper.title}|$key';
    if (full == _dataKey) return false;
    _dataKey = full;
    _tree = KnowledgeTree(widget.paper);
    _searchIndex = KnowledgeSearchIndex(_tree);
    if (_selected != null && !_tree.byId.containsKey(_selected)) {
      _selected = null;
    }
    if (_branch != null && !_tree.byId.containsKey(_branch)) _branch = null;
    if (_parentLock != null && !_tree.byId.containsKey(_parentLock)) {
      _parentLock = null;
    }
    return true;
  }

  Future<void> _restore() async {
    try {
      final stored = await KnowledgeDevice.read(_viewKey);
      if (!mounted) return;
      final matrix = (stored['transform'] as List?)
          ?.cast<num>()
          .map((entry) => entry.toDouble())
          .toList();
      if (stored['fullMap'] == true &&
          matrix?.length == 16 &&
          matrix!.every((value) => value.isFinite) &&
          matrix[0] >= 0.5) {
        _transform.value = Matrix4.fromList(matrix);
        _mapPositionSaved = true;
      }
      _mapCollapsed = (stored['mapCollapsed'] as List? ?? [])
          .whereType<String>()
          .toSet();
      if (stored['treeFoldState'] == true ||
          (stored['collapsed'] as List?)?.isNotEmpty == true) {
        _collapsed.addAll(
          (stored['collapsed'] as List? ?? []).whereType<String>(),
        );
      } else {
        _collapsed.addAll(_tree.children.keys.whereType<String>());
      }
      _pending = stored['pending'] != false;
      _treeOffset = (stored['scroll'] as num?)?.toDouble();
      _branch = _tree.byId[stored['branch']]?.id;
      _selected = _tree.byId[stored['selected']]?.id;
      _map = stored['map'] == true;
      await _loadPreferences();
    } catch (_) {
      if (mounted) setState(() => _modelError = '暂时无法加载本地语义设置');
    } finally {
      if (mounted) {
        setState(() => _loading = false);
        _restoreTreeOffset();
      }
    }
  }

  void _preferencesChanged() => unawaited(_loadPreferences());

  Future<void> _loadPreferences() async {
    try {
      final prefs = await KnowledgeDevice.preferences();
      final installed = prefs.semantic && await KnowledgeDevice.installed();
      if (!mounted) return;
      if (!prefs.canRequest || (_aiAutomatic && prefs.behavior != 'auto')) {
        _ai?.cancel();
      }
      setState(() {
        _settings = prefs;
        _modelReady = installed;
        _modelError = null;
        if (!installed) {
          _indexDone = 0;
          _indexedKeys.clear();
        }
      });
      await KnowledgeDevice.enableModel(installed);
      if (mounted) _scheduleIndex();
    } catch (_) {
      if (mounted) setState(() => _modelError = '本地模型暂不可用，可重试或重新下载');
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      _inForeground = false;
      _indexRevision++;
      _writeView();
    } else if (state == AppLifecycleState.resumed) {
      _inForeground = true;
      _scheduleIndex();
    }
  }

  @override
  void dispose() {
    _writeView();
    _indexRevision++;
    _queryRevision++;
    unawaited(KnowledgeDevice.cancelQuery());
    WidgetsBinding.instance.removeObserver(this);
    KnowledgeDevice.changes.removeListener(_preferencesChanged);
    _ai?.cancel();
    _debounce?.cancel();
    _viewSave?.cancel();
    _input.dispose();
    _inputFocus.dispose();
    _query.dispose();
    _scroll.dispose();
    _searchScroll.dispose();
    _transform.dispose();
    super.dispose();
  }

  void _scheduleViewSave() {
    if (_loading) return;
    _viewSave?.cancel();
    _viewSave = Timer(const Duration(milliseconds: 350), _writeView);
  }

  void _writeView() {
    if (_loading) return;
    final offset = _scroll.hasClients ? _scroll.offset : _treeOffset ?? 0;
    final layout = <String, dynamic>{
      'map': _map,
      'fullMap': true,
      'pending': _pending,
      'treeFoldState': true,
      'mapCollapsed': _mapCollapsed.toList(),
      'collapsed': (_preSearchCollapsed ?? _collapsed).toList(),
      'branch': _located ? _preSearchBranch : _branch,
      'selected': _selected,
      'scroll': offset,
      if (_mapPositionSaved) 'transform': _transform.value.storage.toList(),
    };
    unawaited(
      KnowledgeDevice.write(_viewKey, layout).catchError((Object _) {}),
    );
  }

  void _restoreTreeOffset() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      _scroll.jumpTo(
        (_treeOffset ?? 0).clamp(0, _scroll.position.maxScrollExtent),
      );
    });
  }

  void _scheduleIndex() {
    _indexRevision++;
    if (!_modelReady || !_inForeground || !mounted) return;
    if (_indexRunning) {
      _indexRestart = true;
      return;
    }
    unawaited(_index(_indexRevision));
  }

  Future<void> _index(int revision) async {
    _indexRunning = true;
    final tree = _tree;
    final nodes = tree.byId.values.toList();
    try {
      final keys = tree.semanticKeys;
      await KnowledgeDevice.prepare(widget.paper.id, keys);
      _indexedKeys.removeWhere((id, _) => !tree.byId.containsKey(id));
      if (!mounted || revision != _indexRevision) return;
      final pending = <List<String>>[];
      for (final node in nodes) {
        final key = keys[node.id]!;
        if (_indexedKeys[node.id] != key) {
          pending.add([node.id, key, ...tree.semanticInputs[node.id]!]);
        }
      }
      var completed = nodes.length - pending.length;
      setState(() => _indexDone = completed);
      for (
        var start = 0;
        start < pending.length && revision == _indexRevision && _inForeground;
      ) {
        final batch = pending.sublist(
          start,
          math.min(start + 4, pending.length),
        );
        final count = await KnowledgeDevice.index(widget.paper.id, batch);
        if (!mounted || revision != _indexRevision) return;
        if (count == 0) {
          await Future<void>.delayed(const Duration(milliseconds: 80));
          continue;
        }
        for (final row in batch.take(count)) {
          _indexedKeys[row.first] = keys[row.first]!;
        }
        start += count;
        completed += count;
        setState(() => _indexDone = completed);
      }
      if (mounted && revision == _indexRevision && _searching && !_onlyText) {
        _scheduleQuery(immediate: true);
      }
    } catch (_) {
      if (mounted) setState(() => _modelError = '语义索引未完成，仍可文字搜索');
    } finally {
      _indexRunning = false;
      final restart = _indexRestart;
      _indexRestart = false;
      if (mounted && restart && _modelReady && _inForeground) {
        unawaited(_index(_indexRevision));
      }
    }
  }

  List<KnowledgeNode> _snapshot() => widget.paper.knowledgeNodes
      .map((node) => KnowledgeNode.fromJson(SyncJson.cloneMap(node.toJson())))
      .toList();

  void _remember(List<KnowledgeNode> before) {
    final previous = {for (final node in before) node.id: node};
    final beforeDelta = <KnowledgeNode>[];
    final afterDelta = <KnowledgeNode>[];
    for (final node in widget.paper.knowledgeNodes) {
      final old = previous.remove(node.id);
      if (old != null && knowledgeSnapshot(old) == knowledgeSnapshot(node)) {
        continue;
      }
      if (old != null) beforeDelta.add(old);
      afterDelta.add(KnowledgeNode.fromJson(SyncJson.cloneMap(node.toJson())));
    }
    beforeDelta.addAll(previous.values);
    if (beforeDelta.isEmpty && afterDelta.isEmpty) return;
    _undo.add((beforeDelta, afterDelta));
    if (_undo.length > 40) _undo.removeAt(0);
  }

  Future<bool> _commit(
    void Function(KnowledgeEdit edit) action, {
    bool track = true,
  }) async {
    if (_saving) return false;
    setState(() {
      _saving = true;
      _status = null;
    });
    final before = track ? _snapshot() : <KnowledgeNode>[];
    try {
      await widget.commit(action);
      if (!mounted) return false;
      if (track) _remember(before);
      if (_stateChanged()) {
        _scheduleIndex();
        if (_searching) _scheduleQuery(immediate: true);
      }
      return true;
    } catch (error) {
      if (mounted) {
        setState(
          () => _status = error is StateError
              ? error.message.toString()
              : '保存失败，内容已保留，请重试。',
        );
      }
      return false;
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _record() async {
    final content = _input.text;
    if (content.trim().isEmpty || _saving) return;
    final lock = _rootLock || _parentLock != null || _pendingSibling != null;
    final existing = _searchIndex.duplicate(content);
    final first = _tree.byId.isEmpty;
    final target = _parentLock;
    final sibling = _pendingSibling;
    final after = sibling ?? _after;
    late String id;
    final succeeded = await _commit((edit) {
      id = edit
          .add(
            title: knowledgeTitle(content),
            content: content,
            parent: target,
            placement: lock && sibling == null
                ? 'manual'
                : first
                ? 'auto'
                : 'pending',
            after: after,
          )
          .id;
    });
    if (!succeeded || !mounted) return;
    if (_input.text == content) _input.clear();
    setState(() {
      _parentLock = null;
      _rootLock = false;
      _pendingSibling = null;
      _after = null;
      _selected = id;
      _duplicate = existing?.id;
      _suggestionNode = null;
      _placements = [];
      if (first) _status = '已记录，可从节点菜单整理成分支';
    });
    if (existing != null) {
      setState(() => _status = '已有相同原文');
    }
    if (!lock &&
        !first &&
        existing == null &&
        _settings.behavior != 'manual' &&
        _settings.automaticPlacement) {
      final certain = _searchIndex.unambiguousParent(content, exclude: id);
      if (certain != null) {
        final moved = await _commit((edit) {
          final node = edit.paper.knowledgeNodes.firstWhere(
            (node) => node.id == id,
          );
          if (node.placement != 'pending') throw StateError('位置已变化');
          edit.move(node, certain.id, placement: 'auto');
        }, track: false);
        if (moved && mounted) {
          if (_undo.isNotEmpty) {
            final current = _tree.byId[id];
            final index = _undo.last.$2.indexWhere((node) => node.id == id);
            if (current != null && index >= 0) {
              _undo.last.$2[index] = KnowledgeNode.fromJson(
                SyncJson.cloneMap(current.toJson()),
              );
            }
          }
          _locate(id, fromSearch: false);
          setState(() => _status = '已放到 ${_tree.pathLabel(certain.id)}');
        }
      }
    }
    if (!mounted || _settings.behavior == 'manual') return;
    if (!lock && _tree.byId[id]?.placement == 'pending') {
      unawaited(_suggestLocations(id, content));
    }
    if (sibling == null &&
        _settings.canRequest &&
        _settings.behavior == 'auto' &&
        existing == null) {
      unawaited(_organize(KnowledgeAiMode.single, [id], automatic: true));
    }
  }

  Future<void> _suggestLocations(String id, String content) async {
    final tree = _tree;
    final literal = _searchIndex.search(content, exclude: id);
    void show(List<KnowledgeMatch> matches) {
      if (!mounted || _tree.byId[id]?.placement != 'pending') return;
      setState(() {
        _suggestionNode = matches.isEmpty ? null : id;
        _placements = matches.take(3).toList();
      });
    }

    show(literal);
    if (!_modelReady || _modelError != null) return;
    try {
      final semantic = await KnowledgeDevice.rank(tree, content, exclude: id);
      if (identical(tree, _tree)) show(fuseKnowledgeMatches(literal, semantic));
    } catch (_) {
      // Literal suggestions remain available.
    }
  }

  Future<void> _undoLast() async {
    if (_undo.isEmpty) return;
    final change = _undo.last;
    if (await _commit((edit) {
          if (!edit.undo(change.$1, change.$2)) {
            throw StateError('节点已有更新，无法直接撤销');
          }
        }, track: false) &&
        mounted) {
      setState(() {
        _undo.removeLast();
        _status = '已撤销';
      });
    }
  }

  void _openSearch() {
    if (!_located && _scroll.hasClients) _treeOffset = _scroll.offset;
    setState(() => _searching = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _searchScroll.hasClients) {
        _searchScroll.jumpTo(
          _resultOffset.clamp(0, _searchScroll.position.maxScrollExtent),
        );
      }
    });
    if (_matches.isEmpty) _scheduleQuery(immediate: true);
  }

  void _closeSearch() {
    _debounce?.cancel();
    _queryRevision++;
    unawaited(KnowledgeDevice.cancelQuery());
    setState(() {
      _searching = false;
      _located = false;
      if (_preSearchCollapsed != null) {
        _collapsed
          ..clear()
          ..addAll(_preSearchCollapsed!);
        _branch = _preSearchBranch;
        _pending = _preSearchPending;
        _preSearchCollapsed = null;
      }
    });
    _restoreTreeOffset();
  }

  void _scheduleQuery({bool immediate = false}) {
    final revision = ++_queryRevision;
    _debounce?.cancel();
    unawaited(KnowledgeDevice.cancelQuery());
    _debounce = Timer(Duration(milliseconds: immediate ? 0 : 200), () async {
      if (!mounted || revision != _queryRevision || !_searching) return;
      final query = _query.text.trim();
      final tree = _tree;
      final lexical = _searchIndex.search(query);
      setState(() => _matches = lexical);
      if (query.isEmpty || _onlyText || !_modelReady || _modelError != null) {
        return;
      }
      try {
        final semantic = await KnowledgeDevice.rank(tree, query);
        if (mounted && revision == _queryRevision && identical(tree, _tree)) {
          setState(() => _matches = fuseKnowledgeMatches(lexical, semantic));
        }
      } catch (_) {
        if (mounted && revision == _queryRevision) {
          setState(() => _modelError = '语义搜索失败，可重试');
        }
      }
    });
  }

  void _locate(String id, {required bool fromSearch}) {
    if (!_tree.byId.containsKey(id)) return;
    if (fromSearch && _searchScroll.hasClients) {
      _resultOffset = _searchScroll.offset;
    }
    setState(() {
      if (fromSearch) {
        if (_preSearchCollapsed == null) {
          _preSearchCollapsed = {..._collapsed};
          _preSearchBranch = _branch;
          _preSearchPending = _pending;
        }
        _searching = false;
        _located = true;
      }
      _branch = null;
      _selected = id;
      _pending = true;
      _collapsed.removeAll(_tree.path(id).map((node) => node.id));
      if (_map) _revealMapPath(id);
    });
    if (!_map) _revealTreeNode(id);
    _scheduleViewSave();
  }

  // Multiline rows have variable heights. Locate by the range actually laid
  // out by the sliver, then align the exact row once it is mounted.
  void _revealTreeNode(String id) {
    final index = _rows().indexWhere((row) => row.$1 == id);
    if (index < 0) return;
    var low = 0.0;
    var high = double.infinity;
    void seek(Duration _) {
      if (!mounted ||
          _map ||
          _searching ||
          _selected != id ||
          !_scroll.hasClients) {
        return;
      }
      final row = _selectedRow.currentContext;
      if (row != null) {
        Scrollable.ensureVisible(row, alignment: 0);
        return;
      }
      final sliver =
          _treeSliver.currentContext?.findRenderObject() as RenderSliverList?;
      if (sliver == null || sliver.firstChild == null) return;
      final before = index < sliver.indexOf(sliver.firstChild!);
      final position = _scroll.position;
      if (before) {
        high = position.pixels;
      } else {
        low = position.pixels;
      }
      final target = (low + math.min(high, position.maxScrollExtent)) / 2;
      if ((target - position.pixels).abs() < 0.5) return;
      _scroll.jumpTo(target);
      WidgetsBinding.instance.addPostFrameCallback(seek);
    }

    WidgetsBinding.instance.addPostFrameCallback(seek);
  }

  Future<void> _edit(KnowledgeNode node) async {
    final revision = knowledgeSnapshot(node);
    final original = knowledgeText(node);
    final result = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (context) => _KnowledgeNodeEditor(node: node),
    );
    if (result == null || result == original || !mounted) return;
    await _commit((edit) {
      final current = edit.paper.knowledgeNodes.firstWhere(
        (candidate) => candidate.id == node.id,
      );
      if (knowledgeSnapshot(current) != revision) {
        throw StateError('节点已更新，请重新打开编辑');
      }
      edit.text(current, knowledgeTitle(result), result, '');
    });
  }

  void _addAt(KnowledgeNode node, {required bool child}) {
    setState(() {
      final realPending =
          _tree.pending.contains(node.id) && node.placement == 'pending';
      _parentLock = child
          ? node.id
          : realPending
          ? null
          : node.parentId;
      _pendingSibling = !child && realPending ? node.id : null;
      _rootLock = !child && !realPending && node.parentId == null;
      _after = !child && !realPending ? node.id : null;
    });
    _inputFocus.requestFocus();
  }

  String? _after;

  bool _canMove(KnowledgeNode source, String? target) =>
      !_saving && _tree.canMove(source.id, target);

  Future<void> _move(
    KnowledgeNode source,
    String? target, {
    String? after,
  }) async {
    if (!_canMove(source, target)) return;
    if (await _commit((edit) {
          final live = edit.paper.knowledgeNodes.firstWhere(
            (node) => node.id == source.id,
          );
          edit.move(live, target, after: after);
        }) &&
        mounted) {
      setState(() {
        _suggestionNode = null;
        _placements = [];
      });
      _locate(source.id, fromSearch: false);
    }
  }

  Future<void> _chooseParent(KnowledgeNode node) async {
    final choices =
        _tree.byId.values.where((option) => _canMove(node, option.id)).toList()
          ..sort(
            (a, b) => _tree.pathLabel(a.id).compareTo(_tree.pathLabel(b.id)),
          );
    final target = await showModalBottomSheet<(String?, bool)>(
      context: context,
      builder: (context) => SafeArea(
        child: ListView.builder(
          itemCount: choices.length + 2,
          itemBuilder: (context, index) => switch (index) {
            0 => ListTile(
              leading: const Icon(Icons.home_outlined),
              title: const Text('纸片根目录'),
              onTap: () => Navigator.pop(context, (null, false)),
            ),
            1 => ListTile(
              leading: const Icon(Icons.inbox_outlined),
              title: const Text('待整理'),
              onTap: () => Navigator.pop(context, (null, true)),
            ),
            _ => ListTile(
              title: Text(_tree.pathLabel(choices[index - 2].id)),
              onTap: () =>
                  Navigator.pop(context, (choices[index - 2].id, false)),
            ),
          },
        ),
      ),
    );
    if (target == null || !mounted) return;
    if (!target.$2) {
      await _move(node, target.$1);
    } else {
      await _commit(
        (edit) => edit.move(
          edit.paper.knowledgeNodes.firstWhere(
            (candidate) => candidate.id == node.id,
          ),
          null,
          placement: 'pending',
        ),
      );
    }
  }

  Future<void> _delete(KnowledgeNode node) async {
    final count = _tree.branch(node.id).length;
    final removeBranch = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('删除「${node.title}」'),
        content: Text(
          count == 1 ? '删除这个节点？' : '删除分支会移除 $count 个节点。只删本节点会保留直接子节点及其分支。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          if (count > 1)
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('只删本节点'),
            ),
          FilledButton(
            onPressed: () => Navigator.pop(context, count > 1),
            child: Text(count == 1 ? '删除' : '删除分支'),
          ),
        ],
      ),
    );
    if (removeBranch == null || !mounted) return;
    await _commit((edit) {
      final current = edit.paper.knowledgeNodes.firstWhere(
        (candidate) => candidate.id == node.id,
      );
      if (KnowledgeTree(edit.paper).branch(node.id).length != count) {
        throw StateError('分支已变化，请重新确认');
      }
      edit.delete(current, descendants: removeBranch);
    });
  }

  Future<void> _resolve(KnowledgeNode node) async {
    final alternatives = widget.paper.knowledgeConflicts
        .where((conflict) => conflict.nodeId == node.id)
        .toList();
    if (alternatives.isEmpty) return;
    final choice = await showModalBottomSheet<KnowledgeConflict>(
      context: context,
      builder: (context) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const ListTile(title: Text('选择要保留的版本')),
            for (final kind
                in alternatives.map((conflict) => conflict.kind).toSet()) ...[
              ListTile(
                title: Text(kind == 'text' ? '保留当前文本' : '保留当前位置'),
                subtitle: Text(
                  kind == 'text' ? node.content : _tree.pathLabel(node.id),
                ),
                onTap: () => Navigator.pop(
                  context,
                  KnowledgeConflict(
                    nodeId: node.id,
                    kind: kind,
                    candidate: node,
                  ),
                ),
              ),
              for (final conflict in alternatives.where(
                (item) => item.kind == kind,
              ))
                ListTile(
                  title: Text(
                    kind == 'text' ? conflict.candidate.title : '另一位置',
                  ),
                  subtitle: Text(
                    kind == 'text'
                        ? conflict.candidate.content
                        : (conflict.candidate.parentId == null
                              ? '纸片根目录'
                              : _tree.pathLabel(conflict.candidate.parentId!)),
                  ),
                  onTap: () => Navigator.pop(context, conflict),
                ),
            ],
          ],
        ),
      ),
    );
    if (choice == null || !mounted) return;
    await _commit((edit) {
      final relevant = edit.paper.knowledgeConflicts
          .where(
            (entry) => entry.nodeId == node.id && entry.kind == choice.kind,
          )
          .toList();
      final expected = alternatives
          .where((entry) => entry.kind == choice.kind)
          .map((entry) => SyncJson.canonical(entry.toJson()))
          .toSet();
      if (relevant.length != expected.length ||
          !relevant.every(
            (entry) => expected.contains(SyncJson.canonical(entry.toJson())),
          )) {
        throw StateError('冲突已变化，请重新选择');
      }
      edit.resolve(choice);
    });
  }

  Future<void> _recover() async {
    final tombstones = widget.state.syncTombstones
        .where(
          (item) =>
              item.parentPaperId == widget.paper.id &&
              item.recoveryNodes.isNotEmpty,
        )
        .toList();
    final selection = await showModalBottomSheet<SyncTombstone>(
      context: context,
      builder: (context) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const ListTile(title: Text('可恢复的并发编辑')),
            for (final tombstone in tombstones)
              ListTile(
                title: Text(tombstone.recoveryNodes.first.title),
                subtitle: Text(
                  tombstone.recoveryNodes.first.content,
                  maxLines: 4,
                  overflow: TextOverflow.ellipsis,
                ),
                onTap: () => Navigator.pop(context, tombstone),
              ),
          ],
        ),
      ),
    );
    if (!mounted || selection == null) return;
    await _commit((edit) => edit.recover(selection.recoveryNodes));
  }

  Future<void> _pickOrganization({String? initialId}) async {
    if (_ai != null || _tree.byId.isEmpty) return;
    if (!_settings.canRequest) {
      setState(() => _status = '请先在知识纸片设置中测试并启用 AI 整理');
      return;
    }
    final tree = _tree;
    var selected = initialId;
    var request = '';
    final expanded = {
      if (initialId != null) ...tree.path(initialId).map((node) => node.id),
    };
    final pendingRoots = tree.byId.values
        .where((node) => tree.pending.contains(node.id))
        .toList();
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) {
          final rows = <(KnowledgeNode, int)>[];
          final stack = [
            ...pendingRoots.reversed.map((node) => (node, 0)),
            ...(tree.children[null] ?? []).reversed.map((node) => (node, 0)),
          ];
          while (stack.isNotEmpty) {
            final row = stack.removeLast();
            rows.add(row);
            if (expanded.contains(row.$1.id)) {
              stack.addAll(
                (tree.children[row.$1.id] ?? []).reversed.map(
                  (node) => (node, row.$2 + 1),
                ),
              );
            }
          }
          return AlertDialog(
            title: const Text('选择整理范围'),
            content: SizedBox(
              width: 480,
              height: MediaQuery.sizeOf(context).height * .48,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: ListView.builder(
                      keyboardDismissBehavior:
                          ScrollViewKeyboardDismissBehavior.onDrag,
                      itemCount: rows.length + 2,
                      itemBuilder: (context, index) {
                        if (index == 0) {
                          return const Text('选中分支会整理其下所有层级的子节点。选中末级节点只整理该节点。');
                        }
                        if (index == 1) {
                          return ListTile(
                            selected: selected == null,
                            leading: const Icon(Icons.article_outlined),
                            title: const Text('整张纸片'),
                            onTap: () => update(() => selected = null),
                          );
                        }
                        final (node, depth) = rows[index - 2];
                        final hasChildren =
                            tree.children[node.id]?.isNotEmpty ?? false;
                        return ListTile(
                          dense: true,
                          selected: selected == node.id,
                          contentPadding: EdgeInsets.only(
                            left: 12.0 * math.min(depth, 6),
                            right: 6,
                          ),
                          leading: hasChildren
                              ? IconButton(
                                  tooltip: expanded.contains(node.id)
                                      ? '收起'
                                      : '展开',
                                  icon: Icon(
                                    expanded.contains(node.id)
                                        ? Icons.expand_more
                                        : Icons.chevron_right,
                                  ),
                                  onPressed: () => update(() {
                                    if (!expanded.add(node.id)) {
                                      expanded.removeAll(tree.branch(node.id));
                                    }
                                  }),
                                )
                              : const SizedBox(
                                  width: 48,
                                  child: Icon(Icons.notes, size: 18),
                                ),
                          title: Text(
                            node.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: selected == node.id
                              ? const Icon(Icons.check)
                              : null,
                          onTap: () => update(() {
                            if (hasChildren &&
                                !expanded.add(node.id) &&
                                selected == node.id) {
                              expanded.removeAll(tree.branch(node.id));
                            }
                            selected = node.id;
                          }),
                        );
                      },
                    ),
                  ),
                  TextField(
                    onChanged: (value) => request = value.trim(),
                    maxLines: 2,
                    textInputAction: TextInputAction.done,
                    decoration: const InputDecoration(
                      labelText: '整理要求（可选）',
                      hintText: '例如，将网络技术整合为一个大节点',
                      hintMaxLines: 2,
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('继续'),
              ),
            ],
          );
        },
      ),
    );
    if (!mounted || accepted != true) return;
    if (!identical(tree, _tree)) {
      setState(() => _status = '纸片已变化，请重新选择整理范围');
      return;
    }
    final id = selected;
    if (id == null) {
      await _organize(
        KnowledgeAiMode.branch,
        tree.byId.keys.toList(),
        request: request,
      );
    } else {
      await _organizeNode(id, request: request);
    }
  }

  Future<void> _organizeNode(String id, {String request = ''}) async {
    if (!_tree.byId.containsKey(id)) return;
    final branch = _tree.branch(id);
    if (branch.length == 1) {
      await _organize(KnowledgeAiMode.single, branch, request: request);
    } else {
      await _organize(
        KnowledgeAiMode.branch,
        branch.skip(1).toList(),
        branchId: id,
        request: request,
      );
    }
  }

  Future<void> _organize(
    KnowledgeAiMode mode,
    List<String> ids, {
    bool automatic = false,
    String request = '',
    String? branchId,
  }) async {
    if (!_settings.canRequest) {
      if (mounted) setState(() => _status = '请先在知识纸片设置中测试并启用 AI 整理');
      return;
    }
    if (_ai != null || ids.isEmpty) return;
    final tree = _tree;
    final scope = branchId == null
        ? null
        : KnowledgeAiCandidate(
            'root',
            KnowledgeNode.fromJson(
              SyncJson.cloneMap(tree.byId[branchId]!.toJson()),
            ),
            tree.pathLabel(branchId),
          );
    final nodes = ids
        .map((id) => _tree.byId[id])
        .nonNulls
        .map((node) => KnowledgeNode.fromJson(SyncJson.cloneMap(node.toJson())))
        .toList();
    if (nodes.length != ids.length ||
        nodes.length > KnowledgeAi.maxSources ||
        nodes.any(
          (node) => KnowledgeAi.sourceLength(node) > KnowledgeAi.maxBatchChars,
        )) {
      setState(() => _status = '内容超出整理范围，请缩小范围');
      return;
    }
    if (!automatic) {
      final accepted = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(mode.label),
          content: SingleChildScrollView(
            child: Text(
              '将向所选服务发送这 ${nodes.length} 条原文'
              '${scope == null ? '和相关候选摘录' : '及其目录关系'}。\n\n'
              '${request.isEmpty ? '' : '整理要求：$request\n\n'}'
              '${nodes.take(12).map((node) => _tree.pathLabel(node.id)).join('\n')}'
              '${nodes.length > 12 ? '\n其余 ${nodes.length - 12} 条' : ''}',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('生成建议'),
            ),
          ],
        ),
      );
      if (!mounted || accepted != true) return;
    }
    KnowledgePreferences current;
    try {
      current = await KnowledgeDevice.preferences();
    } catch (_) {
      if (mounted) setState(() => _status = '无法读取 AI 整理设置，请重试');
      return;
    }
    if (!mounted ||
        _ai != null ||
        !current.canRequest ||
        (automatic && current.behavior != 'auto')) {
      return;
    }
    if (!identical(tree, _tree)) {
      setState(() => _status = '纸片已变化，请重新选择整理范围');
      return;
    }
    final client = KnowledgeAi();
    setState(() {
      _ai = client;
      _aiAutomatic = automatic;
      _status = null;
      _retryAi = branchId == null
          ? () => _organize(mode, ids, request: request)
          : () => _organizeNode(branchId, request: request);
    });
    var showPreview = false;
    try {
      final options = <String, KnowledgeMatch>{};
      for (final node in scope == null ? nodes : const <KnowledgeNode>[]) {
        final input = node.content.isNotEmpty ? node.content : node.title;
        final lexical = _searchIndex.search(input, exclude: node.id);
        final semantic = _modelReady && _modelError == null
            ? await KnowledgeDevice.rank(
                tree,
                input,
                exclude: node.id,
              ).catchError((Object _) => <KnowledgeMatch>[])
            : <KnowledgeMatch>[];
        for (final suggestion in fuseKnowledgeMatches(lexical, semantic)) {
          final candidate = suggestion.node;
          if (!ids.contains(candidate.id) &&
              ids.every((id) => tree.canMove(id, candidate.id))) {
            if (!options.containsKey(candidate.id) ||
                options[candidate.id]!.score < suggestion.score) {
              options[candidate.id] = suggestion;
            }
          }
        }
        if (options.length >= 8) break;
      }
      final ranked = options.values.toList()
        ..sort((a, b) => b.score.compareTo(a.score));
      final key = await KnowledgeDevice.readKey(current);
      final proposal = await client.suggest(
        current,
        key,
        mode,
        nodes,
        ranked,
        scope: scope,
        request: request,
        branchIds: tree.children.keys.nonNulls.toSet(),
      );
      if (!mounted || _ai != client) return;
      if (!proposal.appliesTo(_tree)) throw StateError('来源或候选已变化，请重新分析');
      setState(() {
        _proposal = proposal.suggestions.isEmpty ? null : proposal;
        if (_proposal != null) {
          _suggestionNode = null;
          _placements = [];
        }
        if (_proposal == null) _status = '当前范围没有需要调整的知识点';
        _retryAi = null;
      });
      showPreview = !automatic && proposal.suggestions.isNotEmpty;
    } catch (error) {
      if (mounted && _ai == client) {
        setState(
          () => _status = error is FormatException
              ? error.message
              : error is StateError
              ? error.message.toString()
              : '整理失败，原文已保留，可以重试',
        );
      }
    } finally {
      client.cancel();
      if (mounted && _ai == client) setState(() => _ai = null);
    }
    if (mounted && showPreview) await _preview();
  }

  Future<void> _preview() async {
    final proposal = _proposal;
    if (proposal == null) return;
    final checked = proposal.suggestions.toSet();
    final root = _PreviewBranch();
    for (final suggestion in checked) {
      final source = suggestion.sources.first.node;
      final preserve = proposal.keepsParent(suggestion);
      final parent = preserve
          ? source.parentId
          : suggestion.parent?.node.id ?? proposal.scope?.node.id;
      var branch = root;
      for (final name in [
        if (parent != null) ..._tree.path(parent).map((n) => n.title),
        if (proposal.usesPath(suggestion)) ...suggestion.newPath,
      ]) {
        branch = branch.children.putIfAbsent(name, _PreviewBranch.new);
      }
      branch.items.add(suggestion);
    }
    final rows = root.rows(0).toList();
    final confirm = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (context) => StatefulBuilder(
          builder: (context, update) => Scaffold(
            appBar: AppBar(
              title: Text('${proposal.mode.label}预览'),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text('丢弃'),
                ),
              ],
            ),
            body: ListView.builder(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
              itemCount: rows.length,
              itemBuilder: (context, index) {
                final (depth, title, suggestion) = rows[index];
                final indent = 12.0 * math.min(depth, 6);
                if (suggestion == null) {
                  return Padding(
                    padding: EdgeInsets.fromLTRB(indent + 12, 14, 8, 4),
                    child: Row(
                      children: [
                        const Icon(Icons.expand_more, size: 18),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            title,
                            style: Theme.of(context).textTheme.titleSmall,
                          ),
                        ),
                      ],
                    ),
                  );
                }
                return CheckboxListTile(
                  contentPadding: EdgeInsets.only(left: indent),
                  controlAffinity: ListTileControlAffinity.leading,
                  dense: true,
                  title: Text(title),
                  subtitle: suggestion.summary.isEmpty
                      ? null
                      : Text(suggestion.summary),
                  value: checked.contains(suggestion),
                  onChanged: (value) => update(() {
                    if (value == true) {
                      checked.add(suggestion);
                    } else {
                      checked.remove(suggestion);
                    }
                  }),
                );
              },
            ),
            bottomNavigationBar: SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '已选 ${checked.length} / ${proposal.suggestions.length} 项',
                      ),
                    ),
                    FilledButton(
                      onPressed: checked.isEmpty
                          ? null
                          : () => Navigator.pop(context, true),
                      child: const Text('应用所选'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    if (!mounted || confirm == null || !identical(proposal, _proposal)) return;
    if (!confirm ||
        await _commit((edit) => proposal.apply(edit, selected: checked))) {
      if (mounted && identical(proposal, _proposal)) {
        setState(() {
          _proposal = null;
          _checked.clear();
          _selecting = false;
        });
      }
    }
  }

  List<(String?, int)> _rows() {
    final rows = <(String?, int)>[];
    final stack = <(String?, int)>[];
    final visited = <String>{};
    void append(List<KnowledgeNode> items, int depth) {
      stack.addAll(items.reversed.map((node) => (node.id, depth)));
    }

    if (_branch != null) {
      stack.add((_branch!, 0));
    } else {
      if (_pending) {
        final pending = _tree.pending.map((id) => _tree.byId[id]!).toList()
          ..sort(
            (a, b) => a.order == b.order
                ? a.id.compareTo(b.id)
                : a.order.compareTo(b.order),
          );
        append(pending, 0);
      }
      if (_tree.pending.isNotEmpty) stack.add((null, 0));
      append(_tree.children[null] ?? [], 0);
    }
    while (stack.isNotEmpty) {
      final row = stack.removeLast();
      final id = row.$1;
      if (id != null && !visited.add(id)) continue;
      rows.add(row);
      if (id != null && !_collapsed.contains(id)) {
        append(_tree.children[id] ?? [], row.$2 + 1);
      }
    }
    return rows;
  }

  void _revealMapPath(String id) {
    final path = _tree.path(id);
    _mapCollapsed = {
      for (final item in _mapCollapsed)
        if (_tree.byId.containsKey(item) &&
            !path.any((n) => n.id == item && n.id != id))
          item,
    };
  }

  void _collapseBranches(Set<String> collapsed, Iterable<String> roots) {
    for (final root in roots) {
      collapsed.addAll(_tree.branch(root).where(_tree.children.containsKey));
    }
  }

  void _toggleMap(String id) {
    setState(() {
      _mapCollapsed = {..._mapCollapsed};
      if (!_mapCollapsed.add(id)) {
        _mapCollapsed.remove(id);
      } else {
        if (_tree.byId.containsKey(id)) {
          _collapseBranches(_mapCollapsed, [id]);
        } else if (id.startsWith('\u0001')) {
          _collapseBranches(_mapCollapsed, [
            ...(_tree.children[null] ?? []).map((node) => node.id),
            ..._tree.pending,
          ]);
          if (_tree.pending.isNotEmpty) {
            _mapCollapsed.add(knowledgeMapVirtualId(_tree, '\u0002'));
          }
        } else {
          _collapseBranches(_mapCollapsed, _tree.pending);
        }
        final selected = _selected;
        if (selected == null) return;
        final path = _tree.path(selected);
        if (path.any((n) => n.id == id)) {
          _selected = id;
        } else if (!_tree.byId.containsKey(id) &&
            (id.startsWith('\u0001') ||
                path.any((node) => _tree.pending.contains(node.id)))) {
          _selected = null;
        }
      }
    });
    _scheduleViewSave();
  }

  void _foldTree(bool collapse) {
    final scope = _branch == null ? _tree.byId.keys : _tree.branch(_branch!);
    setState(() {
      if (collapse) {
        _collapsed.addAll(scope.where(_tree.children.containsKey));
        if (_branch == null) _pending = false;
        _selected = _branch;
      } else {
        _collapsed.removeAll(scope);
        if (_branch == null) _pending = true;
      }
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
    _scheduleViewSave();
  }

  Widget _treeView() {
    final rows = _rows();
    if (rows.isEmpty) return const Center(child: Text('记录第一个知识点'));
    return Column(
      children: [
        if (_tree.children.keys.any((id) => id != null) ||
            _tree.pending.isNotEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton.icon(
                  onPressed: () => _foldTree(false),
                  icon: const Icon(Icons.unfold_more_rounded, size: 18),
                  label: const Text('全部展开'),
                ),
                TextButton.icon(
                  onPressed: () => _foldTree(true),
                  icon: const Icon(Icons.unfold_less_rounded, size: 18),
                  label: const Text('全部收起'),
                ),
              ],
            ),
          ),
        Expanded(
          child: CustomScrollView(
            controller: _scroll,
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            slivers: [
              SliverList.builder(
                key: _treeSliver,
                itemCount: rows.length,
                itemBuilder: (context, index) {
                  final (id, depth) = rows[index];
                  if (id == null) {
                    return ListTile(
                      leading: Icon(
                        _pending ? Icons.expand_more : Icons.chevron_right,
                      ),
                      title: Text('待整理 ${_tree.pending.length}'),
                      trailing: TextButton(
                        onPressed: () => _organize(
                          KnowledgeAiMode.branch,
                          {
                            for (final id in _tree.pending) ..._tree.branch(id),
                          }.toList(),
                        ),
                        child: const Text('整理'),
                      ),
                      onTap: () {
                        setState(() {
                          _pending = !_pending;
                          if (!_pending) {
                            _collapseBranches(_collapsed, _tree.pending);
                          }
                        });
                        _scheduleViewSave();
                      },
                    );
                  }
                  return _treeRow(id, depth);
                },
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _treeRow(String id, int depth) {
    final node = _tree.byId[id]!;
    final selected = _selected == id;
    final branch = _tree.children[id]?.isNotEmpty ?? false;
    final level = math.min(5, depth);
    return DragTarget<KnowledgeNode>(
      onWillAcceptWithDetails: (details) => _canMove(details.data, id),
      onAcceptWithDetails: (details) => unawaited(_move(details.data, id)),
      builder: (context, hovering, _) {
        final color = Theme.of(context).colorScheme;
        return Column(
          key: selected ? _selectedRow : ValueKey(id),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(10, depth == 0 ? 6 : 0, 10, 0),
              child: Stack(
                children: [
                  for (int i = 0; i < level; i++)
                    Positioned(
                      top: 0,
                      bottom: 0,
                      left: 23 + i * 14.0,
                      child: ColoredBox(
                        color: color.outlineVariant.withValues(alpha: .65),
                        child: const SizedBox(width: 1),
                      ),
                    ),
                  Padding(
                    padding: EdgeInsets.only(left: level * 14.0),
                    child: Material(
                      borderRadius: BorderRadius.circular(12),
                      color: selected || hovering.isNotEmpty
                          ? color.primaryContainer
                          : depth == 0
                          ? color.surfaceContainerLow
                          : Colors.transparent,
                      child: _treeContent(node, depth, selected, branch, color),
                    ),
                  ),
                ],
              ),
            ),
            if (selected && !_selecting) _conflictAction(node),
          ],
        );
      },
    );
  }

  Widget _treeContent(
    KnowledgeNode node,
    int depth,
    bool selected,
    bool branch,
    ColorScheme color,
  ) {
    final id = node.id;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_selecting)
          Checkbox(
            value: _checked.contains(id),
            onChanged: (checked) => setState(() {
              if (checked == true) {
                _checked.add(id);
              } else {
                _checked.remove(id);
              }
            }),
          )
        else if (branch)
          IconButton(
            color: color.primary,
            tooltip: _collapsed.contains(id) ? '展开分支' : '折叠分支',
            onPressed: () => _selectTreeNode(id, true, arrow: true),
            icon: Icon(
              _collapsed.contains(id) ? Icons.chevron_right : Icons.expand_more,
            ),
          )
        else
          SizedBox(
            width: 48,
            height: 48,
            child: Icon(Icons.circle, size: 5, color: color.outline),
          ),
        Expanded(
          child: LongPressDraggable<KnowledgeNode>(
            data: node,
            feedback: Material(
              elevation: 4,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: SizedBox(
                  width: 200,
                  child: Text(
                    knowledgeText(node),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ),
            child: InkWell(
              onTap: () {
                if (_selecting) {
                  setState(() {
                    if (!_checked.add(id)) {
                      _checked.remove(id);
                    }
                  });
                } else {
                  _selectTreeNode(id, branch);
                }
              },
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Text(
                      knowledgeText(node),
                      style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                        height: 1.55,
                        fontSize: depth == 0 ? 16 : 15,
                        fontWeight: branch
                            ? FontWeight.w600
                            : FontWeight.normal,
                        color: selected
                            ? color.onPrimaryContainer
                            : color.onSurface,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        if (!_selecting) _nodeMenu(node),
      ],
    );
  }

  Widget _conflictAction(KnowledgeNode node) {
    if (!widget.paper.knowledgeConflicts.any(
      (item) => item.nodeId == node.id,
    )) {
      return const SizedBox.shrink();
    }
    return TextButton.icon(
      onPressed: () => _resolve(node),
      icon: const Icon(Icons.warning_amber_rounded),
      label: const Text('查看并发版本'),
    );
  }

  Widget _nodeMenu(KnowledgeNode node) => PopupMenuButton<String>(
    tooltip: '节点操作',
    onSelected: (action) {
      switch (action) {
        case 'child':
          _addAt(node, child: true);
        case 'sibling':
          _addAt(node, child: false);
        case 'edit':
          unawaited(_edit(node));
        case 'move':
          unawaited(_chooseParent(node));
        case 'delete':
          unawaited(_delete(node));
        case 'focus':
          setState(() {
            _branch = node.id;
            _collapsed.remove(node.id);
          });
          _scheduleViewSave();
        case 'organize':
          unawaited(_pickOrganization(initialId: node.id));
        case 'split':
          unawaited(_organize(KnowledgeAiMode.split, [node.id]));
        case 'select':
          setState(() {
            _selecting = true;
            _checked.add(node.id);
            _map = false;
          });
        case 'suggest':
          unawaited(_suggestLocations(node.id, node.content));
      }
    },
    itemBuilder: (_) => [
      const PopupMenuItem(value: 'sibling', child: Text('添加同级节点')),
      const PopupMenuItem(value: 'child', child: Text('添加子节点')),
      const PopupMenuItem(value: 'edit', child: Text('编辑')),
      const PopupMenuItem(value: 'move', child: Text('移动')),
      const PopupMenuItem(value: 'focus', child: Text('聚焦此分支')),
      if (node.placement == 'pending')
        const PopupMenuItem(value: 'suggest', child: Text('查找放置位置')),
      const PopupMenuItem(value: 'organize', child: Text('AI 整理')),
      const PopupMenuItem(value: 'split', child: Text('预览拆分')),
      const PopupMenuItem(value: 'select', child: Text('多选节点')),
      const PopupMenuItem(value: 'delete', child: Text('删除')),
    ],
  );

  void _selectTreeNode(String id, bool branch, {bool arrow = false}) {
    setState(() {
      if (branch) {
        if (!_collapsed.remove(id) && (arrow || _selected == id)) {
          _collapseBranches(_collapsed, [id]);
        }
        _selected = id;
      } else {
        _selected = _selected == id ? null : id;
      }
    });
    _scheduleViewSave();
  }

  Widget _searchView() => Column(
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
        child: TextField(
          controller: _query,
          autofocus: !_located,
          textInputAction: TextInputAction.search,
          onChanged: (_) {
            _resultOffset = 0;
            _scheduleQuery();
          },
          onSubmitted: (_) => _scheduleQuery(immediate: true),
          decoration: const InputDecoration(
            prefixIcon: Icon(Icons.search),
            hintText: '搜索当前知识纸片',
          ),
        ),
      ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Row(
          children: [
            FilterChip(
              label: const Text('仅文字'),
              selected: _onlyText,
              onSelected: (value) {
                setState(() => _onlyText = value);
                _scheduleQuery(immediate: true);
              },
            ),
            if (_modelReady && !_onlyText && _indexDone < _tree.byId.length)
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: Text('正在建立语义索引 $_indexDone / ${_tree.byId.length}'),
                ),
              ),
            if (_modelError != null)
              Expanded(
                child: TextButton(
                  onPressed: _loadPreferences,
                  child: const Text('重试语义搜索'),
                ),
              ),
          ],
        ),
      ),
      Expanded(
        child: _matches.isEmpty
            ? Center(
                child: _query.text.trim().isEmpty
                    ? const Text('输入标题、原文或路径')
                    : Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Text('没有匹配的知识点'),
                          TextButton(
                            onPressed: () {
                              _input.text = _query.text;
                              _closeSearch();
                              _inputFocus.requestFocus();
                            },
                            child: const Text('记录搜索内容'),
                          ),
                        ],
                      ),
              )
            : ListView.builder(
                controller: _searchScroll,
                itemCount: _matches.length,
                itemBuilder: (context, index) {
                  final match = _matches[index];
                  final path = _tree.pathLabel(
                    match.node.id,
                    includeNode: false,
                  );
                  final snippet = match.snippet.trim();
                  // Semantic retrieval may have matched only the indexed path.
                  final excerpt =
                      snippet.isEmpty ||
                          (!match.lexical && match.path.contains(snippet))
                      ? knowledgeText(
                          match.node,
                        ).characters.take(130).toString()
                      : snippet;
                  return ListTile(
                    key: ValueKey(match.node.id),
                    selected: _selected == match.node.id,
                    title: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (path.isNotEmpty)
                          Text(
                            path,
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        Text(excerpt.isEmpty ? match.node.title : excerpt),
                      ],
                    ),
                    onTap: () => _locate(match.node.id, fromSearch: true),
                  );
                },
              ),
      ),
    ],
  );

  Widget _composer() => SafeArea(
    top: false,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 7, 10, 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_parentLock != null || _rootLock || _pendingSibling != null)
            Row(
              children: [
                Expanded(
                  child: Text(
                    _parentLock == null
                        ? (_pendingSibling != null ? '添加到待整理' : '添加到纸片根目录')
                        : '添加到 ${_tree.pathLabel(_parentLock!)}',
                  ),
                ),
                IconButton(
                  tooltip: '取消指定位置',
                  icon: const Icon(Icons.close),
                  onPressed: () {
                    setState(() {
                      _parentLock = null;
                      _rootLock = false;
                      _pendingSibling = null;
                      _after = null;
                    });
                  },
                ),
              ],
            ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: TextField(
                  controller: _input,
                  focusNode: _inputFocus,
                  minLines: 1,
                  maxLines: 4,
                  maxLength: 200000,
                  decoration: const InputDecoration(
                    hintText: '记录一个知识点…',
                    counterText: '',
                  ),
                ),
              ),
              IconButton.filled(
                tooltip: '发送',
                onPressed: _saving ? null : _record,
                icon: _saving
                    ? const SizedBox.square(
                        dimension: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.send_rounded),
              ),
            ],
          ),
        ],
      ),
    ),
  );

  Widget _messages() {
    return Material(
      type: MaterialType.transparency,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 140),
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (_status != null)
                Row(
                  children: [
                    Expanded(child: Text(_status!)),
                    if (_duplicate case final id?)
                      TextButton(
                        onPressed: () => _locate(id, fromSearch: false),
                        child: const Text('查看已有记录'),
                      ),
                    if (_retryAi case final retry? when _ai == null)
                      TextButton(onPressed: retry, child: const Text('重试')),
                    IconButton(
                      tooltip: '关闭提示',
                      onPressed: () => setState(() => _status = null),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
              if (_suggestionNode case final id?)
                for (final match in _placements)
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '建议放到 ${match.path}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      TextButton(
                        onPressed: () {
                          final node = _tree.byId[id];
                          if (node != null) {
                            unawaited(_move(node, match.node.id));
                          }
                        },
                        child: const Text('接受'),
                      ),
                      if (match == _placements.first)
                        TextButton(
                          onPressed: () {
                            final node = _tree.byId[id];
                            if (node != null) unawaited(_chooseParent(node));
                          },
                          child: const Text('换位置'),
                        ),
                    ],
                  ),
              if (_ai != null)
                Row(
                  children: [
                    const Expanded(child: LinearProgressIndicator()),
                    TextButton(
                      onPressed: () {
                        _ai?.cancel();
                        setState(() => _ai = null);
                      },
                      child: const Text('取消整理'),
                    ),
                  ],
                ),
              if (_proposal != null)
                Row(
                  children: [
                    const Expanded(child: Text('有可预览的整理建议')),
                    TextButton(onPressed: _preview, child: const Text('查看预览')),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final selected = _tree.byId[_selected];
    final hasRecovery = widget.state.syncTombstones.any(
      (entry) =>
          entry.parentPaperId == widget.paper.id &&
          entry.recoveryNodes.isNotEmpty,
    );
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_searching) {
          _closeSearch();
        } else if (_located) {
          _openSearch();
        } else {
          widget.close();
        }
      },
      child: Scaffold(
        appBar: AppBar(
          leading: BackButton(
            onPressed: () {
              if (_searching) {
                _closeSearch();
              } else if (_located) {
                _openSearch();
              } else {
                widget.close();
              }
            },
          ),
          title: InkWell(
            onTap: _searching ? null : widget.rename,
            child: Text(
              _searching
                  ? '搜索'
                  : widget.paper.title.isEmpty
                  ? '知识纸片'
                  : widget.paper.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          actions: [
            if (_located && !_searching)
              IconButton(
                tooltip: '返回搜索结果',
                icon: const Icon(Icons.manage_search),
                onPressed: _openSearch,
              ),
            if (!_searching && !_located)
              IconButton(
                tooltip: '搜索纸片',
                icon: const Icon(Icons.search),
                onPressed: _openSearch,
              ),
            if (!_searching)
              IconButton(
                tooltip: _map ? '树形' : '导图',
                icon: Icon(
                  _map ? Icons.account_tree_outlined : Icons.hub_outlined,
                ),
                onPressed: () {
                  if (_scroll.hasClients) _treeOffset = _scroll.offset;
                  setState(() {
                    _map = !_map;
                    if (_map && _selected != null) _revealMapPath(_selected!);
                  });
                  if (!_map) {
                    final id = _selected;
                    if (id == null) {
                      _restoreTreeOffset();
                    } else {
                      setState(() {
                        _pending = true;
                        _collapsed.removeAll(
                          _tree.path(id).map((node) => node.id),
                        );
                      });
                      _revealTreeNode(id);
                    }
                  }
                  _scheduleViewSave();
                },
              ),
            PopupMenuButton<String>(
              tooltip: '纸片操作',
              onSelected: (action) {
                switch (action) {
                  case 'rename':
                    widget.rename();
                  case 'delete':
                    widget.delete();
                  case 'undo':
                    unawaited(_undoLast());
                  case 'recover':
                    unawaited(_recover());
                  case 'organize':
                    unawaited(_pickOrganization(initialId: _selected));
                  case 'select':
                    setState(() {
                      _selecting = true;
                      _map = false;
                    });
                  case 'settings':
                    unawaited(
                      Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (context) => const KnowledgeSettingsScreen(),
                        ),
                      ),
                    );
                }
              },
              itemBuilder: (_) => [
                const PopupMenuItem(value: 'rename', child: Text('修改纸片标题')),
                PopupMenuItem(
                  value: 'undo',
                  enabled: _undo.isNotEmpty && !_saving,
                  child: const Text('撤销'),
                ),
                if (hasRecovery)
                  const PopupMenuItem(value: 'recover', child: Text('恢复并发编辑')),
                const PopupMenuItem(value: 'organize', child: Text('AI 整理')),
                const PopupMenuItem(value: 'select', child: Text('多选整理')),
                const PopupMenuItem(value: 'settings', child: Text('知识纸片设置')),
                const PopupMenuItem(value: 'delete', child: Text('删除纸片')),
              ],
            ),
          ],
        ),
        body: _loading
            ? const Center(child: CircularProgressIndicator())
            : _searching
            ? _searchView()
            : Column(
                children: [
                  if (_branch case final branch?)
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          TextButton(
                            onPressed: () {
                              setState(() => _branch = null);
                              _scheduleViewSave();
                            },
                            child: Text(widget.paper.title),
                          ),
                          for (final node in _tree.path(branch)) ...[
                            const Icon(Icons.chevron_right, size: 18),
                            TextButton(
                              onPressed: () {
                                setState(() => _branch = node.id);
                                _scheduleViewSave();
                              },
                              child: Text(node.title),
                            ),
                          ],
                        ],
                      ),
                    ),
                  if (_selecting)
                    Row(
                      children: [
                        Expanded(
                          child: TextButton(
                            onPressed: () {
                              setState(() {
                                _selecting = false;
                                _checked.clear();
                              });
                            },
                            child: Text('取消 · 已选 ${_checked.length}'),
                          ),
                        ),
                        if (_checked.isNotEmpty)
                          TextButton(
                            onPressed: () => _organize(
                              KnowledgeAiMode.branch,
                              _checked.toList(),
                            ),
                            child: const Text('整理'),
                          ),
                        if (_checked.length > 1)
                          TextButton(
                            onPressed: () => _organize(
                              KnowledgeAiMode.merge,
                              _checked.toList(),
                            ),
                            child: const Text('合并预览'),
                          ),
                      ],
                    ),
                  if (_status != null ||
                      _suggestionNode != null ||
                      _ai != null ||
                      _proposal != null)
                    _messages(),
                  Expanded(
                    child: _map
                        ? KnowledgeMap(
                            tree: _tree,
                            branch: _branch,
                            selected: _selected,
                            transform: _transform,
                            collapsed: _mapCollapsed,
                            toggle: _toggleMap,
                            firstView: !_mapPositionSaved,
                            focusOnOpen: _located || _selected != null,
                            select: (node) {
                              setState(() => _selected = node.id);
                              _scheduleViewSave();
                            },
                            edit: _edit,
                            canMove: _canMove,
                            move: _move,
                            onInteractionEnd: () {
                              _mapPositionSaved = true;
                              _scheduleViewSave();
                            },
                          )
                        : _treeView(),
                  ),
                  if (_map && selected != null)
                    Material(
                      color: Theme.of(context).colorScheme.surfaceContainer,
                      child: Row(
                        children: [
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              _tree.pathLabel(selected.id),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.labelMedium,
                            ),
                          ),
                          _conflictAction(selected),
                          IconButton(
                            tooltip: '编辑知识点',
                            onPressed: () => _edit(selected),
                            icon: const Icon(Icons.edit_outlined),
                          ),
                          _nodeMenu(selected),
                        ],
                      ),
                    ),
                  const Divider(height: 1),
                  _composer(),
                ],
              ),
      ),
    );
  }
}

class _PreviewBranch {
  final children = <String, _PreviewBranch>{};
  final items = <KnowledgeSuggestion>[];

  Iterable<(int, String, KnowledgeSuggestion?)> rows(int depth) sync* {
    for (final entry in children.entries) {
      yield (depth, entry.key, null);
      yield* entry.value.rows(depth + 1);
    }
    for (final item in items) {
      yield (depth, item.outline ? item.content! : item.title, item);
    }
  }
}

class _KnowledgeNodeEditor extends StatefulWidget {
  final KnowledgeNode node;
  const _KnowledgeNodeEditor({required this.node});

  @override
  State<_KnowledgeNodeEditor> createState() => _KnowledgeNodeEditorState();
}

class _KnowledgeNodeEditorState extends State<_KnowledgeNodeEditor> {
  late String _text = knowledgeText(widget.node);

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
    child: SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 18),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('取消'),
              ),
              const Expanded(child: Center(child: Text('编辑知识点'))),
              FilledButton(
                onPressed:
                    _text.trim().isEmpty || _text.characters.length > 200000
                    ? null
                    : () => Navigator.pop(context, _text),
                child: const Text('保存'),
              ),
            ],
          ),
          const SizedBox(height: 8),
          TextFormField(
            initialValue: _text,
            autofocus: true,
            minLines: 3,
            maxLines: 9,
            textInputAction: TextInputAction.newline,
            onChanged: (value) => setState(() => _text = value),
            decoration: InputDecoration(
              border: const OutlineInputBorder(),
              errorText: _text.characters.length > 200000
                  ? '知识点过长，请拆分后再保存'
                  : null,
            ),
          ),
        ],
      ),
    ),
  );
}
