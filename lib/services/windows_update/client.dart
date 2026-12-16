import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'release.dart';

/// Public HTTPS only. Never send wallet headers, credentials or RPC data.
class ReleaseClient {
  final HttpClient _client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 15);
  void close() => _client.close(force: true);

  Future<HttpClientResponse> _request(Uri url, {bool asset = false}) async {
    final request = await _client
        .getUrl(url)
        .timeout(const Duration(seconds: 20));
    request.followRedirects = false;
    request.headers.set('User-Agent', 'LitecoinCashDEXNext-Windows');
    final response = await request.close().timeout(const Duration(seconds: 25));
    if (asset && response.isRedirect) {
      final target = Uri.tryParse(response.headers.value('location') ?? '');
      if (target == null || !allowedAssetRedirect(target)) throw invalidRelease;
      await response.drain<void>().timeout(const Duration(seconds: 15));
      return _request(target);
    }
    if (response.statusCode != 200) throw checkConnection;
    return response;
  }

  Future<List<int>> _small(Uri url, int max, {bool asset = false}) async {
    final response = await _request(url, asset: asset);
    final bytes = <int>[];
    await for (final part in response.timeout(const Duration(seconds: 20))) {
      if (bytes.length + part.length > max) throw invalidRelease;
      bytes.addAll(part);
    }
    return bytes;
  }

  Future<WindowsRelease?> check(String version) async {
    final data = await _small(
      latestRelease,
      1024 * 1024,
    ).timeout(const Duration(seconds: 45));
    return WindowsRelease.newer(version, jsonDecode(utf8.decode(data)));
  }

  Future<void> download(
    WindowsRelease release,
    File output,
    void Function(double) progress,
  ) async {
    release.verifyChecksums(
      await _small(release.checksums.url, release.checksums.size, asset: true),
    );
    final response = await _request(release.archive.url, asset: true);
    if (response.contentLength >= 0 &&
        response.contentLength != release.archive.size)
      throw invalidRelease;
    await copyVerified(
      response.timeout(const Duration(seconds: 45)),
      release.archive,
      output,
      progress,
    );
  }
}

Future<void> copyVerified(
  Stream<List<int>> bytes,
  ReleaseAsset asset,
  File file,
  void Function(double) progress,
) async {
  var count = 0;
  await file.create(exclusive: true);
  try {
    final output = await file.open(mode: FileMode.write);
    try {
      await for (final part in bytes) {
        count += part.length;
        if (count > asset.size) throw invalidRelease;
        await output.writeFrom(part);
        progress(count / asset.size);
      }
    } finally {
      await output.close();
    }
    asset.verify(count, (await sha256.bind(file.openRead()).first).toString());
  } catch (_) {
    if (await file.exists()) await file.delete();
    rethrow;
  }
}
