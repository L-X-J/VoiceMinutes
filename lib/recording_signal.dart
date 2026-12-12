import 'dart:math';
import 'dart:typed_data';

enum RecordingSignal { likelySpeech, quiet, unavailable }

/// Read short PCM16 windows from the existing vault. Short recordings are
/// covered in full. Longer ones get at most 64 s spread from start to end.
/// This is a hint for auto-upload only. Never discard audio on this basis.
Future<RecordingSignal> checkRecordingSignal(
  int ms,
  Future<Uint8List> Function(int start, int end) read,
) async {
  if (ms <= 0) return RecordingSignal.quiet;
  const window = 4000, limit = 16;
  for (var i = 0; i < limit; i++) {
    final start = ms <= window * limit
        ? i * window
        : i * (ms - window) ~/ (limit - 1);
    final end = min(start + window, ms);
    final Uint8List pcm;
    try {
      pcm = await read(start, end);
    } catch (_) {
      return RecordingSignal.unavailable;
    }
    if (pcm.length != (end - start) * 32) return RecordingSignal.unavailable;
    if (_hasActivity(pcm)) return RecordingSignal.likelySpeech;
    if (end == ms) break;
  }
  return RecordingSignal.quiet;
}

bool _hasActivity(Uint8List pcm) {
  const frame = 320; // 20 ms at 16 kHz
  final data = ByteData.sublistView(pcm);
  final power = <double>[];
  final inBand = <bool>[];
  for (var i = 0; i + frame * 2 <= pcm.length; i += frame * 2) {
    var sum = 0, squares = 0, changes = 0;
    var previous = data.getInt16(i, Endian.little);
    for (var j = i; j < i + frame * 2; j += 2) {
      final value = data.getInt16(j, Endian.little);
      sum += value;
      squares += value * value;
      final diff = value - previous;
      changes += diff * diff;
      previous = value;
    }
    // Remove DC. First-difference energy relative to signal energy is small
    // for mains hum and large for hiss, clicks and broadband white noise.
    final energy = squares - sum * sum / frame;
    power.add(energy / frame);
    inBand.add(changes > energy * 0.001 && changes < energy);
  }
  if (power.isEmpty) return false;

  // Demand modulation above the quietest 15% of the window and an absolute
  // floor of about -52 dBFS. A single tap should not start a billable job.
  final sorted = power.toList()..sort();
  final threshold = max(80 * 80, 3 * sorted[sorted.length * 15 ~/ 100]);
  bool active(int i) => inBand[i] && power[i] >= threshold;
  var count = 0;
  for (var i = 0; i < power.length; i++) {
    if (active(i)) count++;
    if (i >= 15 && active(i - 15)) count--;
    if (count >= 8) return true; // 160 ms of activity in a 300 ms interval
  }
  return false;
}
