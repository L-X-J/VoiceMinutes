import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:voiceminutes/settings.dart';
import 'package:voiceminutes/store.dart';
import 'package:voiceminutes/updates.dart';
import 'package:voiceminutes/vault.dart';

const _url = 'https://github.com/L-X-J/VoiceMinutes/releases';
Map<String, dynamic> _release([String version = '1.0.12']) => {
  'tag_name': 'v$version',
  'draft': false,
  'prerelease': false,
  'html_url': '$_url/tag/v$version',
  'assets': [
    for (final suffix in ['', '-arm64'])
      {
        'name': 'VoiceMinutes-$version$suffix.apk',
        'state': 'uploaded',
        'browser_download_url':
            '$_url/download/v$version/VoiceMinutes-$version$suffix.apk',
      },
  ],
};

class _Memory extends Fake implements Vault {
  @override
  Future<void> replace(Map<String, String> records) async {}
}

void main() {
  test('fallback version and build match the release manifest', () {
    final info = fallbackAppInfo;
    expect(
      File('pubspec.yaml').readAsLinesSync(),
      contains('version: ${info.version}+${info.build}'),
    );
  });

  test('both 1.1.0 distributions can discover the current release', () {
    final version = fallbackAppInfo.version;
    for (final arm64 in [true, false]) {
      final release = AppRelease.parse(_release(version), arm64: arm64);
      expect(release.isNewerThan('1.1.0'), isTrue);
      expect(release.isNewerThan(version), isFalse);
      final suffix = arm64 ? '-arm64' : '';
      expect(
        release.apk.toString(),
        '$_url/download/v$version/VoiceMinutes-$version$suffix.apk',
      );
    }
  });

  test('uses numeric versions and stable canonical GitHub APKs only', () {
    final info = AppRelease.parse(_release(), arm64: true);
    expect(info.isNewerThan('1.0.2'), isTrue);
    expect(info.isNewerThan('1.0.12'), isFalse);
    expect(info.isNewerThan('1.1.0'), isFalse);
    expect(info.isNewerThan('2.0.0'), isFalse);
    expect(info.apk.toString(), endsWith('1.0.12-arm64.apk'));
    expect(
      AppRelease.parse(_release(), arm64: false).apk.toString(),
      endsWith('1.0.12.apk'),
    );
    for (final value in [
      _release('1.2.3-rc1'),
      _release('oops'),
      _release('1.00.1'),
      {..._release(), 'draft': true},
      {..._release(), 'prerelease': true},
      {..._release(), 'html_url': 'https://github.com/another/repo/releases'},
    ]) {
      expect(() => AppRelease.parse(value, arm64: true), throwsFormatException);
    }
  });

  test(
    'rejects spoofed assets and falls back from ARM64 to universal and page',
    () {
      final info = _release();
      final assets = info['assets'] as List;
      assets.last['browser_download_url'] =
          'https://github.com.evil.test/app.apk';
      expect(
        AppRelease.parse(info, arm64: true).apk.toString(),
        endsWith('1.0.12.apk'),
      );
      assets.first['state'] = 'starter';
      final release = AppRelease.parse(info, arm64: true);
      expect(release.apk, isNull);
      expect(release.page.toString(), '$_url/tag/v1.0.12');
    },
  );

  test('fixed anonymous endpoint, no key or redirection', () async {
    final result = await http.runWithClient(
      () => AppRelease.fetch(arm64: true),
      () => MockClient((req) async {
        expect(req.method, 'GET');
        expect(
          req.url.toString(),
          'https://api.github.com/repos/L-X-J/VoiceMinutes/releases/latest',
        );
        expect(req.headers.containsKey('Authorization'), isFalse);
        expect(req.followRedirects, isFalse);
        return http.Response(jsonEncode(_release()), 200);
      }),
    );
    expect(result.version, '1.0.12');
  });

  group('update settings', () {
    setUp(() {
      store.db = _Memory();
      store.autoUpdateCheck = true;
      store.skippedRelease = '';
      store.busy = false;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            audio,
            (call) async => {'version': '1.0.2', 'build': 4, 'arm64': true},
          );
    });
    testWidgets(
      'settings and update tile share the installed Android version',
      (tester) async {
        var reads = 0;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(audio, (call) async {
              if (call.method != 'appVersion') return null;
              reads++;
              return {'version': '8.4.7', 'build': 32, 'arm64': true};
            });
        await tester.binding.setSurfaceSize(const Size(460, 2100));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(const MaterialApp(home: SettingsPage()));
        await tester.pumpAndSettle();
        expect(find.textContaining('v8.4.7'), findsOneWidget);
        expect(find.text('当前版本 8.4.7（32）'), findsOneWidget);
        expect(reads, 1);
      },
    );
    const app = MaterialApp(home: Scaffold(body: UpdateTile()));
    testWidgets('toggle and skipped tag suppress auto only', (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpWidget(app);
      await tester.pumpAndSettle();
      final context = tester.element(find.byType(UpdateTile));
      expect(find.text('当前版本 1.0.2（4）'), findsOneWidget);
      var calls = 0;
      Future<void> check(bool manual) => http.runWithClient(
        () => checkUpdates(context, manual: manual),
        () => MockClient((req) async {
          calls++;
          return http.Response(jsonEncode(_release()), 200);
        }),
      );
      unawaited(check(false));
      await tester.pumpAndSettle();
      expect(find.text('发现新版本 1.0.12'), findsOneWidget);
      await tester.tap(find.text('跳过此版本'));
      await tester.pumpAndSettle();
      expect(store.skippedRelease, '1.0.12');
      unawaited(check(false));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      await tester.tap(find.text('启动时自动检查更新'));
      await tester.pumpAndSettle();
      expect(store.autoUpdateCheck, isFalse);
      unawaited(check(false));
      await tester.pumpAndSettle();
      expect(calls, 2);
      unawaited(check(true));
      await tester.pumpAndSettle();
      expect(find.text('下载 APK'), findsOneWidget);
      expect(find.text('跳过此版本'), findsNothing);
      await tester.tap(find.text('稍后'));
      await tester.pumpAndSettle();
    });

    testWidgets('automatic check stays quiet while busy and when offline', (
      tester,
    ) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpWidget(app);
      await tester.pumpAndSettle();
      final context = tester.element(find.byType(UpdateTile));
      var calls = 0;
      Future<void> check(bool manual) => http.runWithClient(
        () => checkUpdates(context, manual: manual),
        () => MockClient((req) async {
          calls++;
          return http.Response('', 403);
        }),
      );
      store.busy = true;
      unawaited(check(false));
      await tester.pumpAndSettle();
      expect(calls, 0);
      store.busy = false;
      unawaited(check(false));
      await tester.pumpAndSettle();
      expect(find.byType(SnackBar), findsNothing);
      unawaited(check(true));
      await tester.pumpAndSettle();
      expect(find.textContaining('暂时无法检查更新'), findsOneWidget);
    });
  });
}
