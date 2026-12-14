import 'dart:typed_data';

import 'package:http/browser_client.dart';
import 'package:http/http.dart' as http;

http.Client cloudClient(int seconds) => _BrowserTransport();

Future<R> processBytes<T, R>(
  R Function(T, Uint8List) run,
  T args,
  Uint8List bytes,
) => Future(() => run(args, bytes));

/// Web Fetch has no streaming request support in BrowserClient. Long requests
/// contain compressed frames only. SSE responses remain streamed end to end.
class _BrowserTransport extends http.BaseClient {
  final _fetch = BrowserClient();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    request.followRedirects = false;
    final url = request.url;
    // Never retry a rejected paid request via a proxy. Custom endpoints,
    // DeepSeek and public DashScope inference support direct browser requests.
    final direct =
        url.path.endsWith('/chat/completions') ||
        (url.host == 'dashscope.aliyuncs.com' &&
            (request.method == 'POST' ||
                url.path.startsWith('/api/v1/tasks/') ||
                url.path == '/compatible-mode/v1/models'));
    return _fetch.send(direct ? request : _RelayRequest(request));
  }

  @override
  void close() => _fetch.close();
}

/// Only the explicit provider protocol is accepted at the other end.
/// Keep presigned result paths out of browser history and access-log URLs.
final class _RelayRequest extends http.BaseRequest with http.Abortable {
  _RelayRequest(this.source) : super('POST', Uri.base.resolve('/api/relay')) {
    followRedirects = false;
    headers.addAll(source.headers);
    headers['X-VM-Target'] = source.url.toString();
    headers['X-VM-Method'] = source.method;
    contentLength = source.contentLength;
  }

  final http.BaseRequest source;
  @override
  Future<void>? get abortTrigger =>
      source is http.Abortable ? (source as http.Abortable).abortTrigger : null;
  @override
  http.ByteStream finalize() {
    super.finalize();
    return source.finalize();
  }
}
