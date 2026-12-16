import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:web_dex/services/dex_network/network_session.dart';
import 'package:web_dex/services/dex_network/update_guard.dart';
import 'package:web_dex/services/windows_update/client.dart';
import 'package:web_dex/services/windows_update/installer.dart';
import 'package:web_dex/services/windows_update/release.dart';
import 'package:web_dex/views/settings/widgets/general_settings/windows_update_button.dart';

const name = 'LitecoinCashDEXNext-v0.1.11-Windows-x64.zip';
final bytes = utf8.encode('synthetic');
final hash = sha256.convert(bytes).toString();
final sums = ascii.encode('$hash  $name\r\n');
Map<String, dynamic> feed([String tag = 'v0.1.11']) => {
  'draft': false,
  'prerelease': false,
  'tag_name': tag,
  'html_url': 'https://github.com/$releaseRepo/releases/tag/$tag',
  'assets': <Map<String, dynamic>>[
    for (final f in {name: bytes, 'SHA256SUMS': sums}.entries)
      {
        'name': f.key,
        'size': f.value.length,
        'digest': 'sha256:${sha256.convert(f.value)}',
        'state': 'uploaded',
        'browser_download_url':
            'https://github.com/$releaseRepo/releases/download/$tag/${f.key}',
      },
  ],
};
WindowsRelease release() => WindowsRelease.newer('0.1.10', feed())!;
Future<Map<String, dynamic>> idle() async => {
  'result': {'uuids': []},
};
Future<Map<String, dynamic>> active() async => {
  'result': {
    'uuids': ['test'],
  },
};

class Job implements UpdateJob {
  bool current = false, downloaded = false, restarted = false, disposed = false;
  UpdateProblem? issue;
  @override
  Future<WindowsRelease?> check(String version) async =>
      current ? null : release();
  @override
  Future<void> download(
    WindowsRelease release,
    void Function(double) progress,
  ) async {
    if (issue != null) throw issue!;
    downloaded = true;
    progress(1);
  }

  @override
  Future<void> restart() async {
    restarted = true;
    throw busyBot;
  }

  @override
  Future<void> dispose() async {
    disposed = true;
  }
}

void main() {
  test('Only a newer full release from the project can pass', () {
    expect(
      latestRelease.toString(),
      'https://api.github.com/repos/internauta1/LitecoincashDex/releases/latest',
    );
    expect(WindowsRelease.newer('0.1.9', feed())!.version, '0.1.11');
    expect(WindowsRelease.newer('0.1.11', feed()), isNull);
    expect(WindowsRelease.newer('0.1.10', feed('v0.1.9')), isNull);
    for (final bad in [
      feed('v0.1.11-rc.1'),
      feed('v0.01.11'),
      feed('v0.1.11/evil'),
      feed()..['draft'] = true,
      feed()..['prerelease'] = true,
      feed()..['html_url'] = 'https://example.org/',
      feed()..['assets'] = [],
    ]) {
      expect(
        () => WindowsRelease.newer('0.1.10', bad),
        throwsA(isA<UpdateProblem>()),
      );
    }
  });
  test(
    'Rejects mismatched hosts, incomplete releases, missing hashes and oversized files',
    () {
      for (final change in [
        {'browser_download_url': 'https://example.org/$name'},
        {'size': 0},
        {'size': 270000000},
        {'digest': null},
        {'state': 'starter'},
      ]) {
        final data = feed();
        data['assets'][0] = <String, dynamic>{...data['assets'][0], ...change};
        expect(
          () => WindowsRelease.newer('0.1.10', data),
          throwsA(invalidRelease),
        );
      }
      final data = feed();
      data['assets'].add(data['assets'][0]);
      expect(
        () => WindowsRelease.newer('0.1.10', data),
        throwsA(invalidRelease),
      );
      for (final host in [
        'http://release-assets.githubusercontent.com/',
        'https://objects.githubusercontent.com.evil.example/a',
        'https://x@objects.githubusercontent.com/a',
        'https://objects.githubusercontent.com:8443/a',
      ]) {
        expect(allowedAssetRedirect(Uri.parse(host)), isFalse);
      }
      expect(
        allowedAssetRedirect(
          Uri.parse('https://release-assets.githubusercontent.com/file?test=1'),
        ),
        isTrue,
      );
    },
  );
  test('Both the digest and sole named checksum must match', () {
    final r = release();
    r.verifyChecksums(sums);
    expect(() => r.verifyChecksums([0, ...sums]), throwsA(invalidRelease));
    for (final bad in [
      ascii.encode('$hash  other.zip\n'),
      [...sums, ...sums],
      ascii.encode('${'0' * 64}  $name\n'),
    ]) {
      final checksum = ReleaseAsset(
        r.checksums.url,
        bad.length,
        sha256.convert(bad).toString(),
      );
      expect(
        () =>
            WindowsRelease(r.version, r.archive, checksum).verifyChecksums(bad),
        throwsA(invalidRelease),
      );
    }
  });
  test('Bad or interrupted downloads never leave an installable ZIP', () async {
    final temp = await Directory.systemTemp.createTemp('lcc-download-test-');
    addTearDown(() => temp.delete(recursive: true));
    final output = File('${temp.path}/download.zip');
    for (final bad in [
      bytes.sublist(1),
      [...bytes, 2],
      List.filled(bytes.length, 0),
    ]) {
      await expectLater(
        copyVerified(Stream.value(bad), release().archive, output, (_) {}),
        throwsA(invalidRelease),
      );
      expect(output.existsSync(), isFalse);
    }
    await expectLater(
      copyVerified(
        Stream.error(const SocketException('offline')),
        release().archive,
        output,
        (_) {},
      ),
      throwsA(isA<SocketException>()),
    );
    expect(output.existsSync(), isFalse);
    await copyVerified(
      Stream.fromIterable([bytes.sublist(0, 1), bytes.sublist(1)]),
      release().archive,
      output,
      (_) {},
    );
    expect(output.readAsBytesSync(), bytes);
  });
  test('Swaps on either engine and unknown replies fail closed', () async {
    await verifyIdleMarkets(idle, idle);
    await expectLater(verifyIdleMarkets(active, idle), throwsA(busySwap));
    await expectLater(verifyIdleMarkets(idle, active), throwsA(busySwap));
    await expectLater(
      verifyIdleMarkets(idle, () async => {'result': {}}),
      throwsA(checkBlocked),
    );
    await expectLater(
      verifyIdleMarkets(() async => throw StateError('unavailable'), idle),
      throwsA(checkBlocked),
    );
  });
  test(
    'Blocks a running bot, pending submission, network change and second update',
    () async {
      final session = DexNetworkSession();
      await expectLater(session.reserveUpdate(), throwsA(checkBlocked));
      var bot = true;
      session
        ..parallel = true
        ..botReserved = (() => bot)
        ..verifyUpdateSafety = (() async {});
      await expectLater(session.reserveUpdate(), throwsA(busyBot));
      bot = false;
      await session.submitReviewed(0, () async {
        await expectLater(session.reserveUpdate(), throwsA(busyMarket));
      });
      final wait = Completer<void>();
      session.verifyUpdateSafety = () => wait.future;
      final reservation = session.reserveUpdate();
      expect(session.canSubmit(0), isFalse);
      await expectLater(session.reserveUpdate(), throwsA(busyMarket));
      await expectLater(session.select(DexNetwork.gleec), throwsA(busyMarket));
      bot = true;
      wait.complete();
      await expectLater(reservation, throwsA(busyBot));
      expect(session.canSubmit(0), isTrue);
      bot = false;
      await session.reserveUpdate();
      expect(session.canSubmit(0), isFalse);
      session.releaseUpdate();
      expect(session.canSubmit(0), isTrue);
    },
  );
  Future<void> pump(WidgetTester t, Job job) async {
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: WindowsUpdateDialog(current: '0.1.10', job: job),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  testWidgets('No update cannot be installed', (t) async {
    await pump(t, Job()..current = true);
    expect(find.text('You are up to date.'), findsOneWidget);
    expect(find.byType(FilledButton), findsNothing);
  });
  testWidgets(
    'Separate download and restart confirmations. A blocked bot leaves an explanation',
    (t) async {
      final job = Job();
      await pump(t, job);
      expect(job.downloaded, isFalse);
      await t.tap(find.text('Download & Update'));
      await t.pumpAndSettle();
      expect(job.downloaded, isTrue);
      expect(job.restarted, isFalse);
      expect(find.text(hash), findsOneWidget);
      await t.tap(find.text('Restart & Install'));
      await t.pumpAndSettle();
      expect(job.restarted, isTrue);
      expect(find.text(busyBot.message), findsOneWidget);
    },
  );
  testWidgets('Failure offers no restart', (t) async {
    final job = Job()..issue = invalidRelease;
    await pump(t, job);
    await t.tap(find.text('Download & Update'));
    await t.pumpAndSettle();
    expect(find.text(invalidRelease.message), findsOneWidget);
    expect(find.text('Restart & Install'), findsNothing);
    expect(job.restarted, isFalse);
  });
}
