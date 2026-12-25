import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

const audio = MethodChannel('vm/audio');

void setJournalOpenHandler(void Function()? onOpen) {
  audio.setMethodCallHandler(
    onOpen == null
        ? null
        : (call) async {
            if (call.method != 'openJournal') throw MissingPluginException();
            onOpen();
          },
  );
}

const isBrowser = false;
bool get isAndroid => Platform.isAndroid;
bool get isIOS => Platform.isIOS;
bool get supportsAudio => isAndroid || isIOS;
Stream<void> get fileDrops => const Stream.empty();
bool storageFailure(Object error) => error is FileSystemException;

Future<String> initializeLibrary() async {
  final path = (await getApplicationSupportDirectory()).path;
  await Directory('$path/audio').create(recursive: true);
  // Interrupted imports never point at committed meetings. Also clear the
  // obsolete local voice model, preserving all recordings and transcripts.
  for (final old in ['$path/audio/.importing', '$path/speaker-v1']) {
    await discardPending(old);
  }
  return path;
}

Future<bool> hasClip(String path) => Directory(path).exists();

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

Future<void> finishRestore(
  String staging,
  bool saved,
  Iterable<String> published,
) async {
  // Only remove directories actually moved by this attempt. Pre-existing
  // recordings, including ones without metadata, must not be touched.
  await Future.wait([
    if (!saved)
      for (final path in published) removeAudio(path),
    removeAudio(staging),
  ]);
}

/// Only built into the simulator launch check. The caller has already opened
/// the database and committed settings in this application support directory.
void confirmLibraryReady(String root) {
  File('$root/vm-launch.txt')
      .writeAsStringSync('VM_LIBRARY_READY', flush: true);
}
