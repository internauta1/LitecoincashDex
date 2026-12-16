param(
  [ValidateSet('Production','Validation','Manual')][string]$Mode='Production',
  [string]$KdfFile,
  [string]$KdfUrl,
  [string]$GleecKdfFile,
  [string]$GleecKdfUrl,
  [string]$NativeDependencyCache,
  [switch]$Offline
)
$ErrorActionPreference='Stop'
$root=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
if(-not $env:OS -or $env:OS -ne 'Windows_NT'){throw 'This release build supports Windows only'}
if($GleecKdfFile -and $GleecKdfUrl){throw 'Select one explicit 6133 KDF source'}
if($KdfFile -and $KdfUrl){throw 'Select one explicit KDF source'}
$oldOffline=$env:LCC_NEXT_OFFLINE_BUILD
$oldFirebaseCache=$env:LCC_NEXT_FIREBASE_SDK_DIR
Push-Location $root
try {
  $output=Join-Path $root 'build/windows/x64/runner/Release'
  $otherEngine=if($Mode -ne 'Production'){'mm2_lccnext_8762.exe'}else{'mm2_lccnext_isolated.exe'}
  if(Test-Path -LiteralPath (Join-Path $output $otherEngine)){
    throw 'Artifacts for the other mode are present. Preserve them and use a separate clean checkout.'
  }
  $running=@(Get-CimInstance Win32_Process -Property ExecutablePath | Where-Object {
    $_.ExecutablePath -and $_.ExecutablePath.StartsWith($output+'\',[StringComparison]::OrdinalIgnoreCase)
  })
  if($running.Count){throw 'Build output is in use; do not rebuild a running wallet or engine'}
  $env:FLUTTER_SUPPRESS_ANALYTICS='true';$env:CI='true'
  $flutter=Get-Command flutter -ErrorAction Stop
  $version=(& $flutter.Source --version --machine | Out-String | ConvertFrom-Json)
  if($version.flutterVersion -cne '3.41.4'){throw 'Flutter 3.41.4 is required'}
  & python (Join-Path $PSScriptRoot 'verify_sources.py')
  if($LASTEXITCODE -ne 0){throw 'Vendored SDK source verification failed'}
  if($KdfFile){& python (Join-Path $PSScriptRoot 'prepare_kdf.py') --file $KdfFile}
  elseif($KdfUrl){& python (Join-Path $PSScriptRoot 'prepare_kdf.py') --url $KdfUrl}
  else{& python (Join-Path $PSScriptRoot 'prepare_kdf.py')}
  if($LASTEXITCODE -ne 0){throw 'Exact approved KDF must be provisioned before building'}
  $gleecArgs = @('--network','6133')
  if ($GleecKdfFile) { $gleecArgs += @('--file',$GleecKdfFile) }
  elseif ($GleecKdfUrl) { $gleecArgs += @('--url',$GleecKdfUrl) }
  & python (Join-Path $PSScriptRoot 'prepare_kdf.py') @gleecArgs
  if ($LASTEXITCODE) { throw '6133 engine verification failed' }
  $lock=Join-Path $root 'pubspec.lock';$before=(Get-FileHash $lock).Hash
  $arguments=@('pub','get','--enforce-lockfile');if($Offline){$arguments+='--offline'}
  & $flutter.Source @arguments
  if($LASTEXITCODE -ne 0 -or (Get-FileHash $lock).Hash -cne $before){throw 'Locked dependency resolution failed'}
  if($Offline){
    if(-not $NativeDependencyCache){throw 'Offline builds require an explicit native dependency cache'}
    $cache=(Resolve-Path -LiteralPath $NativeDependencyCache).Path
    $build=Join-Path $root 'build/windows/x64'
    $null=New-Item -ItemType Directory -Path (Join-Path $build 'packages') -Force
    foreach($name in @('Microsoft.Web.WebView2','Microsoft.Windows.CppWinRT.2.0.220418.1',
      'Microsoft.Windows.ImplementationLibrary','Microsoft.Windows.ImplementationLibrary.1.0.220201.1','nlohmann.json')){
      $cachedPackage=Join-Path $cache ('packages/'+$name);$output=Join-Path $build ('packages/'+$name)
      if(-not(Test-Path -LiteralPath $cachedPackage -PathType Container)){throw "Missing native dependency: $name"}
      if(-not(Test-Path -LiteralPath $output)){Copy-Item -LiteralPath $cachedPackage -Destination $output -Recurse}
    }
    # Native SDK dependency cache only: CMake reads headers/libraries in place.
    # Never copy a previous wallet build or any application DLL/AOT output.
    $env:LCC_NEXT_FIREBASE_SDK_DIR=Join-Path $cache 'extracted/firebase_cpp_sdk_windows'
    if(-not(Test-Path -LiteralPath $env:LCC_NEXT_FIREBASE_SDK_DIR -PathType Container)){
      throw 'Firebase 12.7.0 native dependency cache missing'
    }
    $env:LCC_NEXT_OFFLINE_BUILD='1'
  }else{$env:LCC_NEXT_OFFLINE_BUILD=$null}
  $arguments=@('build','windows','--release','--no-pub',
    '--dart-define=LCC_NEXT_WINDOWS_8762=true','--dart-define=GEO_BLOCK=disabled')
  if($Mode -eq 'Manual'){
    $arguments+=@('--target=lib/main_private_manual.dart','--dart-define=LCC_NEXT_ISOLATED=true',
      '--dart-define=LCC_NEXT_PRIVATE_MANUAL_TEST=true','--dart-define=LCC_NEXT_DUAL_MANUAL=true',
      '--dart-define=LCC_NEXT_TEST_RPC_PORT=17993',
      '--dart-define=LCC_NEXT_TEST_ROOT=E:\codex\LitecoinCashDEX-Next\.private-testing\preview6-manual-hd')
  }elseif($Mode -eq 'Validation'){
    $arguments+=@('--target=lib/main_isolated.dart','--dart-define=LCC_NEXT_ISOLATED=true',
      '--dart-define=LCC_NEXT_WALLET_ONLY_TEST=true','--dart-define=LCC_NEXT_FULL_TEST=false',
      '--dart-define=LCC_NEXT_LEGACY_KDF_TEST=true','--dart-define=LCC_NEXT_TEST_RPC_PORT=17993',
      '--dart-define=LCC_NEXT_SSE_DIAGNOSTICS=true',
      '--dart-define=LCC_NEXT_TEST_ROOT=E:\codex\LitecoinCashDEX-Next\.isolated-testing\mission-20261103')
  }else{$arguments+=@('--target=lib/main.dart','--dart-define=LCC_NEXT_DUAL_NETWORK=true','--dart-define=LCC_NEXT_VERIFIED_TOKEN_PAYMENTS=true','--dart-define=LCC_NEXT_ORIGINAL_BOT=true')}
  if($Mode -eq 'Production'){
    $updater=[IO.Path]::GetFullPath((Join-Path $root 'build/windows/LccUpdate.exe'))
    $null=New-Item -ItemType Directory -Force -Path (Split-Path $updater)
    & "$env:SystemRoot\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo /target:winexe /platform:x64 /optimize+ /warnaserror+ /r:System.IO.Compression.dll /r:System.Runtime.Serialization.dll /r:System.Windows.Forms.dll "/out:$updater" "$PSScriptRoot\PortableInstaller.cs"
    if($LASTEXITCODE -ne 0){throw 'Could not build the Windows updater'}
    $arguments+="--dart-define=LCC_NEXT_INSTALLER_SHA256=$((Get-FileHash $updater).Hash)"
  }
  & $flutter.Source @arguments
  if($LASTEXITCODE -ne 0){throw 'Windows Release compilation failed'}
  if($Mode -eq 'Production'){
    Copy-Item -LiteralPath $updater -Destination (Join-Path $root 'build/windows/x64/runner/Release/LccUpdate.exe')
  }
  & python (Join-Path $PSScriptRoot 'verify_sources.py')
  if($LASTEXITCODE -ne 0){throw 'Build changed the reviewed SDK/static assets'}
  $output=Join-Path $root 'build/windows/x64/runner/Release'
  $engine=if($Mode -ne 'Production'){'mm2_lccnext_isolated.exe'}else{'mm2_lccnext_8762.exe'}
  if((Get-FileHash (Join-Path $output $engine)).Hash -cne '032FB85A978C65DFB4C838D2B3C38FF9819EB734781628467D39364B9E3C347D'){
    throw 'Packaged KDF mismatch'
  }
  $secondaryEngine=if($Mode -eq 'Production'){'kdf_lccnext_6133.exe'}else{'kdf_lccnext_6133_isolated.exe'}
  if ((Get-FileHash (Join-Path $output $secondaryEngine)).Hash -cne 'F1F59F41FFDF89B2ECB99D489B18DE1B6D79E1BA718B7E4ECE1236921A777CB5') {
    throw 'Packaged 6133 KDF mismatch'
  }
  [pscustomobject]@{secondaryNetid=6133;readOnlyProbeRpc=17994;mode=$Mode;netid=8762;rpc=$(if($Mode -ne 'Production'){17993}else{17883});
    guiStarted=$false;kdfStarted=$false;output=$output} | ConvertTo-Json
}finally{$env:LCC_NEXT_OFFLINE_BUILD=$oldOffline;$env:LCC_NEXT_FIREBASE_SDK_DIR=$oldFirebaseCache;Pop-Location}
