export 'sync_protocol.dart';
import 'package:uuid/uuid.dart';

class PaperItem {
  Map<String, dynamic> extraFields = {};
  Set<String>? presentSyncFields;
  List<double> todoColumnWidths;
  String id;
  String text;
  bool done;
  int order;
  int updatedAt;
  bool isDeleted;
  String? linkedNoteId;
  String? dueAtLocal;
  int todoColumnCount;
  List<String> todoExtraColumns;
  int? reminderIntervalValue;
  String? reminderIntervalUnit;

  PaperItem({
    String? id,
    this.text = '',
    this.done = false,
    this.order = 0,
    int? updatedAt,
    this.isDeleted = false,
    this.linkedNoteId,
    this.dueAtLocal,
    this.todoColumnCount = 1,
    List<String>? todoExtraColumns,
    List<double>? todoColumnWidths,
    this.reminderIntervalValue,
    this.reminderIntervalUnit,
  })  : id = id ?? const Uuid().v4().replaceAll('-', ''),
        todoExtraColumns = todoExtraColumns ?? [],
        todoColumnWidths = todoColumnWidths ?? [],
        updatedAt = updatedAt ?? DateTime.now().millisecondsSinceEpoch;

  factory PaperItem.fromJson(Map<String, dynamic> json) {
    final extraCols = (json['todoExtraColumns'] as List<dynamic>?)
            ?.map((e) => e.toString())
            .toList() ??
        [];
    return PaperItem(
      id: json['id'] as String? ?? const Uuid().v4().replaceAll('-', ''),
      text: json['text'] as String? ?? '',
      done: json['done'] as bool? ?? false,
      order: json['order'] as int? ?? 0,
      updatedAt: json['updatedAt'] as int? ?? DateTime.now().millisecondsSinceEpoch,
      isDeleted: json['isDeleted'] as bool? ?? false,
      linkedNoteId: json['linkedNoteId'] as String?,
      dueAtLocal: json['dueAtLocal'] as String?,
      todoColumnCount: json['todoColumnCount'] as int? ?? 1,
      todoExtraColumns: extraCols,
      todoColumnWidths: (json['todoColumnWidths'] as List?)?.map((e) => (e as num).toDouble()).toList(),
      reminderIntervalValue: json['reminderIntervalValue'] as int?,
      reminderIntervalUnit: json['reminderIntervalUnit'] as String?,
    )..extraFields = Map<String, dynamic>.from(json);
  }

  Map<String, dynamic> toJson() {
    final map = <String, dynamic>{
      ...extraFields,
      'todoColumnWidths': todoColumnWidths,
      'linkedNoteId': linkedNoteId,
      'dueAtLocal': dueAtLocal,
      'reminderIntervalValue': reminderIntervalValue,
      'reminderIntervalUnit': reminderIntervalUnit,
      'isDeleted': isDeleted,
      'id': id,
      'text': text,
      'done': done,
      'order': order,
      'updatedAt': updatedAt,
      'todoColumnCount': todoColumnCount,
      'todoExtraColumns': todoExtraColumns,
    };
    if (isDeleted) map['isDeleted'] = true;
    if (linkedNoteId != null) map['linkedNoteId'] = linkedNoteId;
    if (dueAtLocal != null) map['dueAtLocal'] = dueAtLocal;
    if (reminderIntervalValue != null) map['reminderIntervalValue'] = reminderIntervalValue;
    if (reminderIntervalUnit != null) map['reminderIntervalUnit'] = reminderIntervalUnit;
    return map;
  }
}

Map<String, int> knowledgeVersion(dynamic value) =>
    value is Map ? Map<String, int>.from(value) : {};

Map<String, int> joinKnowledgeVersions(Map<String, int> left, Map<String, int> right) => {
  ...left,
  for (final entry in right.entries)
    if (entry.value > (left[entry.key] ?? 0)) entry.key: entry.value,
};

class KnowledgeNode {
  final String id;
  String? parentId;
  int order;
  String placement;
  String title;
  String content;
  String summary;
  Map<String, int> textVersion;
  Map<String, int> moveVersion;
  Map<String, dynamic> extraFields = {};
  Set<String>? presentSyncFields;

  KnowledgeNode({
    String? id,
    this.parentId,
    this.order = 1024,
    this.placement = 'pending',
    this.title = '',
    this.content = '',
    this.summary = '',
    Map<String, int>? textVersion,
    Map<String, int>? moveVersion,
  }) : id = id ?? const Uuid().v4(),
       textVersion = textVersion ?? {},
       moveVersion = moveVersion ?? {};

  factory KnowledgeNode.fromJson(Map<String, dynamic> json) => KnowledgeNode(
    id: json['id'] as String,
    parentId: json['parentId'] as String?,
    order: json['order'] as int? ?? 1024,
    placement: json['placement'] as String? ?? 'pending',
    title: json['title'] as String? ?? '',
    content: json['content'] as String? ?? '',
    summary: json['summary'] as String? ?? '',
    textVersion: knowledgeVersion(json['textVersion']),
    moveVersion: knowledgeVersion(json['moveVersion']),
  )..extraFields = Map<String, dynamic>.of(json);

  Map<String, dynamic> toJson() => {
    ...extraFields,
    'id': id,
    'parentId': parentId,
    'order': order,
    'placement': placement,
    'title': title,
    'content': content,
    'summary': summary,
    'textVersion': textVersion,
    'moveVersion': moveVersion,
  };
}

class KnowledgeConflict {
  final String nodeId;
  final String kind;
  final KnowledgeNode candidate;
  final Map<String, dynamic> extraFields;

  KnowledgeConflict({
    required this.nodeId,
    required this.kind,
    required this.candidate,
    this.extraFields = const {},
  });

  factory KnowledgeConflict.fromJson(Map<String, dynamic> json) => KnowledgeConflict(
    nodeId: json['nodeId'] as String,
    kind: json['kind'] as String,
    candidate: KnowledgeNode.fromJson((json['candidate'] as Map).cast<String, dynamic>()),
    extraFields: json,
  );

  Map<String, dynamic> toJson() => {
    ...extraFields,
    'nodeId': nodeId,
    'kind': kind,
    'candidate': candidate.toJson(),
  };
}

class PaperData {
  Map<String, dynamic> extraFields = {};
  Set<String>? presentSyncFields;
  List<dynamic> noteCanvasElements;
  String id;
  int? paperOrder;
  int paperOrderUpdatedAt;
  String type; // "todo" or "note"
  String title;
  String content;
  List<PaperItem> items;
  List<KnowledgeNode> knowledgeNodes;
  List<KnowledgeConflict> knowledgeConflicts;
  int updatedAt;
  bool isDeleted;
  bool isVisible;
  bool isCollapsed;

  PaperData({
    String? id,
    this.paperOrder,
    this.paperOrderUpdatedAt = 0,
    this.type = 'todo',
    this.title = '',
    this.content = '',
    List<PaperItem>? items,
    List<KnowledgeNode>? knowledgeNodes,
    List<KnowledgeConflict>? knowledgeConflicts,
    List<dynamic>? noteCanvasElements,
    int? updatedAt,
    this.isDeleted = false,
    this.isVisible = true,
    this.isCollapsed = false,
  })  : id = id ?? const Uuid().v4().replaceAll('-', ''),
        items = items ?? [],
        knowledgeNodes = knowledgeNodes ?? [],
        knowledgeConflicts = knowledgeConflicts ?? [],
        noteCanvasElements = noteCanvasElements ?? [],
        updatedAt = updatedAt ?? DateTime.now().millisecondsSinceEpoch;

  // Seed Windows visibility only on creation. Existing desktop revisions
  // are forwarded unchanged when the phone edits a paper.
  factory PaperData.fromPhone({required int paperOrder, required String type, String title = ''}) {
    final paper = PaperData(paperOrder: paperOrder, type: type, title: title);
    paper.extraFields['desktopVisibility'] = {'visible': false, 'updatedAt': paper.updatedAt};
    return paper;
  }

  factory PaperData.fromJson(Map<String, dynamic> json) {
    final itemsList = (json['items'] as List<dynamic>?)
            ?.map((i) => PaperItem.fromJson(i as Map<String, dynamic>))
            .toList() ??
        [];
    return PaperData(
      id: json['id'] as String? ?? const Uuid().v4().replaceAll('-', ''),
      paperOrder: json['paperOrder'] as int?,
      paperOrderUpdatedAt: json['paperOrderUpdatedAt'] as int? ?? 0,
      type: json['type'] as String? ?? 'todo',
      title: json['title'] as String? ?? '',
      content: json['content'] as String? ?? '',
      items: itemsList,
      knowledgeNodes: (json['knowledgeNodes'] as List?)
          ?.map((value) => KnowledgeNode.fromJson((value as Map).cast<String, dynamic>())).toList(),
      knowledgeConflicts: (json['knowledgeConflicts'] as List?)
          ?.map((value) => KnowledgeConflict.fromJson((value as Map).cast<String, dynamic>())).toList(),
      noteCanvasElements: json['noteCanvasElements'] as List<dynamic>?,
      updatedAt: json['updatedAt'] as int? ?? DateTime.now().millisecondsSinceEpoch,
      isDeleted: json['isDeleted'] as bool? ?? false,
      isVisible: json['isVisible'] as bool? ?? true,
      isCollapsed: json['isCollapsed'] as bool? ?? false,
    )..extraFields = Map<String, dynamic>.from(json);
  }

  Map<String, dynamic> toJson() {
    final map = <String, dynamic>{
      ...extraFields,
      if (paperOrder != null) 'paperOrder': paperOrder,
      if (paperOrderUpdatedAt != 0) 'paperOrderUpdatedAt': paperOrderUpdatedAt,
      'noteCanvasElements': noteCanvasElements,
      'isDeleted': isDeleted,
      'id': id,
      'type': type,
      'title': title,
      'content': content,
      'items': items.map((i) => i.toJson()).toList(),
      if (type == 'knowledge' || knowledgeNodes.isNotEmpty)
        'knowledgeNodes': knowledgeNodes.map((node) => node.toJson()).toList(),
      if (type == 'knowledge' || knowledgeConflicts.isNotEmpty)
        'knowledgeConflicts': knowledgeConflicts.map((conflict) => conflict.toJson()).toList(),
      'updatedAt': updatedAt,
      'isVisible': isVisible,
      'isCollapsed': isCollapsed,
    };
    if (isDeleted) map['isDeleted'] = true;
    return map;
  }
}

class SyncTombstone {
  Map<String, dynamic> extraFields = {};
  Map<String, int> deleteVersion;
  List<KnowledgeNode> recoveryNodes;
  String id;
  String type; // "paper" or "item"
  String? parentPaperId;
  int deletedAt;

  SyncTombstone({
    required this.id,
    this.type = 'item',
    this.parentPaperId,
    Map<String, int>? deleteVersion,
    List<KnowledgeNode>? recoveryNodes,
    int? deletedAt,
  }) : deletedAt = deletedAt ?? DateTime.now().millisecondsSinceEpoch,
       deleteVersion = deleteVersion ?? {},
       recoveryNodes = recoveryNodes ?? [];

  factory SyncTombstone.fromJson(Map<String, dynamic> json) {
    return SyncTombstone(
      id: json['id'] as String? ?? '',
      type: json['type'] as String? ?? 'item',
      parentPaperId: json['parentPaperId'] as String?,
      deletedAt: json['deletedAt'] as int? ?? DateTime.now().millisecondsSinceEpoch,
      deleteVersion: knowledgeVersion(json['deleteVersion']),
      recoveryNodes: (json['recoveryNodes'] as List?)
          ?.map((value) => KnowledgeNode.fromJson((value as Map).cast<String, dynamic>())).toList(),
    )..extraFields = Map<String, dynamic>.of(json);
  }

  Map<String, dynamic> toJson() {
    final map = <String, dynamic>{
      ...extraFields,
      'id': id,
      'type': type,
      'deletedAt': deletedAt,
      if (deleteVersion.isNotEmpty || type == 'knowledgeNode') 'deleteVersion': deleteVersion,
      if (recoveryNodes.isNotEmpty || type == 'knowledgeNode')
        'recoveryNodes': recoveryNodes.map((node) => node.toJson()).toList(),
    };
    if (parentPaperId != null) map['parentPaperId'] = parentPaperId;
    return map;
  }
}

enum SyncTrigger { open, edit, periodic, manual }

class AppState {
  bool allowsSync(SyncTrigger trigger) => syncEnabled && switch (trigger) {
    SyncTrigger.open => syncOnOpen,
    SyncTrigger.edit => syncOnChange,
    SyncTrigger.periodic || SyncTrigger.manual => true,
  };

  Map<String, dynamic> extraFields = {};
  String? recoveryMessage;
  List<PaperData> papers;
  List<SyncTombstone> syncTombstones;
  String knowledgeActorId;

  // Sync settings
  bool syncEnabled;
  bool syncOnOpen;
  bool syncOnChange;
  int syncIntervalSeconds;
  int syncBackgroundMinutes;
  String syncProvider; // "webdav", "s3", "custom"
  String syncWebDavUrl;
  String syncWebDavUsername;
  String syncWebDavPassword;
  String syncWebDavRemotePath;
  String syncS3Endpoint;
  String syncS3Bucket;
  String syncS3AccessKey;
  String syncS3SecretKey;
  String syncS3Region;
  String syncCustomServerUrl;
  String syncCustomToken;
  int lastSyncTimeUtc;
  String lastSyncStatus;
  String mobileViewMode; // 'bookmark', 'flow' or 'compact'
  bool notificationsEnabled;
  int notificationLeadMinutes;
  bool notifyOverdue;

  AppState({
    List<PaperData>? papers,
    List<SyncTombstone>? syncTombstones,
    String? knowledgeActorId,
    this.syncEnabled = false,
    this.syncOnOpen = true,
    this.syncOnChange = true,
    this.syncIntervalSeconds = 300,
    this.syncBackgroundMinutes = 15,
    this.syncProvider = 'webdav',
    this.syncWebDavUrl = '',
    this.syncWebDavUsername = '',
    this.syncWebDavPassword = '',
    this.syncWebDavRemotePath = '/papertodo/data.json',
    this.syncS3Endpoint = '',
    this.syncS3Bucket = '',
    this.syncS3AccessKey = '',
    this.syncS3SecretKey = '',
    this.syncS3Region = 'us-east-1',
    this.syncCustomServerUrl = '',
    this.syncCustomToken = '',
    this.lastSyncTimeUtc = 0,
    this.lastSyncStatus = '',
    this.mobileViewMode = 'bookmark',
    this.notificationsEnabled = true,
    this.notificationLeadMinutes = 15,
    this.notifyOverdue = true,
  })  : papers = papers ?? [],
        syncTombstones = syncTombstones ?? [],
        knowledgeActorId = knowledgeActorId ?? const Uuid().v4();

  int get nextPaperOrder => papers.fold<int>(0, (next, paper) {
    final rank = paper.paperOrder ?? -1;
    return rank >= next ? rank + 1 : next;
  });

  void initializePaperOrder() {
    var next = nextPaperOrder;
    for (final paper in papers) {
      paper.paperOrder ??= next++;
    }
  }

  List<PaperData> get orderedPapers => [...papers]..sort((a, b) {
    final order = (a.paperOrder ?? 0x7fffffffffffffff).compareTo(b.paperOrder ?? 0x7fffffffffffffff);
    return order != 0 ? order : a.id.compareTo(b.id);
  });

  void movePaper(int from, int to) {
    if (from == to) return;
    final ordered = orderedPapers;
    ordered.insert(to, ordered.removeAt(from));
    var revision = DateTime.now().millisecondsSinceEpoch;
    for (final paper in ordered) {
      if (paper.paperOrderUpdatedAt >= revision) revision = paper.paperOrderUpdatedAt + 1;
    }
    for (var i = 0; i < ordered.length; i++) {
      ordered[i].paperOrder = i;
      ordered[i].paperOrderUpdatedAt = revision;
      ordered[i].presentSyncFields?.addAll(['paperOrder', 'paperOrderUpdatedAt']);
    }
  }

  void recordDeletedItem(String itemId, [String? parentPaperId]) {
    if (itemId.isEmpty) return;
    syncTombstones.removeWhere((t) => t.id == itemId);
    syncTombstones.add(SyncTombstone(
      id: itemId,
      type: 'item',
      parentPaperId: parentPaperId,
    ));
  }

  void recordDeletedPaper(String paperId, {bool knowledge = false}) {
    if (paperId.isEmpty) return;
    final type = knowledge ? 'knowledgePaper' : 'paper';
    syncTombstones.removeWhere((t) => t.id == paperId && t.type == type);
    syncTombstones.add(SyncTombstone(
      id: paperId,
      type: type,
    ));
  }

  factory AppState.fromJson(Map<String, dynamic> json) {
    final papersList = (json['papers'] as List<dynamic>?)
            ?.map((p) => PaperData.fromJson(p as Map<String, dynamic>))
            .toList() ??
        [];
    final tombstonesList = (json['syncTombstones'] as List<dynamic>?)
            ?.map((t) => SyncTombstone.fromJson(t as Map<String, dynamic>))
            .toList() ??
        [];

    return AppState(
      papers: papersList,
      syncTombstones: tombstonesList,
      knowledgeActorId: json['knowledgeActorId'] as String?,
      syncIntervalSeconds: switch (json['syncIntervalSeconds']) {
        int s when s >= 30 && s <= 3600 => s, _ => 300,
      },
      syncBackgroundMinutes: switch (json['syncBackgroundMinutes']) {
        int m when m >= 15 && m <= 120 => m, _ => 15,
      },
      syncEnabled: json['syncEnabled'] as bool? ?? false,
      syncOnOpen: json['syncOnOpen'] as bool? ?? true,
      syncOnChange: json['syncOnChange'] as bool? ?? true,
      syncProvider: json['syncProvider'] as String? ?? 'webdav',
      syncWebDavUrl: json['syncWebDavUrl'] as String? ?? '',
      syncWebDavUsername: json['syncWebDavUsername'] as String? ?? '',
      syncWebDavPassword: json['syncWebDavPassword'] as String? ?? '',
      syncWebDavRemotePath: json['syncWebDavRemotePath'] as String? ?? '/papertodo/data.json',
      syncS3Endpoint: json['syncS3Endpoint'] as String? ?? '',
      syncS3Bucket: json['syncS3Bucket'] as String? ?? '',
      syncS3AccessKey: json['syncS3AccessKey'] as String? ?? '',
      syncS3SecretKey: json['syncS3SecretKey'] as String? ?? '',
      syncS3Region: json['syncS3Region'] as String? ?? 'us-east-1',
      syncCustomServerUrl: json['syncCustomServerUrl'] as String? ?? '',
      syncCustomToken: json['syncCustomToken'] as String? ?? '',
      lastSyncTimeUtc: json['lastSyncTimeUtc'] as int? ?? 0,
      lastSyncStatus: json['lastSyncStatus'] as String? ?? '',
      mobileViewMode: json['mobileViewMode'] as String? ?? 'bookmark',
      notificationsEnabled: json['notificationsEnabled'] as bool? ?? true,
      notificationLeadMinutes: json['notificationLeadMinutes'] as int? ?? 15,
      notifyOverdue: json['notifyOverdue'] as bool? ?? true,
    )..extraFields = Map<String, dynamic>.from(json);
  }

  Map<String, dynamic> toJson() {
    return {
      ...extraFields,
      'papers': papers.map((p) => p.toJson()).toList(),
      'syncTombstones': syncTombstones.map((t) => t.toJson()).toList(),
      'knowledgeActorId': knowledgeActorId,
      'syncEnabled': syncEnabled,
      'syncOnOpen': syncOnOpen,
      'syncOnChange': syncOnChange,
      'syncIntervalSeconds': syncIntervalSeconds,
      'syncBackgroundMinutes': syncBackgroundMinutes,
      'syncProvider': syncProvider,
      'syncWebDavUrl': syncWebDavUrl,
      'syncWebDavUsername': syncWebDavUsername,
      'syncWebDavPassword': syncWebDavPassword,
      'syncWebDavRemotePath': syncWebDavRemotePath,
      'syncS3Endpoint': syncS3Endpoint,
      'syncS3Bucket': syncS3Bucket,
      'syncS3AccessKey': syncS3AccessKey,
      'syncS3SecretKey': syncS3SecretKey,
      'syncS3Region': syncS3Region,
      'syncCustomServerUrl': syncCustomServerUrl,
      'syncCustomToken': syncCustomToken,
      'lastSyncTimeUtc': lastSyncTimeUtc,
      'lastSyncStatus': lastSyncStatus,
      'mobileViewMode': mobileViewMode,
      'notificationsEnabled': notificationsEnabled,
      'notificationLeadMinutes': notificationLeadMinutes,
      'notifyOverdue': notifyOverdue,
    };
  }
}

class DataMergeResult {
  final AppState mergedState;
  final bool hasChangesToLocal;
  final bool hasChangesToRemote;

  DataMergeResult({
    required this.mergedState,
    required this.hasChangesToLocal,
    required this.hasChangesToRemote,
  });
}
