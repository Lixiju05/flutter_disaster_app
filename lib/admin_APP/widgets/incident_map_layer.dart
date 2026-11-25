import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import '../../core/models/cloud_admin_models.dart';
import 'community_summary.dart';

class IncidentMapLayer extends StatelessWidget {
  final List<SosCase> events;
  final List<Map<String, dynamic>> health, shelters;
  final ValueChanged<SosCase> onSos;
  final ValueChanged<Map<String, dynamic>> onHealth, onShelter;
  const IncidentMapLayer(
      {super.key,
      required this.events,
      required this.health,
      required this.shelters,
      required this.onSos,
      required this.onHealth,
      required this.onShelter});
  @override
  Widget build(BuildContext context) {
    final entries = <Map<String, dynamic>>[
      for (final e in events)
        if (e.hasCoordinates &&
            e.residentState == 'active' &&
            e.status != 'completed')
          {
            'kind': 'sos',
            'lat': e.lat,
            'lng': e.lng,
            'title': e.userName,
            'sos': e,
            'processing': e.status == 'processing'
          },
      for (final h in health)
        if (['輕傷', '重傷'].contains(h['status']) &&
            validCommunityGps(h['latitude'], h['longitude']) &&
            !events.any((e) =>
                e.residentState == 'active' &&
                e.status != 'completed' &&
                e.hasCoordinates &&
                e.userId == h['uid'] &&
                (e.lat! - (h['latitude'] as num)).abs() <= 1e-10 &&
                (e.lng! - (h['longitude'] as num)).abs() <= 1e-10))
          {
            'kind': 'health',
            'lat': h['latitude'],
            'lng': h['longitude'],
            'title': h['name'],
            'data': h,
            'processing': h['status'] != '重傷'
          },
      for (final h in shelters)
        if (validCommunityGps(h['latitude'], h['longitude']))
          {
            'kind': 'shelter',
            'lat': h['latitude'],
            'lng': h['longitude'],
            'title': h['name'],
            'data': h
          }
    ];
    final groups = <int, List<Map<String, dynamic>>>{};
    final camera = MapCamera.of(context);
    for (final e in entries) {
      final point = camera.latLngToScreenPoint(
          LatLng((e['lat'] as num).toDouble(), (e['lng'] as num).toDouble()));
      int? target;
      for (final group in groups.entries) {
        final anchor = group.value.first;
        final screen = camera.latLngToScreenPoint(LatLng(
            (anchor['lat'] as num).toDouble(),
            (anchor['lng'] as num).toDouble()));
        if (point.distanceTo(screen) < 60) {
          target = group.key;
          break;
        }
      }
      (groups[target ?? groups.length] ??= []).add(e);
    }
    void select(Map<String, dynamic> e) {
      if (e['kind'] == 'sos')
        onSos(e['sos']);
      else if (e['kind'] == 'health')
        onHealth(Map<String, dynamic>.from(e['data']));
      else
        onShelter(Map<String, dynamic>.from(e['data']));
    }

    return MarkerLayer(markers: [
      for (final group in groups.values)
        Marker(
            point: LatLng((group.first['lat'] as num).toDouble(),
                (group.first['lng'] as num).toDouble()),
            width: 56,
            height: 56,
            child: Semantics(
                button: true,
                label:
                    '${group.length > 1 ? '附近 ${group.length} 筆回報' : '${group.first['title']} ${group.first['kind'] == 'sos' ? 'SOS' : '健康回報'}'}',
                child: GestureDetector(
                    onTap: () async {
                      if (group.length == 1) {
                        select(group.single);
                        return;
                      }
                      final chosen = await showDialog<Map<String, dynamic>>(
                          context: context,
                          builder: (c) => AlertDialog(
                                  title: const Text('選擇附近的回報'),
                                  content: SizedBox(
                                      width: 380,
                                      child: ListView(shrinkWrap: true, children: [
                                        for (final e in group)
                                          ListTile(
                                              leading: Icon(e['kind'] == 'sos'
                                                  ? Icons.sos
                                                  : e['kind'] == 'health'
                                                      ? Icons.local_hospital
                                                      : Icons.house_siding),
                                              title: Text(
                                                  '${e['title'] ?? '未提供'}'),
                                              subtitle: Text(
                                                  '${e['kind'] == 'sos' ? 'SOS' : e['kind'] == 'health' ? '健康回報' : '避難場所'}；${e['lat']}, ${e['lng']}'),
                                              onTap: () => Navigator.pop(c, e))
                                      ])),
                                  actions: [
                                    TextButton(
                                        onPressed: () => Navigator.pop(c),
                                        child: const Text('關閉'))
                                  ]));
                      if (chosen != null) select(chosen);
                    },
                    child: Stack(
                        clipBehavior: Clip.none,
                        alignment: Alignment.center,
                        children: [
                          if (group.any((e) => e['kind'] == 'sos'))
                            Container(
                                width: 40,
                                height: 40,
                                decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: (group
                                            .where((e) => e['kind'] == 'sos')
                                            .every(
                                                (e) => e['processing'] == true)
                                        ? Colors.orange
                                        : Colors.red),
                                    border: Border.all(
                                        color: Colors.white, width: 2)),
                                child: const Center(
                                    child: Text('SOS',
                                        style: TextStyle(
                                            color: Colors.white,
                                            fontWeight: FontWeight.bold,
                                            fontSize: 11))))
                          else
                            Icon(
                                group.first['kind'] == 'health'
                                    ? Icons.local_hospital
                                    : Icons.house_siding,
                                size: 35,
                                color: group.first['kind'] == 'shelter'
                                    ? Colors.blue
                                    : group.first['processing'] == true
                                        ? Colors.orange
                                        : Colors.red),
                          if (group.length > 1)
                            Positioned(
                                top: 0,
                                right: 0,
                                child: Container(
                                    padding: const EdgeInsets.all(4),
                                    decoration: const BoxDecoration(
                                        color: Color(0xFF1E3A5F),
                                        shape: BoxShape.circle),
                                    child: Text('${group.length}',
                                        style: const TextStyle(
                                            color: Colors.white,
                                            fontSize: 10)))),
                        ]))))
    ]);
  }
}
