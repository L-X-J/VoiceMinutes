import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:voiceminutes/ai/model_manifest.dart';
import 'package:voiceminutes/ai/offline_models.dart';
import 'package:voiceminutes/models.dart';
import 'package:voiceminutes/platforms/model_files.dart';
import 'package:voiceminutes/store.dart';
import 'package:voiceminutes/ui/offline_models.dart';

void main() {
  test('only pinned packages are requested, every new request is Wi-Fi only', () {
    final manifest = ModelManifest.fromJson(
      jsonDecode(File('assets/offline_asr/manifest.json').readAsStringSync()),
    );
    expect(manifest.downloadBytes, 204209985);
    expect(manifest.installedBytes, 279113571);
    expect(manifest.entries, hasLength(5));
    final request = manifest.request();
    expect(request['cellular'], isFalse);
    for (final file in (request['files'] as List).cast<Map>()) {
      final fallback = Uri.parse(file['fallback']);
      expect(fallback.host, 'github.com');
      expect(
        file['primary'],
        'https://file.voiceminutes.icxl.net/models/v1/${fallback.pathSegments.last}',
      );
      expect(file['sha256'], hasLength(64));
    }
  });

  test('installation recovers staging, rejects corrupt archives and rechecks installed bytes', () async {
    final root = await Directory.systemTemp.createTemp('vm-model-test-');
    addTearDown(() => root.delete(recursive: true));
    final dir = root.path;
    final file = File('$dir/downloads/sample.tar.bz2');
    await file.parent.create();
    final data = utf8.encode('synthetic');
    final tar = Archive()..addFile(ArchiveFile.bytes('test/model', data));
    final package = BZip2Encoder().encodeBytes(TarEncoder().encodeBytes(tar));
    ModelManifest manifest({String? expected}) => ModelManifest.fromJson({
      'version': 'test',
      'files': [
        {
          'id': 'sample',
          'bytes': package.length,
          'sha256': sha256.convert(package).toString(),
          'primary': 'https://example.invalid/primary',
          'fallback': 'https://example.invalid/sample',
          'entries': [
            {
              'name': 'verified',
              'path': 'test/model',
              'bytes': data.length,
              'sha256': expected ?? sha256.convert(data).toString(),
            },
          ],
        },
      ],
    });
    final spec = manifest();
    await file.writeAsBytes(package);
    final interrupted = File('$dir/installing/partial');
    await interrupted.create(recursive: true);
    expect(await modelsReady(dir, spec), isFalse);
    final steps = <String>[];
    await installModels(dir, spec, (p) => steps.add(p.state));
    expect(steps, containsAllInOrder(['verifying', 'extracting', 'checking']));
    expect(await interrupted.exists(), isFalse);
    expect(await modelsReady(dir, spec), isTrue);

    await expectLater(
      installModels(dir, manifest(expected: 'bad'), (_) {}),
      throwsFormatException,
    );
    expect(await modelsReady(dir, spec), isTrue);
    await file.writeAsBytes(List.filled(package.length, 0));
    await expectLater(installModels(dir, spec, (_) {}), throwsFormatException);
    expect(await modelsReady(dir, spec), isTrue);
    await File('$dir/ready/verified').writeAsBytes(List.filled(data.length, 0));
    expect(await modelsReady(dir, spec), isFalse);
  });

  test('only the confirmed meeting and transfer can consume the offline grant once', () {
    final a = Meeting(id: 'a', title: 'A', dir: 'audio/a', ms: 1000);
    final b = Meeting(id: 'b', title: 'B', dir: 'audio/b', ms: 1000);
    final library = Store()..meetings.addAll([a, b]);
    final grant = OfflineGrant(a, 1);
    expect(grant.consume(library, a, 1), isTrue);
    expect(grant.consume(library, a, 1), isFalse);
    expect(OfflineGrant(a, 1).consume(library, a, 2), isFalse);
    expect(OfflineGrant(a, 1).consume(library, b, 1), isFalse);
    final changed = OfflineGrant(a, 1);
    a.ms++;
    expect(changed.consume(library, a, 1), isFalse);
    final busy = OfflineGrant(a, 1);
    a.checkpoint['taskId'] = 'cloud';
    expect(busy.consume(library, a, 1), isFalse);
    a.checkpoint.clear();
    library.meetings.remove(a);
    expect(OfflineGrant(a, 1).consume(library, a, 1), isFalse);
  });

  testWidgets('only the presenting route waits for the model sheet to close', (
    tester,
  ) async {
    final before = offlineModels.state;
    addTearDown(() => offlineModels.state = before);
    offlineModels.state = ModelState.ready;
    final meeting = Meeting(id: 'a', title: 'A', dir: 'audio/a', ms: 1000);
    final library = Store()..meetings.add(meeting);
    final grant = OfflineGrant(meeting, offlineModels.generation);
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    final owner = tester.element(find.byType(Scaffold));
    final shown = showModelProgress(owner);
    await tester.pumpAndSettle();
    final closed = modelProgressClosedFor(owner);
    expect(closed, isNotNull);
    expect(modelProgressClosedFor(tester.element(find.text('关闭'))), isNull);
    expect(ModalRoute.of(owner)!.isCurrent, isFalse);
    await library.process(owner, meeting, offline: true, grant: grant);
    expect(grant.matches(library, meeting), isTrue);

    var currentOnClose = false;
    final resumed = closed!.then((_) {
      currentOnClose = ModalRoute.of(owner)!.isCurrent;
    });
    await tester.pump();
    expect(currentOnClose, isFalse);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    await Future.wait([shown, resumed]);
    expect(currentOnClose, isTrue);
    expect(modelProgressClosedFor(owner), isNull);
    expect(grant.consume(library, meeting, offlineModels.generation), isTrue);
    expect(grant.consume(library, meeting, offlineModels.generation), isFalse);
  });

  testWidgets(
    'recommendation explains cloud settings and progress changes in place',
    (tester) async {
      late BuildContext home;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) {
                home = ctx;
                return const ModelSummary();
              },
            ),
          ),
        ),
      );
      final choice = showOfflineIntro(home, automatic: true);
      await tester.pumpAndSettle();
      expect(find.textContaining('自动上传并计费'), findsOneWidget);
      await tester.tap(find.text('暂不下载'));
      await tester.pumpAndSettle();
      expect(await choice, isNull);
      final samples = ValueNotifier(0.3);
      addTearDown(samples.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ValueListenableBuilder(
              valueListenable: samples,
              builder: (ctx, fraction, _) {
                offlineModels.state = ModelState.downloading;
                offlineModels.fraction = fraction;
                return modelProgress(ctx);
              },
            ),
          ),
        ),
      );
      expect(find.text('30%'), findsOneWidget);
      samples.value = .71;
      await tester.pump();
      expect(find.text('71%'), findsOneWidget);
    },
  );
}
