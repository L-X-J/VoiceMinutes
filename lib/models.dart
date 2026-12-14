import 'dart:convert';

class Segment {
  Segment({
    required this.id,
    required this.start,
    required this.end,
    required this.speaker,
    this.raw = '',
    this.text = '',
    this.overlap = false,
  });
  String id, speaker, raw, text;
  int start, end;
  bool overlap;
  Map<String, dynamic> toJson() => {
    'id': id,
    'speaker': speaker,
    'start': start,
    'end': end,
    'raw': raw,
    'text': text,
    'overlap': overlap,
  };
  factory Segment.fromJson(Map<String, dynamic> j) => Segment(
    id: j['id'],
    speaker: j['speaker'],
    start: j['start'],
    end: j['end'],
    raw: j['raw'],
    text: j['text'],
    overlap: j['overlap'] == true,
  );
}

class Meeting {
  Meeting({
    required this.id,
    required this.title,
    required this.dir,
    this.ms = 0,
    this.audioEncrypted = true,
    DateTime? created,
  }) : created = created ?? DateTime.now();
  String id, title, dir, status = 'local', stage = '', error = '';
  String notes = '';
  List<Map<String, dynamic>> revisions = [];
  DateTime created;
  int ms;
  final bool audioEncrypted;
  bool favorite = false;
  bool pendingReview = false, quiet = false, archived = false;
  double progress = 0;
  List<String> tags = [];
  List<int> marks = [];
  List<Segment> segments = [];
  Map<String, String> names = {};
  Map<String, dynamic> minutes = {}, checkpoint = {};

  /// Revisions contain only the previous minutes, never prompts or secrets.
  /// Deep-copy mutable action lists so later checkboxes cannot rewrite history.
  void applyMinutes(Map<String, dynamic> next) {
    if (minutes.isNotEmpty) {
      revisions = [
        {
          'savedAt': DateTime.now().toUtc().toIso8601String(),
          'minutes': jsonDecode(jsonEncode(minutes)),
        },
        ...revisions.take(9),
      ];
    }
    // A restored version may still be retained in revisions. Edits such as
    // speaker merges mutate nested action entries on the active copy.
    minutes = jsonDecode(jsonEncode(next)) as Map<String, dynamic>;
  }

  // Legacy jobs can already contain turns while a later window is pending.
  bool get transcriptionComplete =>
      checkpoint['asrDone'] == true ||
      (segments.isNotEmpty && !checkpoint.containsKey('cursor'));

  String display(String speaker) {
    if (speaker == 'unknown') return '发言人待确认';
    if (speaker == "overlap") return "多人重叠";
    if (names[speaker]?.trim().isNotEmpty == true) return names[speaker]!;
    if (speaker.isEmpty) return '未指定';
    if (RegExp(r'^S\d+$').hasMatch(speaker)) {
      return '说话人 ${speaker.substring(1)}';
    }
    return speaker;
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'notes': notes,
    'revisions': revisions,
    'created': created.toIso8601String(),
    'ms': ms,
    'audioEncrypted': audioEncrypted,
    'status': status,
    'stage': stage,
    'error': error,
    'progress': progress,
    'favorite': favorite,
    'pendingReview': pendingReview,
    'quiet': quiet,
    'archived': archived,
    'tags': tags,
    'marks': marks,
    'segments': segments.map((e) => e.toJson()).toList(),
    'names': names,
    'minutes': minutes,
    'checkpoint': checkpoint,
  };
  factory Meeting.fromJson(Map<String, dynamic> j, String root) {
    final String id = j['id'];
    if (!RegExp(r'^[a-zA-Z0-9_-]{1,128}$').hasMatch(id)) {
      throw const FormatException('会议编号无效');
    }
    return Meeting(
        id: id,
        title: j['title'],
        dir: '$root/$id',
        ms: j['ms'],
        audioEncrypted: j['audioEncrypted'] != false,
        created: DateTime.parse(j['created']),
      )
      ..notes = j['notes'] ?? ''
      ..revisions = List<Map<String, dynamic>>.from(j['revisions'] ?? const [])
      ..status = j['status']
      ..stage = j['stage']
      ..error = j['error']
      ..progress = (j['progress'] as num).toDouble()
      ..favorite = j['favorite']
      ..pendingReview = j['pendingReview'] == true
      ..quiet = j['quiet'] == true
      ..archived = j['archived'] == true
      ..tags = List<String>.from(j['tags'])
      ..marks = List<int>.from(j['marks'])
      ..segments = [for (final s in j['segments']) Segment.fromJson(s)]
      ..names = Map<String, String>.from(j['names'])
      ..minutes = j['minutes']
      ..checkpoint = (Map<String, dynamic>.from(j['checkpoint'] ?? const {})
        ..remove('centers')
        ..remove('vectors'));
  }
}

String durationLabel(int ms, {bool full = false}) {
  final d = Duration(milliseconds: ms);
  String two(int i) => i.toString().padLeft(2, '0');
  return '${full || d.inHours > 0 ? '${two(d.inHours)}:' : ''}${two(d.inMinutes % 60)}:${two(d.inSeconds % 60)}';
}
