import 'dart:async';
import 'dart:io';
import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'client.dart';
import 'release.dart';
import 'restart.dart';

const installerName = 'LccUpdate.exe';
const installerPin = String.fromEnvironment('LCC_NEXT_INSTALLER_SHA256');
const onlyPortable = UpdateProblem(
  'Use the complete portable ZIP in its own writable folder.',
);
const invalidPackage = UpdateProblem(
  'The package or installation folder failed verification. Extract a fresh portable ZIP in a separate folder.',
);
const unavailable = UpdateProblem(
  'Cannot start the installer. Check write access, disk space and Windows permissions.',
);

abstract class UpdateJob {
  Future<WindowsRelease?> check(String current);
  Future<void> download(WindowsRelease release, void Function(double) progress);
  Future<void> restart();
  Future<void> dispose();
}

class PortableJob implements UpdateJob {
  final _client = ReleaseClient();
  final root = File(Platform.resolvedExecutable).parent;
  Directory? _stage;
  bool _committed = false;

  @override
  Future<WindowsRelease?> check(String current) => _client.check(current);

  @override
  Future<void> download(
    WindowsRelease release,
    void Function(double) progress,
  ) async {
    final installed = File(p.join(root.path, installerName));
    if (p.basename(Platform.resolvedExecutable).toLowerCase() !=
            'litecoincashdexnext.exe' ||
        !await installed.exists() ||
        !await File(p.join(root.path, 'BUILD_INFO.json')).exists() ||
        !await File(p.join(root.path, 'HASHES.json')).exists())
      throw onlyPortable;
    final stage = _stage = await root.parent.createTemp('.lcc-update-');
    final helper = await installed.copy(p.join(stage.path, installerName));
    if ((await sha256.bind(helper.openRead()).first).toString() !=
        installerPin.toLowerCase())
      throw invalidPackage;
    await _client.download(
      release,
      File(p.join(stage.path, 'package.zip')),
      progress,
    );
    _release = release;
  }

  WindowsRelease? _release;
  @override
  Future<void> restart() async {
    final stage = _stage!, release = _release!;
    final helper = File(p.join(stage.path, installerName));
    if ((await sha256.bind(helper.openRead()).first).toString() !=
        installerPin.toLowerCase())
      throw invalidPackage;
    final worker = await Process.start(
      helper.path,
      [pid.toString(), release.version, release.archive.hash],
      workingDirectory: stage.path,
      mode: ProcessStartMode.detachedWithStdio,
    );
    unawaited(worker.stderr.drain<void>());
    final messages = StreamIterator(
      worker.stdout.transform(utf8.decoder).transform(const LineSplitter()),
    );
    try {
      if (!await messages.moveNext().timeout(const Duration(seconds: 120)) ||
          messages.current != 'READY')
        throw invalidPackage;
      await UpdateRestart.request(() async {
        worker.stdin.writeln('INSTALL');
        await worker.stdin.flush();
        _committed = true;
      });
    } finally {
      await worker.stdin.close();
      await messages.cancel();
    }
  }

  @override
  Future<void> dispose() async {
    _client.close();
    final stage = _stage;
    if (_committed || stage == null) return;
    // This directory was created exclusively by this job. Never clean up
    // anything once the handoff is committed, including the backup.
    if (stage.parent.path != root.parent.path ||
        !p.basename(stage.path).startsWith('.lcc-update-')) return;
    for (var i = 0; i < 10; i++) {
      try {
        if (await FileSystemEntity.type(stage.path, followLinks: false) !=
            FileSystemEntityType.directory) return;
        if (await Directory(p.join(stage.path, 'previous')).exists()) return;
        await stage.delete(recursive: true);
        return;
      } on FileSystemException {
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
    }
  }
}
