class MeshReport {
  final Map<String, dynamic> data;
  MeshReport(this.data);
  String get handle => data['reporterHandle'] as String;
  String? get key => data['snapshotKey'] as String?;
  DateTime? get time => DateTime.tryParse('${data['reportTime']}');
  bool get hasGps {
    final a = data['latitude'], b = data['longitude'];
    return a is num &&
        b is num &&
        a.isFinite &&
        b.isFinite &&
        a.abs() <= 90 &&
        b.abs() <= 180 &&
        !(a == 0 && b == 0);
  }

  bool get verified =>
      data['semanticValid'] == true &&
      data['signatureStatus'] == 'signature_verified' &&
      data['hasRawPacket'] != false &&
      data['hasAnnouncement'] != false;
  bool get identityVerified =>
      verified &&
      data['uidVerified'] == true &&
      data['identityStatus'] == 'signed_packet_unique_registry' &&
      data['signingKeyConflict'] != true &&
      data['uid'] is String;
  String get displayName => identityVerified &&
          data['reporterProfile']?['name'] is String &&
          (data['reporterProfile']['name'] as String).trim().isNotEmpty
      ? data['reporterProfile']['name']
      : '未識別用戶';
  String get validationLabel {
    if (verified) return '簽章已驗證';
    if (data['signatureStatus'] == null ||
        data['hasRawPacket'] == false ||
        data['hasAnnouncement'] == false) return '待驗證';
    return switch (data['signatureStatus']) {
      'missing_invalid_or_unsupported_wire' ||
      'payload_version_unsupported' =>
        '格式或版本不支援',
      'signature_invalid' ||
      'invalid_signature' ||
      'peer_binding_mismatch' ||
      'document_payload_mismatch' ||
      'malformed_evidence' ||
      'announcement_invalid' ||
      'payload_invalid' ||
      'payload_location_invalid' ||
      'signature_verified' =>
        '驗證失敗',
      _ => '待驗證',
    };
  }

  String get validationReason => switch (data['signatureStatus']) {
        'signature_verified' => verified ? '原始封包簽章與回報欄位一致' : '回報欄位或狀態組合不相容',
        'peer_binding_mismatch' => '來源裝置與簽章公鑰綁定不符',
        'signature_invalid' || 'invalid_signature' => '數位簽章驗證失敗',
        'payload_version_unsupported' => '健康封包內容版本尚未支援',
        'payload_invalid' => '健康封包欄位或狀態組合不相容',
        'payload_location_invalid' => '原封包座標超出合法範圍',
        'document_payload_mismatch' => '回報欄位與簽章封包內容不同',
        'missing_invalid_or_unsupported_wire' =>
          data['hasRawPacket'] == false || data['hasAnnouncement'] == false
              ? '缺少完整原始封包或驗章公告'
              : '封包格式或版本尚未支援',
        'malformed_evidence' || 'announcement_invalid' => '封包或驗章資料格式異常',
        _ => '尚未取得足夠的封包驗證結果',
      };
  bool get abnormal => !verified;
  bool get sos => data['sos'] == true && data['semanticValid'] == true;
  bool get activeAdministrativeSos =>
      sos && data['handling']?['status'] != 'completed';
}

/// Cache only; no event-ID synthesis, UID merging, or nonexistent source history.
List<MeshReport> mergeMeshReports(
    List<MeshReport> previous, List<MeshReport> incoming) {
  final rows = {for (final r in previous) r.handle: r};
  for (final r in incoming) {
    final old = rows[r.handle];
    if (old == null ||
        r.time != null && (old.time == null || r.time!.isAfter(old.time!))) {
      rows[r.handle] = r;
    } else if (old.time == r.time && old.key != null && old.key == r.key) {
      rows[r.handle] =
          r; // Same signed snapshot, but registry/auth evidence may have changed.
    } else if (old.time == r.time && old.key != r.key) {
      rows[r.handle] = MeshReport({
        ...old.data,
        'warnings': [
          ...old.data['warnings'] as List? ?? [],
          '同時間快照內容不同，保留先前資料待確認'
        ]
      });
    }
  }
  return rows.values.toList()
    ..sort((a, b) => (b.time?.millisecondsSinceEpoch ?? -1)
        .compareTo(a.time?.millisecondsSinceEpoch ?? -1));
}

bool meshMatchesVisibleCloud(MeshReport mesh, Map cloud) {
  if (mesh.data['uidVerified'] != true ||
      mesh.data['cloudRelation'] != 'same_report_adr0010' ||
      mesh.data['uid'] != cloud['uid']) return false;
  final a = mesh.time, b = DateTime.tryParse('${cloud['reportTime']}');
  int? e7(Object? n) =>
      n is num && n.isFinite ? (n * 10000000 + 0.5).floor() : null;
  return a != null &&
      b != null &&
      a.millisecondsSinceEpoch ~/ 1000 == b.millisecondsSinceEpoch ~/ 1000 &&
      mesh.data['status'] == cloud['status'] &&
      mesh.data['sos'] == cloud['sos'] &&
      e7(mesh.data['latitude']) == e7(cloud['latitude']) &&
      e7(mesh.data['longitude']) == e7(cloud['longitude']);
}

/// Presentation adapter only. snapshotKey is deliberately NOT a resident event ID.
Map<String, dynamic> meshIncidentData(MeshReport r) => {
      'sourceCollection': 'mesh_reports',
      'snapshotKey': r.key ?? 'handle:${r.handle}',
      'mesh': r.data,
      'reporterUid': r.data['uidVerified'] == true ? r.data['uid'] : r.handle,
      'name': r.displayName,
      'resident': {
        'state': r.sos ? 'active' : 'withdrawn',
        'reportedAt': r.data['reportTime'],
        'description': null,
        'location': {
          'latitude': r.data['latitude'],
          'longitude': r.data['longitude']
        }
      },
      'handling': r.data['handling'] is Map
          ? r.data['handling']
          : {'status': 'pending', 'version': 0},
    };

/// Progress attaches only through a server-verified signing-key/report fingerprint.
/// Handle/UID/position alone cannot transfer a completion to another report.
MeshReport attachVerifiedMeshHandling(
    MeshReport source, List<MeshReport> assessed) {
  final key = source.data['handlingSnapshotKey'];
  final found = key is String
      ? assessed.where((r) => r.data['handlingSnapshotKey'] == key).firstOrNull
      : null;
  return found?.data['handling'] is Map
      ? MeshReport({...source.data, 'handling': found!.data['handling']})
      : source;
}
