import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

http.Client cloudClient(int seconds) => IOClient(
  HttpClient()
    ..connectionTimeout = Duration(seconds: seconds)
    ..findProxy = (_) => 'DIRECT',
);

Future<R> processBytes<T, R>(
  R Function(T, Uint8List) run,
  T args,
  Uint8List bytes,
) {
  final data = TransferableTypedData.fromList([bytes]);
  return Isolate.run(() => run(args, data.materialize().asUint8List()));
}
