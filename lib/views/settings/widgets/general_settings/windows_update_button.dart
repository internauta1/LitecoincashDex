import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:web_dex/services/windows_update/installer.dart';
import 'package:web_dex/services/windows_update/release.dart';

class WindowsUpdateButton extends StatelessWidget {
  const WindowsUpdateButton({super.key, required this.version});
  final String version;
  @override
  Widget build(BuildContext context) {
    if (!Platform.isWindows ||
        installerPin.isEmpty ||
        !const bool.fromEnvironment('LCC_NEXT_DUAL_NETWORK') ||
        const bool.fromEnvironment('LCC_NEXT_ISOLATED') ||
        const bool.fromEnvironment('LCC_NEXT_PRIVATE_MANUAL_TEST')) {
      return const SizedBox.shrink();
    }
    return Align(
      alignment: Alignment.centerLeft,
      child: TextButton.icon(
        style: TextButton.styleFrom(
          padding: EdgeInsets.zero,
          minimumSize: const Size(0, 32),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        icon: const Icon(Icons.system_update_alt_rounded, size: 16),
        label: const Text('Check for updates', style: TextStyle(fontSize: 13)),
        onPressed: () => showDialog<void>(
          context: context,
          barrierDismissible: false,
          builder: (_) =>
              WindowsUpdateDialog(current: version, job: PortableJob()),
        ),
      ),
    );
  }
}

enum _Phase {
  checking,
  current,
  available,
  downloading,
  ready,
  installing,
  failed,
}

class WindowsUpdateDialog extends StatefulWidget {
  const WindowsUpdateDialog({
    super.key,
    required this.current,
    required this.job,
  });
  final String current;
  final UpdateJob job;
  @override
  State<WindowsUpdateDialog> createState() => _WindowsUpdateDialogState();
}

class _WindowsUpdateDialogState extends State<WindowsUpdateDialog> {
  _Phase phase = _Phase.checking;
  WindowsRelease? update;
  String? error;
  double progress = 0;

  @override
  void initState() {
    super.initState();
    unawaited(
      _run(() async {
        update = await widget.job.check(widget.current);
        return update == null ? _Phase.current : _Phase.available;
      }),
    );
  }

  @override
  void dispose() {
    unawaited(widget.job.dispose());
    super.dispose();
  }

  Future<void> _run(Future<_Phase> Function() task) async {
    try {
      final result = await task();
      if (mounted) setState(() => phase = result);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        error = e is UpdateProblem
            ? e.message
            : e is FileSystemException
            ? unavailable.message
            : phase == _Phase.installing
            ? invalidPackage.message
            : checkConnection.message;
        phase = _Phase.failed;
      });
    }
  }

  void _download() {
    setState(() => phase = _Phase.downloading);
    unawaited(
      _run(() async {
        await widget.job.download(update!, (value) {
          if (mounted && (value - progress >= 0.005 || value == 1))
            setState(() => progress = value);
        });
        return _Phase.ready;
      }),
    );
  }

  void _restart() {
    setState(() => phase = _Phase.installing);
    unawaited(
      _run(() async {
        await widget.job.restart();
        return _Phase.installing;
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final busy = phase == _Phase.installing;
    final downloading = phase == _Phase.downloading;
    final status = switch (phase) {
      _Phase.checking => 'Checking GitHub for a stable Windows release…',
      _Phase.current => 'You are up to date.',
      _Phase.available =>
        'Windows v${update!.version} is available (${(update!.archive.size / 1000000).toStringAsFixed(1)} MB).',
      _Phase.downloading =>
        progress == 1
            ? 'Verifying the download…'
            : 'Downloading · ${(progress * 100).floor()}%',
      _Phase.ready =>
        'Windows v${update!.version} is ready. The SHA-256 matches GitHub and SHA256SUMS. The app is unsigned.\n\nRestart closes both markets and keeps the previous version in a backup folder. Open orders may go offline. Wait for all transfers to finish.',
      _Phase.installing =>
        'Checking the package and both markets before restarting…',
      _Phase.failed => error!,
    };
    return PopScope(
      canPop: !busy,
      child: AlertDialog(
        title: const Text('Windows updates'),
        scrollable: true,
        content: SizedBox(
          width: 385,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Installed version · v${widget.current}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 14),
              Text(status),
              const SizedBox(height: 12),
              if (downloading || busy || phase == _Phase.checking)
                LinearProgressIndicator(value: downloading ? progress : null),
              if (phase == _Phase.ready)
                SelectableText(
                  update!.archive.hash,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              const SizedBox(height: 12),
              const Text(
                'GitHub · $releaseRepo',
                style: TextStyle(fontSize: 12),
              ),
            ],
          ),
        ),
        actions: [
          if (!busy)
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(downloading ? 'Cancel' : 'Close'),
            ),
          if (phase == _Phase.available)
            FilledButton(
              onPressed: _download,
              child: const Text('Download & Update'),
            ),
          if (phase == _Phase.ready)
            FilledButton(
              onPressed: _restart,
              child: const Text('Restart & Install'),
            ),
        ],
      ),
    );
  }
}
