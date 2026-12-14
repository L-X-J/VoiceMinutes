import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

const audio = MethodChannel('vm/audio');
const isBrowser = false;
bool get isAndroid => Platform.isAndroid;
bool get isIOS => Platform.isIOS;
bool get supportsAudio => isAndroid || isIOS;
Stream<void> get fileDrops => const Stream.empty();
bool storageFailure(Object error) => error is FileSystemException;

Future<String> initializeLibrary() async {
  final path = isIOS
      ? (await audio.invokeMethod<String>('libraryPath'))!
      : (await getApplicationSupportDirectory()).path;
  await Directory('$path/audio').create(recursive: true);
  // Interrupted imports never point at committed meetings. Also clear the
  // obsolete local voice model, preserving all recordings and transcripts.
  for (final old in ['$path/audio/.importing', '$path/speaker-v1']) {
    await discardPending(old);
  }
  return path;
}

Future<void> removeAudio(String path) async {
  final dir = Directory(path);
  if (await dir.exists()) await dir.delete(recursive: true);
}

Future<void> discardPending(String path) async {
  try {
    final pending = Directory(path);
    if (pending.existsSync()) await pending.delete(recursive: true);
  } on FileSystemException {
    // Best effort. Retry on the next launch.
  }
}

Future<void> commitImport(String pending, String path) async {
  await Directory(pending).rename(path);
}

Future<bool> restoreAudio(String staged, String path) async {
  if (!await Directory(staged).exists()) throw const FormatException('备份不完整');
  if (await Directory(path).exists()) return false;
  await commitImport(staged, path);
  return true;
}

Future<void> finishRestore(String staging, bool saved) => removeAudio(staging);

/// Simulator CI reads a fixed, non-sensitive launch marker from its own
/// container. Flutter's iOS debugPrint uses unified logging, not stdout.
void reportLaunch(String label) {
  if (!isIOS || !const bool.fromEnvironment('VM_LAUNCH_CHECK')) return;
  final home = Platform.environment['HOME'];
  if (home != null) {
    File('$home/tmp/vm-launch.txt').writeAsStringSync(label, flush: true);
  }
}
