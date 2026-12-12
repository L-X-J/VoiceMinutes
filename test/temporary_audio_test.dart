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
        requestSize += part.length;
        if (biggestPart < part.length) biggestPart = part.length;
        if (part.length == 44 && part.first == 82) headers.add(part);
        if (part.length >= 3200) {
          consumed++;
          if (aac != null) receivedAac.addAll(part);
          if (cancelMidway) cancelled = true;
        }
      }
      return _response('$_key provider-private-data', uploadStatus);
    }),
    host: host,
    key: _key,
    model: 'qwen-audio-3.1-asr-filetrans',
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

void main() {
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
      final upload = f.requests.last as http.MultipartRequest;
      expect(upload.files.single.length, 16000);
      expect(upload.fields['x-oss-content-type'], 'audio/aac');
      expect(upload.files.single.contentType.toString(), 'audio/aac');
      expect(f.requestSize, f.contentLength);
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
      'model': 'qwen-audio-3.1-asr-filetrans',
    });
    expect(policy.headers['Authorization'], 'Bearer $_key');
    expect(policy.followRedirects, isFalse);
    final upload = f.requests.last as http.MultipartRequest;
    expect(upload.url.toString(), _storage);
    expect(upload.followRedirects, isFalse);
    expect(upload.headers.containsKey('Authorization'), isFalse);
    expect(upload.fields.toString(), isNot(contains(_key)));
    expect(upload.fields['OSSAccessKeyId'], 'ossid');
    expect(upload.fields['Signature'], 'sig');
    expect(upload.fields['x-oss-object-acl'], 'private');
    expect(upload.fields['x-oss-forbid-overwrite'], 'true');
    expect(upload.fields['success_action_status'], '200');
    expect(upload.files.single.field, 'file');
    expect(upload.files.single.length, f.duration * 32 + 44);
    expect(reference, 'oss://${upload.fields['key']}');
    expect(reference, endsWith('.wav'));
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
