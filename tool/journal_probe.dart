// Run with dart on a host with sherpa-onnx. Use a 16 kHz speech fixture
// from the pinned X-ASR archive, never a private recording.
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;
import 'package:voiceminutes/journal/inference.dart';
import 'package:voiceminutes/journal/speech.dart';

Future<void> main(List<String> args) async {
  final gate = await openGate('assets/offline_asr/silero_vad.onnx');
  final base = DateTime(2026, 1, 1, 10);
  var bytes = 0;
  List<Speech> feed(Uint8List pcm, int batch) {
    final result = <Speech>[];
    for (int i = 0; i < pcm.length; i += batch) {
      final chunk = Uint8List.sublistView(pcm, i, min(i + batch, pcm.length));
      result.addAll(
        gate.add(chunk, base.add(Duration(milliseconds: bytes ~/ 32)), null),
      );
      bytes += chunk.length;
    }
    return result;
  }

  LocalDecoder? decoder;
  try {
    final silence = Uint8List(32000);
    for (int i = 0; i < 125; i++) {
      if (feed(silence, 12800).isNotEmpty) throw StateError('Saved silence');
    }
    if (gate.finish().isNotEmpty) throw StateError('Saved silent tail');
    stdout.writeln('125 seconds of silence · no clips');
    // Exercise a full hour of microphone time without a microphone, model
    // download, private fixture or hour-long in-memory buffer.
    final speech = Uint8List.sublistView(
      File('assets/probe.wav').readAsBytesSync(),
      44,
    );
    final random = Random(55);
    final noise = Int16List.fromList(
      List.generate(6400, (_) => random.nextInt(2000) - 1000),
    );
    final background = [Uint8List(12800), Uint8List.view(noise.buffer)];
    final expected = <int>[];
    final found = <int>[];
    for (var i = 0; i < 9000; i++) {
      final talk = i % 750 == 150;
      if (talk) expected.add(bytes ~/ 32);
      final input = talk ? speech : background[i ~/ 300 % 2];
      for (final segment in feed(input, 12800)) {
        found.add(segment.start.difference(base).inMilliseconds);
      }
    }
    if (gate.finish().isNotEmpty || expected.length != found.length) {
      throw StateError('Incorrect number of clips');
    }
    for (var i = 0; i < expected.length; i++) {
      if ((expected[i] - found[i]).abs() > 500) {
        throw StateError('Timestamp drift');
      }
    }
    stdout.writeln('One hour of simulated capture · ${found.length} clips');
    // The one-minute silence reset used to cut the first words in half.
    // A single utterance spanning that boundary must remain one file.
    final expectedStart = bytes ~/ 32 + 59200;
    final crossing = [
      ...feed(Uint8List(59200 * 32), 12800),
      ...feed(speech, 12800),
      ...feed(silence, 12800),
      ...feed(silence, 12800),
      ...gate.finish(),
    ].single;
    final actualStart = crossing.start.difference(base).inMilliseconds;
    if ((actualStart - expectedStart).abs() > 500 ||
        crossing.pcm.length < 1200 * 32) {
      throw StateError('Utterance truncated at the minute boundary');
    }
    stdout.writeln('Speech after 59.2 seconds of silence · one intact clip');
    if (args.isEmpty) return;
    decoder = await openDecoder(args.first);
    final minute = Uint8List(60000 * 32);
    for (var i = 0; i < 30; i++) {
      minute.setRange(i * 64000, i * 64000 + speech.length, speech);
    }
    final transcript = (await decoder.decode(minute)).toLowerCase();
    if (RegExp('meeting starts at nine').allMatches(transcript).length != 30 ||
        transcript.contains('..')) {
      throw StateError('Incorrect transcript across decoder windows');
    }
    stdout.writeln('60 seconds · 30 complete phrases across ASR windows');
    for (final file in args.skip(1)) {
      final wave = sherpa.readWave(file);
      if (wave.sampleRate != 16000 || wave.samples.isEmpty) {
        throw ArgumentError('Expected 16 kHz WAV');
      }
      final pcm = Int16List(wave.samples.length);
      for (int i = 0; i < pcm.length; i++) {
        pcm[i] = (wave.samples[i] * 32768).round().clamp(-32768, 32767);
      }
      List<String>? previous;
      for (final batch in [1024, 12800, 3358]) {
        final start = bytes ~/ 32;
        final clips = [
          ...feed(silence, batch),
          ...feed(Uint8List.view(pcm.buffer), batch),
          ...feed(silence, batch),
          ...feed(silence, batch),
          ...gate.finish(),
        ];
        if (clips.isEmpty) throw StateError('Speech was lost');
        final spans = <String>[];
        for (final clip in clips) {
          final offset = clip.start.difference(base).inMilliseconds - start;
          if (offset < 500 || offset >= pcm.length ~/ 16 + 1000) {
            throw StateError('Incorrect timestamp');
          }
          spans.add('$offset/${clip.pcm.length ~/ 32}');
          if (previous == null) {
            final text = await decoder.decode(clip.pcm);
            if (text.isEmpty) throw StateError('No transcript');
            stdout.writeln(
              '${File(file).uri.pathSegments.last}  ${spans.last} ms  ${text.length} characters',
            );
          }
        }
        if (previous != null && spans.join() != previous.join()) {
          throw StateError('Batch-dependent timestamps');
        }
        previous = spans;
      }
    }
  } finally {
    gate.close();
    decoder?.close();
  }
}
