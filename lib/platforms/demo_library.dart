import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../models.dart';

// Independently pin the MP3, original 1.1.1 row and migrated Markdown row.
// Test fixtures guard against schema or asset changes.
const webDemos = {
  'demo0': (
    audio: '6e3dc9934547db392429adac5b07fd916ca262e70bd3ba81c543966adaaecaea',
    legacyRow:
        '4071e700e43446c775dbf1128b4d476a475f58d6a7fd8a1b9ff27b6c06ad39e6',
    row: '9c411a66a5fd48446925ac1eee858e4ce16567fd1ed8498a5f1230011178c1fe',
  ),
  'demo1': (
    audio: '3fcaab98a159b5ff3fe8272a4880c8ae0fe4a980a363a052919ca0904ca6b2fd',
    legacyRow:
        '53ce64ab3fc75d7197bbc990880096c324ab567299a0fd517430a6e2d8752889',
    row: 'e19405667a8566bbe8d63f2ee12b294da3c48db861e5a1918ae80abc03625c7c',
  ),
  'demo2': (
    audio: '0ee077202f278b64db48e493aae66821c5471ea47df0612f82846c92fffb7c27',
    legacyRow:
        'b48ab929abb345da73fde8b8bc45be367d497a0133743eafbd509475ef26fa5d',
    row: '1b4ff7e4802e57a9496d3e7c3f7f1c01e411e8b3c6a99ec08353a18b15878b71',
  ),
  'demo3': (
    audio: 'd3063806d6c9eb14e0b08367f0ae15eefb8fc951632583a17204f4664018ceb9',
    legacyRow:
        '693203d8c9d3513eac15c9ef28a4a18615e5cd3f7217906231de232cc3017993',
    row: '2bc1e004ecc7cd28c61554ea550f9dc4e755d180e70e0b23c6875b92188990af',
  ),
  'demo4': (
    audio: '8adf8c1bc66df156b7cb40706fe3165cee2e85e91d5d7898a14f77d153d3e916',
    legacyRow:
        '50a96b78876e05bcad090aade31628cbec9c507599c6faac5b042dd14cb56ecf',
    row: '196fee44efeab5af198d193cd741d51f95c216acb423ab8e4341b3d6c997b5be',
  ),
};

bool _pristine(Map<String, dynamic> row) {
  final demo = webDemos[row['id']];
  if (demo == null || row['progress'] != 1) return false;
  // JS and Wasm encode a whole double as 1 / 1.0 respectively.
  final bytes = utf8.encode(jsonEncode({...row, 'progress': 1}));
  final digest = sha256.convert(bytes).toString();
  return digest == demo.row || digest == demo.legacyRow;
}

/// Local provenance belongs to this vault, not a portable meeting. Bind the
/// original object, so a restored copy with the same ID never inherits it.
class DemoLibrary {
  final _originals = <Meeting>{};
  final _protected = <Meeting>{};
  bool acknowledged = false;
  bool deferred = false;

  void register(Meeting m, Map<String, dynamic> row, Map settings) {
    final ids = settings['webDemoIds'];
    if (ids is! List || !ids.contains(m.id) || !webDemos.containsKey(m.id)) {
      return;
    }
    _originals.add(m);
    final protected = settings['webProtectedDemoIds'];
    // Inspect the raw record too. Don't silently discard unknown data when
    // converting an old row or when parsing damaged usage/history entries.
    if (!_pristine(row) || protected is List && protected.contains(m.id)) {
      _protected.add(m);
    }
  }

  Set<String> idsIn(Iterable<Meeting> meetings) =>
      meetings.where(_originals.contains).map((m) => m.id).toSet();

  Map<String, Object> preferences(List<Meeting> meetings) => {
    'webDemoIds': idsIn(meetings).toList(),
    'webProtectedDemoIds': meetings
        .where(_protected.contains)
        .map((m) => m.id)
        .toList(),
    'webDemosAcknowledged': acknowledged,
  };

  void forget(Meeting m) {
    _originals.remove(m);
    _protected.remove(m);
  }

  bool canClear(Meeting m) =>
      _originals.contains(m) &&
      !_protected.contains(m) &&
      m.usage.isEmpty &&
      _pristine(m.toJson());
}
