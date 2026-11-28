import 'dart:io';
import 'package:path/path.dart' as p;

/// Copies only the upstream encrypted wallet envelope, never operational DBs.
/// PowerShell output is deliberately discarded: failures expose fixed codes only.
Future<void> prepare6133WalletCopies(Directory source) async {
  try {
    await _prepare6133WalletCopies(source);
  } on FileSystemException {
    throw StateError('Encrypted wallet copy refused: filesystem unavailable');
  } on ProcessException {
    throw StateError('Encrypted wallet copy refused: protection unavailable');
  }
}

Future<void> _prepare6133WalletCopies(Directory source) async {
  if (!Platform.isWindows) throw UnsupportedError('Windows wallet copy only');
  final target = Directory(p.join(source.path, 'network-6133'));
  for (final directory in [source, if (await target.exists()) target]) {
    if (!p.isAbsolute(directory.path) ||
        !p.equals(
          directory.absolute.path,
          await directory.resolveSymbolicLinks(),
        )) {
      throw StateError('Wallet copy rejected: redirected directory');
    }
  }
  final systemRoot = Platform.environment['SystemRoot'];
  if (systemRoot == null) throw StateError('Windows directory unavailable');
  final result = await Process.run(
    p.join(
      systemRoot,
      'System32',
      'WindowsPowerShell',
      'v1.0',
      'powershell.exe',
    ),
    ['-NoProfile', '-NonInteractive', '-Command', _copyScript],
    environment: {'LCC_COPY_SOURCE': source.absolute.path},
  );
  if (result.exitCode != 0) {
    throw StateError(
      'Encrypted wallet copy refused (category ${result.exitCode})',
    );
  }
}

// GLEEC d56a7bc: mm_ctx::WALLET_FILE_EXTENSION="json";
// crypto/encrypt.rs::EncryptedData. No decryption/password handling here.
const _copyScript = r'''
$ErrorActionPreference = 'Stop'
function Fail([int]$code) { exit $code }
function NoRedirect([string]$path) {
  $item = Get-Item -LiteralPath $path -Force
  while ($null -ne $item) {
    if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { Fail 21 }
    if ($item -is [IO.FileInfo]) { $item = $item.Directory } else { $item = $item.Parent }
  }
}
function CheckAcl($item, [bool]$directory) {
  $acl = $item.GetAccessControl()
  if ($acl.GetOwner([Security.Principal.SecurityIdentifier]).Value -ne $owner.Value) { Fail 22 }
  if ($directory -and -not $acl.AreAccessRulesProtected) { Fail 22 }
  $rules = @($acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]))
  if ($rules.Count -ne 2 -or @($rules | Where-Object {
    $_.IdentityReference.Value -notin @($owner.Value, $system.Value) -or
    $_.AccessControlType -ne 'Allow' -or $_.FileSystemRights -ne 'FullControl'
  }).Count -ne 0) { Fail 22 }
}
$streams = [Collections.Generic.List[IO.FileStream]]::new()
try {
  $source = [IO.DirectoryInfo]::new($env:LCC_COPY_SOURCE)
  if (-not $source.Exists) { Fail 21 }
  NoRedirect $source.FullName
  $target = [IO.DirectoryInfo]::new([IO.Path]::Combine($source.FullName, 'network-6133'))
  $owner = [Security.Principal.WindowsIdentity]::GetCurrent().User
  $system = [Security.Principal.SecurityIdentifier]::new('S-1-5-18')
  if (-not $target.Exists) {
    # Never repair/take ownership of an existing directory.
    if (Test-Path -LiteralPath $target.FullName) { Fail 21 }
    $acl = [Security.AccessControl.DirectorySecurity]::new()
    $acl.SetOwner($owner)
    $acl.SetAccessRuleProtection($true, $false)
    foreach ($sid in @($owner, $system)) {
      $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
        $sid, 'FullControl', 'ContainerInherit, ObjectInherit', 'None', 'Allow'))
    }
    $target.Create($acl)
    $target.Refresh()
  }
  NoRedirect $target.FullName
  CheckAcl $target $true
  $copies = [Collections.Generic.List[object]]::new()
  foreach ($file in $source.GetFiles('*.json', [IO.SearchOption]::TopDirectoryOnly)) {
    if ($file.BaseName -notmatch '^[\p{L}\p{N}_ -]+$' -or $file.BaseName.Trim() -ne $file.BaseName) { Fail 23 }
    NoRedirect $file.FullName
    # Deny writes and deletion until every preflight and copy has completed.
    $stream = [IO.File]::Open($file.FullName, 'Open', 'Read', 'Read')
    $streams.Add($stream)
    if ($stream.Length -lt 1 -or $stream.Length -gt 1048576) { Fail 23 }
    $bytes = [byte[]]::new([int]$stream.Length)
    $offset = 0
    while ($offset -lt $bytes.Length) {
      $read = $stream.Read($bytes, $offset, $bytes.Length - $offset)
      if ($read -eq 0) { Fail 23 }
      $offset += $read
    }
    $data = [Text.UTF8Encoding]::new($false, $true).GetString($bytes) | ConvertFrom-Json
    $keys = @($data.PSObject.Properties.Name | Sort-Object)
    if (($keys -join ',') -ne 'ciphertext,encryption_algorithm,iv,key_derivation_details,tag,version' -or
        $data.version -ne 1 -or $data.encryption_algorithm -ne 'AES256CBC') { Fail 23 }
    $iv = [Convert]::FromBase64String($data.iv)
    $tag = [Convert]::FromBase64String($data.tag)
    $cipher = [Convert]::FromBase64String($data.ciphertext)
    if ($iv.Length -ne 16 -or $tag.Length -ne 32 -or $cipher.Length -eq 0 -or $cipher.Length % 16 -ne 0) { Fail 23 }
    $details = @($data.key_derivation_details.PSObject.Properties.Name)
    if ($details.Count -ne 1 -or $details[0] -notin @('Argon2', 'SLIP0021')) { Fail 23 }
    $derivation = $data.key_derivation_details.($details[0])
    $fields = @($derivation.PSObject.Properties.Name | Sort-Object) -join ','
    if ($details[0] -eq 'Argon2') {
      if ($fields -ne 'params,salt_aes,salt_hmac') { Fail 23 }
      $params = $derivation.params
      if ((@($params.PSObject.Properties.Name | Sort-Object) -join ',') -ne
          'algorithm,m_cost,output_len,p_cost,t_cost,version') { Fail 23 }
      if ($params.algorithm -cne 'argon2id' -or $params.version -ne 19 -or $params.output_len -ne 32) { Fail 23 }
      foreach ($field in @('m_cost','p_cost','t_cost')) {
        if ($params.$field -isnot [int] -and $params.$field -isnot [long]) { Fail 23 }
        if ($params.$field -le 0) { Fail 23 }
      }
      foreach ($salt in @($derivation.salt_aes, $derivation.salt_hmac)) {
        # Argon2 SaltString uses unpadded standard base64.
        if ($salt -isnot [string] -or $salt -cnotmatch '^[A-Za-z0-9+/]{8,86}={0,2}$') { Fail 23 }
      }
    } else {
      if ($fields -ne 'authentication_path,encryption_path' -or
          $derivation.authentication_path -isnot [string] -or
          $derivation.encryption_path -isnot [string]) { Fail 23 }
    }
    $destination = [IO.FileInfo]::new([IO.Path]::Combine($target.FullName, $file.Name))
    if (Test-Path -LiteralPath $destination.FullName) {
      NoRedirect $destination.FullName
      if (-not $destination.Exists) { Fail 21 }
      CheckAcl $destination $false
      $existing = [IO.File]::ReadAllBytes($destination.FullName)
      if ([Convert]::ToBase64String($existing) -cne [Convert]::ToBase64String($bytes)) { Fail 24 }
    } else {
      $copies.Add(@{ Destination = $destination.FullName; Bytes = $bytes })
    }
  }
  foreach ($copy in $copies) {
    NoRedirect $target.FullName
    CheckAcl $target $true
    $temporary = [IO.Path]::Combine($target.FullName, [Guid]::NewGuid().ToString() + '.copying')
    try {
      # Set the owner at creation even when an elevated token defaults to Administrators.
      $fileAcl = [Security.AccessControl.FileSecurity]::new()
      $fileAcl.SetOwner($owner)
      $fileAcl.SetAccessRuleProtection($true, $false)
      foreach ($sid in @($owner, $system)) {
        $fileAcl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($sid, 'FullControl', 'Allow'))
      }
      $output = [IO.FileStream]::new($temporary, [IO.FileMode]::CreateNew,
        [Security.AccessControl.FileSystemRights]::FullControl, [IO.FileShare]::None,
        4096, [IO.FileOptions]::None, $fileAcl)
      try { $output.Write($copy.Bytes, 0, $copy.Bytes.Length); $output.Flush($true) } finally { $output.Dispose() }
      CheckAcl ([IO.FileInfo]::new($temporary)) $false
      # Atomic same-volume rename; File.Move refuses an existing destination.
      [IO.File]::Move($temporary, $copy.Destination)
    } finally {
      if ([IO.File]::Exists($temporary)) { [IO.File]::Delete($temporary) }
    }
  }
} catch { exit 25 } finally {
  foreach ($stream in $streams) { $stream.Dispose() }
}
''';
