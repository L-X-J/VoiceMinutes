import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:voiceminutes/recording_signal.dart';

Uint8List _pcm(int ms, int Function(int i) sample) {
  final data = ByteData(ms * 32);
  for (var i = 0; i < ms * 16; i++) {
    data.setInt16(i * 2, sample(i), Endian.little);
  }
  return data.buffer.asUint8List();
}

Future<RecordingSignal> _check(Uint8List pcm) => checkRecordingSignal(
  pcm.length ~/ 32,
  (a, b) async => Uint8List.sublistView(pcm, a * 32, b * 32),
);

void main() {
  test(
    'silence, steady DC, faint noise, hum and a click are not speech',
    () async {
      final random = Random(42);
      for (final pcm in [
        Uint8List(0),
        Uint8List(32000),
        _pcm(1000, (_) => 2400),
        _pcm(4000, (_) => random.nextInt(70) - 35),
        _pcm(
          1000,
          (i) => i < 3200 ? 0 : (8000 * sin(i * 2 * pi * 60 / 16000)).round(),
        ),
        _pcm(4000, (i) => i == 850 ? -32768 : 0),
        _pcm(1000, (i) => i < 3200 ? 0 : random.nextInt(14000) - 7000),
      ]) {
        expect(await _check(pcm), RecordingSignal.quiet);
      }
    },
  );

  test(
    'the local spoken connection probe is detected even after a quiet lead-in',
    () async {
      final wav = File('assets/probe.wav').readAsBytesSync();
      final pcm = Uint8List.sublistView(wav, 44);
      expect(await _check(pcm), RecordingSignal.likelySpeech);
      final lateVoice = Uint8List(59999 * 32);
      lateVoice.setAll(lateVoice.length - pcm.length, pcm);
      expect(await _check(lateVoice), RecordingSignal.likelySpeech);
    },
  );

  test(
    'long recording reads a bounded number of windows through the last sample',
    () async {
      const ms = 2 * 60 * 60 * 1000;
      final windows = <(int, int)>[];
      final result = await checkRecordingSignal(ms, (start, end) async {
        windows.add((start, end));
        return Uint8List((end - start) * 32);
      });
      expect(result, RecordingSignal.quiet);
      expect(windows.length, 16);
      expect(windows.first.$1, 0);
      expect(windows.last.$2, ms);
      expect(windows.every((w) => w.$2 - w.$1 == 4000), isTrue);
    },
  );

  test('likely speech exits early without reading the entire file', () async {
    var calls = 0;
    final signal = await checkRecordingSignal(7200000, (a, b) async {
      calls++;
      return _pcm(
        b - a,
        (i) => i < 3200 ? 0 : (600 * sin(i * 0.07) * sin(i * 0.001)).round(),
      );
    });
    expect(signal, RecordingSignal.likelySpeech);
    expect(calls, 1);
  });

  test(
    'truncation and failed reads are inconclusive, not permission to upload',
    () async {
      expect(
        await checkRecordingSignal(300, (_, _) async => Uint8List(3)),
        RecordingSignal.unavailable,
      );
      expect(
        await checkRecordingSignal(200, (_, _) async => throw Exception()),
        RecordingSignal.unavailable,
      );
    },
  );
}
