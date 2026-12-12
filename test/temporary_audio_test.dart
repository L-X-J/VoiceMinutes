import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:voiceminutes/ai/bailian.dart';
import 'package:voiceminutes/ai/temporary_audio.dart';

const _key = 'never-forward-this';
const _host = 'dashscope.aliyuncs.com';
const _storage = 'https://dashscope-file-abc.oss-cn-beijing.aliyuncs.com';
const _policy = {
  'upload_host': _storage,
  'upload_dir': 'dashscope-instant/example/2026-01-01/abcdef',
  'oss_access_key_id': 'ossid',
  'policy': 'encodedPolicy==',
  'signature': 'sig',
  'x_oss_object_acl': 'private',
  'x_oss_forbid_overwrite': 'true',
};

http.StreamedResponse _response(String body, [int status = 200]) =>
    http.StreamedResponse(Stream.value(utf8.encode(body)), status);

class _Fixture {
  String host = _host;
  int duration = 30101;
  List<int> firstBytes = [], lastBytes = [];
  String uploadBody = '';
  int policyStatus = 200, uploadStatus = 200;
  Map<String, dynamic> fields = {..._policy};
  int cursor = 0, reads = 0, consumed = 0;
  int biggestPart = 0, requestSize = 0, contentLength = 0;
  bool cancelled = false, cancelMidway = false, truncate = false;
  List<Uint8List>? aac;
  final receivedAac = <int>[];
  final progress = <double>[];
  final requests = <http.BaseRequest>[];
  final pcmReadsBeforeConsumption = <int>[];
  final headers = <List<int>>[];

  Future<String> run() => uploadTemporaryAudio(
    client: MockClient.streaming((request, body) async {
      requests.add(request);
      if (request.method == 'GET') {
        return _response(jsonEncode({'data': fields}), policyStatus);
      }
      contentLength = request.contentLength!;
      await for (final part in body) {
        if (requestSize == 0) firstBytes = part;
        lastBytes = part;
        requestSize += part.length;
        if (biggestPart < part.length) biggestPart = part.length;
        if (part.length == 44 && part.first == 82) headers.add(part);
        if (part.length >= 3200) {
          consumed++;
          if (aac != null) receivedAac.addAll(part);
          if (cancelMidway) cancelled = true;
        }
      }
      return _response(uploadBody, uploadStatus);
    }),
    host: host,
    key: _key,
    model: 'qwen-audio-3.1-asr-flash-filetrans',
    durationMs: duration,
    aac: aac,
    check: () {
      if (cancelled) throw const ProcessingFailure('已取消');
    },
    read: (start, end) async {
      if (start != cursor || end <= start) throw StateError('invalid range');
      cursor = end;
      reads++;
      pcmReadsBeforeConsumption.add(reads - consumed);
      return Uint8List((end - start) * 32 - (truncate ? 1 : 0));
    },
    report: (_, fraction) async => progress.add(fraction),
  );
}

void _verifyWire(_Fixture f, String reference, String codec, int size) {
  final upload = f.requests.last;
  expect(upload, isA<http.Abortable>());
  expect(upload.followRedirects, isFalse);
  expect(upload.maxRedirects, 0);
  expect(upload.headers.containsKey('Authorization'), isFalse);
  final contentType = upload.headers['Content-Type']!;
  final boundary = contentType.split('boundary=').last;
  expect(contentType, 'multipart/form-data; boundary=$boundary');
  expect(boundary, matches(RegExp(r'^[a-zA-Z0-9]{24,70}$')));
  final file = reference.split('/').last;
  expect(file, matches(RegExp(r'^[a-zA-Z0-9]{24,48}\.(aac|wav)$')));
  expect(file, endsWith('.$codec'));
  final object = '${f.fields['upload_dir']}/$file';
  expect(reference, 'oss://$object');
  final expected = StringBuffer();
  final fields = {
    'OSSAccessKeyId': 'ossid',
    'Signature': 'sig',
    'policy': 'encodedPolicy==',
    'x-oss-object-acl': 'private',
    'x-oss-forbid-overwrite': 'true',
    'key': object,
    'success_action_status': '200',
  };
  fields.forEach((k, v) {
    expected.write(
      '--$boundary\r\nContent-Disposition: form-data; name="$k"\r\n\r\n$v\r\n',
    );
  });
  expected.write(
    '--$boundary\r\n'
    'Content-Disposition: form-data; name="file"; filename="$file"\r\n'
    'Content-Type: audio/$codec\r\n\r\n',
  );
  expect(ascii.decode(f.firstBytes), expected.toString());
  expect(ascii.decode(f.lastBytes), '\r\n--$boundary--\r\n');
  expect(upload.contentLength, f.firstBytes.length + size + f.lastBytes.length);
  expect(upload.contentLength, f.requestSize);
  expect(ascii.decode(f.firstBytes), isNot(contains(_key)));
  expect(ascii.decode(f.firstBytes), isNot(contains('x-oss-content-type')));
}

void main() {
  test(
    'accepts only documented OSS success statuses and changes object keys',
    () async {
      final references = <String>{};
      for (final status in [200, 201, 204]) {
        final f = _Fixture()
          ..uploadStatus = status
          ..uploadBody = status == 201
              ? '<PostResponse><Key>object</Key></PostResponse>'
              : '';
        final url = await f.run();
        expect(references.add(url), isTrue);
        _verifyWire(f, url, 'wav', 44 + f.duration * 32);
        expect(f.progress.last, 1);
      }
    },
  );

  test('shows safe actionable OSS diagnostics including XML failures on HTTP 200', () async {
    for (final (status, code, reason) in [
      (200, 'AccessDenied', '授权失败'),
      (200, 'ExpiredToken', '已过期'),
      (200, 'MalformedPOSTRequest', '上传表单'),
      (302, 'AccessDenied', '重定向'),
      (400, 'IncorrectNumberOfFilesInPOSTRequest', '上传表单'),
      (400, 'EntityTooLarge', '大小'),
      (403, 'AccessDenied', '已过期'),
      (403, 'SignatureDoesNotMatch', '授权失败'),
      (409, 'FileAlreadyExists', '冲突'),
      (413, 'ConfidentialInfo', '大小'),
      (429, 'Throttling', '频繁'),
      (500, 'ConfidentialInfo', '暂时不可用'),
      (503, 'SlowDown', '频繁'),
    ]) {
      final detail = status == 403 ? 'Policy expired.' : '';
      final f = _Fixture()
        ..uploadStatus = status
        ..uploadBody =
            '<?xml version="1.0"?>\n<Error><Code>$code</Code><Message>$detail $_key provider-private-data</Message><RequestId>requestSecret</RequestId></Error>';
      await expectLater(
        f.run(),
        throwsA(
          isA<ProcessingFailure>().having(
            (e) => e.message,
            'diagnostic',
            allOf([
              contains('HTTP $status'),
              contains(reason),
              contains('未提交转写任务'),
              if (code != 'ConfidentialInfo') contains(code),
              isNot(
                anyOf(
                  contains('ConfidentialInfo'),
                  contains('provider-private-data'),
                  contains(_key),
                  contains('requestSecret'),
                ),
              ),
            ]),
          ),
        ),
      );
      expect(f.requests, hasLength(2));
      expect(f.progress, isNot(contains(1)));
    }
  });

  test(
    'streams complete ADTS bytes without WAV wrapping or PCM reads',
    () async {
      final f = _Fixture()
        ..duration = 7200000
        ..aac = [
          Uint8List(4000)..setAll(0, [255, 241]),
          Uint8List(12000)..setAll(0, [255, 249]),
        ];
      f.fields['max_file_size_mb'] = 1;
      f.fields['upload_host'] =
          'https://dashscope-file-xxx.oss-cn-beijing.aliyuncs.com';
      final reference = await f.run();
      expect(reference, endsWith('.aac'));
      expect(f.reads, 0);
      expect(f.headers, isEmpty);
      expect(f.receivedAac, orderedEquals(f.aac!.expand((b) => b)));
      expect(f.progress, [0, 0, 0.25, 1]);
      _verifyWire(f, reference, 'aac', 16000);
    },
  );

  test('streams two hours with bounded slices, explicit length and no bearer at OSS', () async {
    final f = _Fixture()
      ..duration = 7200000
      ..host = 'llm-sample.cn-beijing.maas.aliyuncs.com';
    final reference = await f.run();
    expect(f.requests.length, 2);
    final policy = f.requests.first;
    expect(policy.url.host, f.host);
    expect(policy.url.path, '/api/v1/uploads');
    expect(policy.url.queryParameters, {
      'action': 'getPolicy',
      'model': 'qwen-audio-3.1-asr-flash-filetrans',
    });
    expect(policy.headers['Authorization'], 'Bearer $_key');
    expect(policy.followRedirects, isFalse);
    expect(f.requests.last.url.toString(), _storage);
    _verifyWire(f, reference, 'wav', f.duration * 32 + 44);
    expect(f.cursor, f.duration);
    expect(f.reads, 240);
    expect(f.pcmReadsBeforeConsumption, everyElement(1));
    expect(f.biggestPart, lessThanOrEqualTo(960000));
    expect(f.contentLength, f.requestSize);
    expect(f.progress.first, 0);
    expect(f.progress.last, 1);
    expect(f.progress, orderedEquals([...f.progress]..sort()));
    final h = ByteData.sublistView(Uint8List.fromList(f.headers.single));
    expect(h.getUint32(4, Endian.little), f.duration * 32 + 36);
    expect(h.getUint32(24, Endian.little), 16000);
    expect(h.getUint16(22, Endian.little), 1);
    expect(h.getUint16(34, Endian.little), 16);
    expect(h.getUint32(40, Endian.little), f.duration * 32);
  });

  test(
    'short final slice and complete RIFF header agree with PCM encoder',
    () async {
      final f = _Fixture();
      await f.run();
      expect(f.cursor, f.duration);
      expect(f.reads, 2);
      expect(f.headers.single, wav16k(Uint8List(f.duration * 32)).take(44));
    },
  );

  test(
    'never sends credentials to arbitrary hosts or reads beyond two hours',
    () async {
      for (final f in [
        _Fixture()..host = '$_host.example.com',
        _Fixture()..host = 'llm-a.cn-beijing.maas.aliyuncs.com@evil.example',
        _Fixture()..duration = 7200001,
        _Fixture()..duration = 0,
      ]) {
        await expectLater(f.run(), throwsA(isA<ProcessingFailure>()));
        expect(f.requests, isEmpty);
      }
    },
  );

  test('untrusted policy fails before reading audio', () async {
    for (final changed in <Map<String, Object>>[
      {'upload_host': '$_storage.evil.example'},
      {'upload_host': '$_storage@evil.example'},
      {'upload_host': '$_storage/?redirect=evil'},
      {'upload_host': _storage.replaceFirst('https:', 'http:')},
      {'upload_dir': 'a/../b'},
      {'x_oss_object_acl': 'public-read'},
      {'x_oss_forbid_overwrite': false},
      {'max_file_size_mb': '1'},
      {'signature': 'bad\r\nsig'},
    ]) {
      final f = _Fixture()..duration = 60000;
      f.fields.addAll(changed);
      await expectLater(f.run(), throwsA(isA<ProcessingFailure>()));
      expect(f.requests, hasLength(1));
      expect(f.reads, 0);
    }
  });

  test(
    'stops on cancellation or truncated input, never reports complete',
    () async {
      for (final f in [
        _Fixture()..cancelMidway = true,
        _Fixture()..truncate = true,
      ]) {
        await expectLater(f.run(), throwsA(isA<ProcessingFailure>()));
        expect(f.reads, 1);
        expect(f.progress, isNot(contains(1)));
      }
    },
  );

  test('no redirects, silent retries or provider error disclosure', () async {
    for (final f in [
      _Fixture()..policyStatus = 302,
      _Fixture()..policyStatus = 401,
      _Fixture()..policyStatus = 429,
      _Fixture()..uploadStatus = 307,
      _Fixture()..uploadStatus = 503,
    ]) {
      await expectLater(
        f.run(),
        throwsA(
          isA<ProcessingFailure>().having(
            (e) => e.message,
            'safe',
            isNot(anyOf(contains(_key), contains('provider-private-data'))),
          ),
        ),
      );
      expect(f.requests, hasLength(f.policyStatus == 200 ? 2 : 1));
      expect(f.progress, isNot(contains(1)));
    }
  });
}
