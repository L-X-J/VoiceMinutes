import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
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

List<String> recordLinks(WidgetTester t) {
  final urls = <String>[];
  t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    const MethodChannel('plugins.flutter.io/url_launcher'),
    (call) async {
      expect(call.method, 'launch');
      expect(call.arguments['useWebView'], isFalse);
      expect(call.arguments['useSafariVC'], isFalse);
      urls.add(call.arguments['url'] as String);
      return true;
    },
  );
  return urls;
}

void main() {
  test('fallback version and build match the release manifest', () {
    final info = fallbackAppInfo;
    expect(
      File('pubspec.yaml').readAsLinesSync(),
      contains('version: ${info.version}+${info.build}'),
    );
  });

  test('both 1.1.0 and 1.1.1 distributions discover the current release', () {
    final version = fallbackAppInfo.version;
    for (final arm64 in [true, false]) {
      final release = AppRelease.parse(_release(version), arm64: arm64);
      expect(release.isNewerThan('1.1.0'), isTrue);
      expect(release.isNewerThan('1.1.1'), isTrue);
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

  group('Web Android downloads', () {
    final version = fallbackAppInfo.version;
    final base = '$_url/download/v$version';
    final arm = 'VoiceMinutes-$version-arm64.apk';
    final universal = 'VoiceMinutes-$version.apk';
    Map<String, dynamic> source() => {
      ..._release(version),
      'body': '## 发行版\n\n支持 **自动** 预览。\n\n更多内容',
      'published_at': '2026-12-14T06:00:00Z',
      'assets': [
        for (final name in [
          arm,
          universal,
          'SHA256SUMS',
          'VoiceMinutes-$version-debug.apk',
          'VoiceMinutes-$version.aab',
          'VoiceMinutes-$version-web.zip',
          'VoiceMinutes-$version-source.zip',
          'VoiceMinutes-1.1.1.apk',
        ])
          {
            'name': name,
            'state': 'uploaded',
            'browser_download_url': '$base/$name',
            'size': 32769540,
          },
      ],
    };

    test('exact names and tag, strict host, nonempty files, plain notes', () {
      final data = source();
      var release = AppRelease.parse(data, arm64: true);
      expect(release.arm64Apk?.url.toString(), '$base/$arm');
      expect(release.universalApk?.url.toString(), '$base/$universal');
      expect(release.checksums?.url.toString(), '$base/SHA256SUMS');
      expect(release.arm64Apk?.bytes, 32769540);
      expect(release.summary, '支持 自动 预览。');
      expect(release.publishedAt, DateTime.utc(2026, 12, 14, 6));
      data['assets'][0]['size'] = 0;
      data['assets'][1]['browser_download_url'] = '$base/$universal?x=1';
      data['assets'][2]['browser_download_url'] =
          'https://evil.test/SHA256SUMS';
      data['body'] = '[伪造链接](https://evil.test)';
      release = AppRelease.parse(data, arm64: true);
      expect(release.arm64Apk, isNull);
      expect(release.universalApk, isNull);
      expect(release.checksums, isNull);
      expect(release.apk, isNull);
      expect(release.summary, isEmpty);
    });

    test('request coalescing, expiry and downgrade protection', () async {
      var now = DateTime.utc(2026, 12, 14);
      final catalog = DownloadCatalog(now: () => now);
      var calls = 0;
      await http.runWithClient(
        () async {
          final first = catalog.latest();
          await Future.wait([first, catalog.latest()]);
          expect(calls, 1);
          now = now.add(const Duration(minutes: 4));
          await catalog.latest();
          expect(calls, 1);
          now = now.add(const Duration(minutes: 1));
          await expectLater(catalog.latest(), throwsFormatException);
          await expectLater(catalog.latest(), throwsFormatException);
          expect(calls, 2);
          now = now.add(const Duration(seconds: 16));
          await catalog.latest();
          expect(calls, 3);
        },
        () => MockClient((req) async {
          calls++;
          return http.Response(
            jsonEncode(calls == 2 ? _release('1.1.1') : source()),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );
    });

    Future<void> open(
      WidgetTester t, {
      required int code,
      bool compact = false,
    }) async {
      var calls = 0;
      await http.runWithClient(
        () async {
          await t.pumpWidget(
            MaterialApp(
              theme: ThemeData.dark(),
              home: Scaffold(
                body: ClientDownloadButton(
                  compact: compact,
                  catalog: DownloadCatalog(),
                ),
              ),
            ),
          );
          expect(calls, 0);
          await t.tap(compact ? find.byTooltip('客户端下载') : find.text('客户端下载'));
          await t.pumpAndSettle();
        },
        () => MockClient((req) async {
          calls++;
          return http.Response(
            jsonEncode(source()),
            code,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );
      expect(calls, 1);
      expect(find.text('下载声笺客户端'), findsOneWidget);
    }

    testWidgets('opens only Android APKs and canonical checksums', (t) async {
      final urls = recordLinks(t);
      await open(t, code: 200);
      expect(find.textContaining(version), findsOneWidget);
      expect(find.textContaining('31.3 MiB'), findsNWidgets(2));
      expect(find.textContaining('iOS'), findsNothing);
      for (final label in [
        '下载 ARM64 推荐版',
        '下载通用版',
        'SHA256SUMS',
        '更新说明',
        '全部发布版本',
      ]) {
        final target = find.text(label);
        await t.ensureVisible(target);
        await t.tap(target);
        await t.pumpAndSettle();
      }
      expect(urls, [
        '$base/$arm',
        '$base/$universal',
        '$base/SHA256SUMS',
        '$_url/tag/v$version',
        _url,
      ]);
      await t.tap(find.byTooltip('关闭下载窗口'));
      await t.pumpAndSettle();
      expect(find.text('下载声笺客户端'), findsNothing);
    });

    testWidgets('compact downloads remain scrollable at large text sizes', (
      t,
    ) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(360, 640);
      t.platformDispatcher.textScaleFactorTestValue = 1.8;
      addTearDown(t.view.reset);
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      final urls = recordLinks(t);
      await open(t, code: 200, compact: true);
      final target = find.text('全部发布版本');
      await t.ensureVisible(target);
      await t.pumpAndSettle();
      await t.tap(target);
      await t.pumpAndSettle();
      expect(urls, [_url]);
      expect(t.takeException(), isNull);
    });

    testWidgets('narrow screen handles GitHub rate limits with latest page', (
      t,
    ) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(360, 800);
      addTearDown(t.view.reset);
      final urls = recordLinks(t);
      await open(t, code: 403, compact: true);
      expect(find.text('下载 ARM64 推荐版'), findsNothing);
      expect(find.text('下载通用版'), findsNothing);
      await t.tap(find.text('查看最新正式版'));
      await t.pumpAndSettle();
      expect(urls, ['$_url/latest']);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      expect(find.text('下载声笺客户端'), findsNothing);
    });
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
    testWidgets(
      'About keeps license, updates and verified project links on iOS',
      (t) async {
        final urls = recordLinks(t);
        t.view.devicePixelRatio = 1;
        t.view.physicalSize = const Size(1280, 720);
        addTearDown(t.view.reset);
        await t.pumpWidget(
          MaterialApp(
            theme: ThemeData(platform: TargetPlatform.iOS),
            home: const SettingsPage(),
          ),
        );
        await t.pumpAndSettle();
        await t.tap(find.text('关于声笺'));
        await t.pumpAndSettle();
        expect(find.text('检查更新'), findsOneWidget);
        expect(find.text('启动时自动检查更新'), findsNothing);
        expect(find.text('下载 APK'), findsNothing);
        for (final label in ['开发者 L-X-J', 'GitHub 项目仓库', '最新正式版', '问题反馈']) {
          final target = find.text(label);
          await t.ensureVisible(target);
          await t.pumpAndSettle();
          await t.tap(target);
          await t.pumpAndSettle();
        }
        expect(urls, [
          'https://github.com/L-X-J',
          'https://github.com/L-X-J/VoiceMinutes',
          '$_url/latest',
          'https://github.com/L-X-J/VoiceMinutes/issues',
        ]);
        expect(find.text('使用许可与第三方声明'), findsOneWidget);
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
