import 'dart:typed_data';

typedef Speech = ({DateTime start, Uint8List pcm, String? place});

abstract interface class SpeechGate {
  List<Speech> add(Uint8List pcm, DateTime start, String? place);
  List<Speech> finish();
  void close();
}

abstract interface class LocalDecoder {
  Future<String> decode(Uint8List pcm);
  void close();
}
