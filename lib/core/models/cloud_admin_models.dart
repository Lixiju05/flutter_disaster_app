/// Android cloud task progress is independent of administrative handling.
String mutualAidStatusLabel(Map? aid) {
  final status = aid?['taskStatus'];
  const labels = {
    'waiting': '等待協助',
    'accepted': '協助中',
    'done': '協助完成',
  };
  if (labels.containsKey(status)) {
    return status == 'waiting' && aid?['taskStatusDefaulted'] == true
        ? '等待協助（舊版預設）'
        : labels[status]!;
  }
  final raw = aid?['reportedTaskStatus'] ?? status;
  if (raw is String && raw.isNotEmpty) {
    final display = raw.length > 60 ? '${raw.substring(0, 60)}…' : raw;
    return '未知互助狀態（$display）';
  }
  return '未提供互助進度';
}

String sosResidentLabel(String state) =>
    const {'active': '求救中', 'withdrawn': '用戶已撤回'}[state] ?? '未知求救狀態';
String sosHandlingLabel(String state) =>
    const {
      'untracked': '唯讀回報（未接入案件處理）',
      'pending': '待處理',
      'processing': '處理中',
      'completed': '已完成',
      'withdrawn': '已撤回',
      'not_required': '無須協助',
      'unknown': '待確認'
    }[state] ??
    '未知處理狀態';

/// Independent Firestore view DTOs. No SQLite numeric ID conversion or synthetic defaults.
class CloudUser {
  final Map<String, dynamic> data;
  CloudUser(Map<String, dynamic> raw)
      : data = {
          for (final k in [
            'uid',
            'name',
            'area',
            'registeredAt',
            'email',
            'phone',
            'emergencyContactName',
            'emergencyContactPhone',
            'emergencyContactRelation',
            'bloodType',
            'medicalInfo',
            'rescueHealth',
            'contactSource',
            'rescueHealthSource',
            'residentSummary'
          ])
            k: raw[k]
        };
  String get uid => data['uid'] as String;
  Map<String, dynamic> display() =>
      {...data, 'id': uid}; // Display alias only, never a SQLite key.
}

DateTime? cloudTime(Object? raw) =>
    raw is String ? DateTime.tryParse(raw)?.toLocal() : null;

class SosCase {
  final Map<String, dynamic> data;
  SosCase(this.data);
  bool get isMesh => data['sourceCollection'] == 'mesh_reports';
  Map<String, dynamic>? get mesh =>
      isMesh ? data['mesh'] as Map<String, dynamic> : null;
  String get sourceLabel => isMesh ? '離線中繼' : '一般網路';
  String get emergencyId => isMesh
      ? data['snapshotKey'] as String
      : (data['sourceCollection'] == 'health_reports'
          ? data['reportDocumentId']
          : data['sosEventId']) as String;
  String get userId => data['reporterUid'] as String;
  String get userName => data['name'] as String? ?? '';
  Map get resident => data['resident'] as Map;
  Map get handling => data['handling'] as Map;
  String get status => handling['status'] as String;
  String get displayStatus =>
      residentState == 'withdrawn' ? 'withdrawn' : status;
  int get version => handling['version'] as int;
  String get residentState => resident['state'] as String;
  double? get lat => (resident['location']?['latitude'] as num?)?.toDouble();
  double? get lng => (resident['location']?['longitude'] as num?)?.toDouble();
  bool get hasCoordinates =>
      lat != null &&
      lng != null &&
      lat!.isFinite &&
      lng!.isFinite &&
      lat!.abs() <= 90 &&
      lng!.abs() <= 180 &&
      !(lat == 0 && lng == 0);
  DateTime? get sentAt => cloudTime(resident['reportedAt']);
  String? get description => resident['description'] as String?;
  String? get address => null;
  String get phone => data['profileError'] != null
      ? '聯絡資料讀取失敗'
      : data['profile']?['phone'] as String? ?? '';
  String? get reporterId => userId;
  DateTime? get receivedAt => cloudTime(data['createdAt']);
  String get hopCount => '未提供';
}

class CloudHealthReport {
  final Map<String, dynamic> data;
  CloudHealthReport(this.data);
  bool get isMesh => data['sourceCollection'] == 'mesh_reports';
  bool get hasMeshSource =>
      isMesh ||
      (data['meshSources'] is List && (data['meshSources'] as List).isNotEmpty);
  String get sourceLabel => isMesh
      ? '離線中繼'
      : hasMeshSource
          ? '一般網路・離線中繼'
          : '一般網路';
  String get reporterId => data['uid'] as String;
  String get name => data['name'] as String? ?? '';
  String get status => isMesh && data['signatureStatus'] != 'signature_verified'
      ? '未驗證'
      : data['status'] as String? ?? '未提供';
  String? get description => data['description'] as String?;
  DateTime? get reportTime => cloudTime(data['reportTime']);
  double? get lat => (data['latitude'] as num?)?.toDouble();
  double? get lng => (data['longitude'] as num?)?.toDouble();
  bool get hasCoordinates =>
      lat != null &&
      lng != null &&
      lat!.isFinite &&
      lng!.isFinite &&
      lat!.abs() <= 90 &&
      lng!.abs() <= 180 &&
      !(lat == 0 && lng == 0);
  String? get address => null;
  String? get bloodType => data['profile']?['bloodType'] as String?;
  String? get phone => data['profile']?['phone'] as String?;
}

class CloudInventoryItem {
  final Map<String, dynamic> data;
  CloudInventoryItem(this.data);
  factory CloudInventoryItem.fromJson(Map<String, dynamic> data) =>
      CloudInventoryItem(data);
  String get itemId => data['itemId'] as String;
  String get name => data['name'] as String? ?? '名稱未提供';
  String get category => data['category'] as String? ?? '未分類';
  String get unit => data['unit'] as String? ?? '單位未提供';
  int? get stockQty => data['stockQty'] as int?;
  int get reservedQty => 0;
  int? get availableQty => data['availableQty'] as int?;
  int? get neededQty => null;
  int? get shortageQty => null;
  bool get hasReservedError => false;
  bool get isLowStock => availableQty == 0;
}
