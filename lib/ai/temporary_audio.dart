// DashScope's short-lived getPolicy → OSS POST protocol. No audio is written
// to a temporary file, and the storage request never carries a model API key.
import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'aac.dart' if (dart.library.js_interop) 'mp3_web.dart' show uploadCodec;
import 'bailian.dart' show ProcessingFailure;

const _badPolicy = ProcessingFailure('百炼临时上传凭证无效，请检查模型及北京地域配置');
const _audioError = ProcessingFailure('无法读取完整录音片段，请检查原始文件');
const _bytesPerMs = 32;

Uint8List _header(int bytes) {
  final result = Uint8List(44);
  final h = ByteData.sublistView(result);
  result.setAll(0, ascii.encode('RIFF'));
  h.setUint32(4, bytes + 36, Endian.little);
  result.setAll(8, ascii.encode('WAVEfmt '));
  h.setUint32(16, 16, Endian.little);
  h.setUint16(20, 1, Endian.little);
  h.setUint16(22, 1, Endian.little);
  h.setUint32(24, 16000, Endian.little);
  h.setUint32(28, 32000, Endian.little);
  h.setUint16(32, 2, Endian.little);
  h.setUint16(34, 16, Endian.little);
  result.setAll(36, ascii.encode('data'));
  h.setUint32(40, bytes, Endian.little);
  return result;
}

Future<({int status, Uint8List body})> _request(
  http.Client client,
  http.BaseRequest request,
) async {
  request.followRedirects = false;
  request.maxRedirects = 0;
  final response = await client.send(request);
  final body = BytesBuilder(copy: false);
  await for (final chunk in response.stream) {
    if (body.length + chunk.length > 65536) throw _badPolicy;
    body.add(chunk);
  }
  return (status: response.statusCode, body: body.takeBytes());
}

String _field(Map policy, String name) {
  final value = policy[name];
  if (value is! String || !RegExp(r'^[!-~]+$').hasMatch(value)) {
    throw _badPolicy;
  }
  return value;
}

String _nonce(Random random) => List.generate(
  16,
  (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
).join();

/// OSS PostObject examples put Content-Disposition first, using this exact
/// casing. Keep a known length and one last file field without buffering audio.
final class _OssRequest extends http.BaseRequest with http.Abortable {
  _OssRequest(
    Uri uri, {
    required String boundary,
    required Map<String, String> fields,
    required String filename,
    required String codec,
    required int fileSize,
    required this.audio,
    required this.abortTrigger,
  }) : super('POST', uri) {
    headers['Content-Type'] = 'multipart/form-data; boundary=$boundary';
    final start = StringBuffer();
    for (final field in fields.entries) {
      start.write(
        '--$boundary\r\n'
        'Content-Disposition: form-data; name="${field.key}"\r\n\r\n'
        '${field.value}\r\n',
      );
    }
    start.write(
      '--$boundary\r\n'
      'Content-Disposition: form-data; name="file"; filename="$filename"\r\n'
      'Content-Type: audio/${codec == "mp3" ? "mpeg" : codec}\r\n\r\n',
    );
    _head = ascii.encode(start.toString());
    _tail = ascii.encode('\r\n--$boundary--\r\n');
    contentLength = _head.length + fileSize + _tail.length;
  }

  @override
  final Future<void> abortTrigger;
  final Stream<List<int>> audio;
  late final Uint8List _head;
  late final Uint8List _tail;

  @override
  http.ByteStream finalize() {
    super.finalize();
    return http.ByteStream(_parts());
  }

  Stream<List<int>> _parts() async* {
    yield _head;
    yield* audio;
    yield _tail;
  }
}

// Only fixed local descriptions and known OSS codes may reach logs or UI.
// Never surface a server message, bucket, signature, object key or policy.
void _checkUpload(int status, Uint8List body) {
  final xml = utf8.decode(body, allowMalformed: true);
  final error = RegExp(r'<Error(?:\s|>)', caseSensitive: false).hasMatch(xml);
  if (!error && const {200, 201, 204}.contains(status)) return;

  final code = RegExp(r'<Code>\s*([A-Za-z]{1,64})\s*</Code>')
      .firstMatch(xml)
      ?.group(1);
  const expired = '临时上传凭证已过期，请重新发起转写以获取新凭证';
  const tooLarge = '录音超过临时存储允许的大小，请检查文件大小和上传额度';
  const credentials = '临时存储授权失败，请重新获取上传凭证并检查百炼业务空间权限';
  const form = '临时存储未接受上传表单，请更新应用或联系开发者';
  const limited = '临时存储请求过于频繁，请稍后重试';
  const server = '临时存储服务暂时不可用，请稍后重试';
  const conflict = '临时文件名冲突，请重新发起转写';
  final known = switch (code) {
    'ExpiredToken' ||
    'RequestTimeTooSkewed' ||
    'RequestExpired' ||
    'SecurityTokenExpired' => expired,
    'EntityTooLarge' || 'MaxPostPreDataLengthExceededError' => tooLarge,
    'EntityTooSmall' => '录音文件过小，请检查录音是否完整',
    'AccessDenied' ||
    'InvalidAccessKeyId' ||
    'InvalidSecurityToken' ||
    'SignatureDoesNotMatch' ||
    'InvalidPolicyDocument' => credentials,
    'MalformedPOSTRequest' ||
    'IncorrectNumberOfFilesInPOSTRequest' ||
    'InvalidArgument' ||
    'InvalidDigest' ||
    'FieldItemTooLong' => form,
    'FileAlreadyExists' || 'ObjectAlreadyExists' => conflict,
    'Throttling' || 'SlowDown' || 'TooManyRequests' => limited,
    'InternalError' || 'ServiceUnavailable' => server,
    _ => null,
  };
  final reason = switch (status) {
    >= 300 && < 400 => '已阻止临时上传重定向，请核对北京地域配置',
    _
        when code == 'AccessDenied' &&
            xml.toLowerCase().contains('policy expired') =>
      expired,
    _ when known != null => known,
    400 => form,
    401 || 403 => credentials,
    404 || 405 => '临时存储地址不可用，请重新获取上传凭证',
    408 => '临时上传超时，请重试',
    409 => conflict,
    413 => tooLarge,
    429 => limited,
    >= 500 => server,
    _ => '临时存储未确认上传成功，请稍后重试',
  };
  final diagnostic = known == null ? 'HTTP $status' : 'HTTP $status · $code';
  throw ProcessingFailure('$reason（$diagnostic），未提交转写任务');
}

/// Upload a mono PCM16LE stream, or pre-encoded [aac] chunks (MP3 on Web). [read] takes millisecond
/// positions in the original recording, exclusive end, without WAV headers.
/// The caller owns the direct IOClient and closes it on workflow cancellation.
Future<String> uploadTemporaryAudio({
  required http.Client client,
  required String host,
  required String key,
  required String model,
  required int durationMs,
  List<Uint8List>? aac,
  required Future<Uint8List> Function(int start, int end) read,
  required Future<void> Function(String label, double fraction) report,
  required void Function() check,
}) async {
  check();
  if (durationMs <= 0 || durationMs > 7200000) {
    throw const ProcessingFailure('单次文件转写支持大于 0 且不超过 2 小时的录音');
  }
  if (host != 'dashscope.aliyuncs.com' &&
      !RegExp(r'^llm-[a-z0-9-]{1,59}\.cn-beijing\.maas\.aliyuncs\.com$')
          .hasMatch(host)) {
    throw _badPolicy;
  }
  if (!RegExp(r'^[!-~]{1,512}$').hasMatch(key)) {
    throw const ProcessingFailure('请检查百炼 API Key');
  }
  final codec = aac == null ? 'wav' : uploadCodec;
  final fileSize =
      aac?.fold<int>(0, (sum, part) => sum + part.length) ??
      44 + durationMs * _bytesPerMs;
  if (fileSize <= 0 || fileSize > 1024 * 1024 * 1024) throw _audioError;
  final abort = Completer<void>();
  try {
    await report('获取百炼临时上传凭证', 0);
    check();
    final request =
        http.AbortableRequest(
            'GET',
            Uri.https(host, '/api/v1/uploads', {
              'action': 'getPolicy',
              'model': model,
            }),
            abortTrigger: abort.future,
          )
          ..headers.addAll({
            'Authorization': 'Bearer $key',
            'Content-Type': 'application/json',
            'Accept': 'application/json',
          });
    final policy = await _request(
      client,
      request,
    ).timeout(const Duration(seconds: 30));
    check();
    if (policy.status == 401 || policy.status == 403) {
      throw const ProcessingFailure('百炼上传授权失败，请检查北京地域 API Key 和模型权限');
    }
    if (policy.status == 429) {
      throw const ProcessingFailure('百炼上传请求过于频繁，请稍后重试');
    }
    if (policy.status != 200) throw _badPolicy;
    final envelope = jsonDecode(utf8.decode(policy.body));
    if (envelope is! Map || envelope['data'] is! Map) throw _badPolicy;
    final data = envelope['data'] as Map;
    final hostUrl = _field(data, 'upload_host');
    if (!RegExp(
      r'^https://dashscope[a-z0-9-]{0,53}\.oss-cn-beijing\.aliyuncs\.com/?$',
    ).hasMatch(hostUrl)) {
      throw const ProcessingFailure('临时上传地址不属于北京地域百炼存储，已停止发送');
    }
    final dir = _field(data, 'upload_dir');
    if (dir.length > 960 ||
        dir
            .split('/')
            .any(
              (s) =>
                  !RegExp(r'^[a-zA-Z0-9._~-]+$').hasMatch(s) ||
                  s == '.' ||
                  s == '..',
            )) {
      throw _badPolicy;
    }
    if (data['x_oss_object_acl'] != 'private' ||
        data['x_oss_forbid_overwrite'].toString() != 'true') {
      throw const ProcessingFailure('临时上传未提供私有存储及防覆盖保护，已停止发送');
    }

    if (data['max_file_size_mb'] != null) {
      final limit = int.tryParse(data['max_file_size_mb'].toString());
      if (limit == null || limit <= 0) throw _badPolicy;
      if (fileSize > limit * 1024 * 1024) {
        throw ProcessingFailure('录音超过百炼本次临时上传的 $limit MB 限制，未提交转写，请检查百炼上传额度');
      }
    }

    final random = Random.secure();
    final id = _nonce(random);
    final filename = '$id.$codec';
    final object = '$dir/$filename';
    Stream<List<int>> audio() async* {
      check();
      if (aac != null) {
        // Compressed blocks already include their frame headers. Preserve byte order
        // and report by actual encoded length, not a fixed bitrate estimate.
        var sent = 0;
        var lastPercent = -1;
        for (final block in aac) {
          if (block.isEmpty) continue;
          check();
          yield block;
          check();
          sent += block.length;
          final pct = sent * 100 ~/ fileSize;
          if (sent < fileSize && pct != lastPercent) {
            await report('上传录音至百炼临时存储 · $pct%', sent / fileSize);
            lastPercent = pct;
          }
        }
        if (sent != fileSize) throw _audioError;
        return;
      }
      yield _header(fileSize - 44);
      // Backpressure comes from the lazy request stream. Never prefetch
      // another decrypted slice before the transport consumes this one.
      const slice = 30000;
      for (var start = 0; start < durationMs; start += slice) {
        check();
        final end = min(start + slice, durationMs);
        final pcm = await read(start, end);
        check();
        if (pcm.length != (end - start) * _bytesPerMs) throw _audioError;
        yield pcm;
        check();
        if (end < durationMs) {
          final fraction = end / durationMs;
          await report('上传录音至百炼临时存储 · ${(fraction * 100).floor()}%', fraction);
        }
      }
    }

    final upload = _OssRequest(
      Uri.parse(hostUrl),
      boundary: _nonce(random),
      fields: {
        'OSSAccessKeyId': _field(data, 'oss_access_key_id'),
        'Signature': _field(data, 'signature'),
        'policy': _field(data, 'policy'),
        'x-oss-object-acl': 'private',
        'x-oss-forbid-overwrite': 'true',
        'key': object,
        'success_action_status': '200',
      },
      filename: filename,
      codec: codec,
      fileSize: fileSize,
      audio: audio(),
      abortTrigger: abort.future,
    );
    await report('上传录音至百炼临时存储', 0);
    check();
    final result = await _request(
      client,
      upload,
    ).timeout(const Duration(hours: 1));
    check();
    _checkUpload(result.status, result.body);
    await report('录音上传完成', 1);
    check();
    return 'oss://$object';
  } on ProcessingFailure {
    rethrow;
  } on TimeoutException {
    check();
    throw const ProcessingFailure('上传超时，请检查网络后重试');
  } on FormatException {
    throw _badPolicy;
  } catch (_) {
    check();
    throw const ProcessingFailure('上传未完成，请检查网络与本机录音后重试');
  } finally {
    if (!abort.isCompleted) abort.complete();
  }
}
