import 'dart:convert';
import 'package:crypto/crypto.dart';

class UpdateProblem implements Exception {
  const UpdateProblem(this.message);
  final String message;
}

const releaseRepo = 'internauta1/LitecoincashDex';
final latestRelease = Uri.https(
  'api.github.com',
  '/repos/$releaseRepo/releases/latest',
);
const invalidRelease = UpdateProblem(
  'Could not verify this release. No changes were made.',
);
const checkConnection = UpdateProblem(
  'GitHub did not respond. Check your connection and try again.',
);

class ReleaseAsset {
  const ReleaseAsset(this.url, this.size, this.hash);
  final Uri url;
  final int size;
  final String hash;
  String get name => url.pathSegments.last;
  void verify(int count, String actual) {
    if (count != size || actual != hash) throw invalidRelease;
  }
}

class WindowsRelease {
  const WindowsRelease(this.version, this.archive, this.checksums);
  final String version;
  final ReleaseAsset archive, checksums;

  static List<int> _parse(String value) {
    if (!RegExp(
      r'^(0|[1-9]\d{0,3})\.(0|[1-9]\d{0,3})\.(0|[1-9]\d{0,3})$',
    ).hasMatch(value))
      throw invalidRelease;
    return value.split('.').map(int.parse).toList();
  }

  static WindowsRelease? newer(String current, Object? data) {
    if (data is! Map || data['draft'] != false || data['prerelease'] != false)
      throw invalidRelease;
    final tag = data['tag_name'];
    if (tag is! String ||
        !tag.startsWith('v') ||
        data['html_url'] != 'https://github.com/$releaseRepo/releases/tag/$tag')
      throw invalidRelease;
    final version = tag.substring(1);
    final a = _parse(version), b = _parse(current);
    final delta = [
      for (var i = 0; i < 3; i++) a[i] - b[i],
    ].firstWhere((d) => d != 0, orElse: () => 0);
    if (delta <= 0) return null;
    final rows = data['assets'];
    if (rows is! List) throw invalidRelease;
    ReleaseAsset read(String name, int max) {
      final matches = rows.whereType<Map>().where((row) => row['name'] == name);
      if (matches.length != 1) throw invalidRelease;
      final row = matches.single;
      final url =
          'https://github.com/$releaseRepo/releases/download/$tag/$name';
      final size = row['size'], digest = row['digest'];
      if (row['state'] != 'uploaded' ||
          row['browser_download_url'] != url ||
          size is! int ||
          size <= 0 ||
          size > max ||
          digest is! String ||
          !RegExp(r'^sha256:[0-9a-f]{64}$').hasMatch(digest))
        throw invalidRelease;
      return ReleaseAsset(Uri.parse(url), size, digest.substring(7));
    }

    return WindowsRelease(
      version,
      read('LitecoinCashDEXNext-$tag-Windows-x64.zip', 256 * 1024 * 1024),
      read('SHA256SUMS', 64 * 1024),
    );
  }

  void verifyChecksums(List<int> bytes) {
    checksums.verify(bytes.length, sha256.convert(bytes).toString());
    final matches = const LineSplitter()
        .convert(ascii.decode(bytes))
        .where((s) => s.endsWith(archive.name));
    if (matches.length != 1 ||
        matches.single.toLowerCase() !=
            '${archive.hash}  ${archive.name.toLowerCase()}')
      throw invalidRelease;
  }
}

bool allowedAssetRedirect(Uri url) =>
    url.scheme == 'https' &&
    url.port == 443 &&
    url.userInfo.isEmpty &&
    !url.hasFragment &&
    const {
      'release-assets.githubusercontent.com',
      'objects.githubusercontent.com',
    }.contains(url.host);
