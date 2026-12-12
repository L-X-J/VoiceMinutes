/// Keep to the JSON Schema subset supported by Bailian structured outputs.
/// Every object is closed. Unknown owners and deadlines are empty strings on
/// the wire, then omitted when storing the validated task locally.
typedef _Schema = Map<String, dynamic>;

const _string = {'type': 'string'};

_Schema _object(Map<String, _Schema> fields) => {
  'type': 'object',
  'properties': fields,
  'required': fields.keys.toList(),
  'additionalProperties': false,
};

_Schema _array(_Schema item) => {'type': 'array', 'items': item};

final _citation = {'text': _string, 'evidenceSegmentIds': _array(_string)};
final _pointList = _array(_object(_citation));
final _decisionFields = {'decisions': _pointList, 'proposals': _pointList};
final _actionFields = {
  'actions': _array(
    _object({..._citation, 'ownerId': _string, 'dueText': _string}),
  ),
};
final _minutes = _object({
  'summary': _string,
  'speakerSummaries': _array(_object({'ownerId': _string, ..._citation})),
  ..._decisionFields,
  ..._actionFields,
  'uncertainties': _pointList,
});

/// The schema is independent of meeting content. Evidence IDs are checked
/// against the submitted rows locally, including in each round of merging.
enum MinuteSchema {
  proofread('校对逐字稿'),
  decisions('提取决议和提案'),
  actions('提取待办'),
  verify('核查原文证据'),
  merge('汇总纪要');

  const MinuteSchema(this.label);

  final String label;
  String get schemaName => 'meeting_$name';

  Map<String, dynamic> get schema => switch (this) {
    proofread => _object({
      'edits': _array(_object({'id': _string, 'text': _string})),
    }),
    decisions => _object(_decisionFields),
    actions => _object(_actionFields),
    verify || merge => _minutes,
  };
}
