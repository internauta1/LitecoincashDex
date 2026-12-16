# Build Windows from source

Use Flutter 3.41.4 and Visual Studio 2022 with the C++ desktop workload. Resolve
dependencies with the committed lockfile, not a new version selection.
`pubspec_overrides.yaml` points to vendored SDK packages and the reviewed local
WebView plugin. SDK build transformers have been removed from the Flutter asset
pipeline: builds cannot replace the engine, metadata, icons or source commits.
Coin/seed assets in the SDK are pinned source inputs; current market/RPC services
remain ordinary runtime network services, not build-time fetches.

Use the exact pinned engines from the verified v0.1.9 Windows ZIP. The build leaves both engines and the application closed.

```powershell
./tool/windows/build.ps1 -Mode Production -KdfFile 'C:\build-inputs\mm2_lccnext_8762.exe' -GleecKdfFile 'C:\build-inputs\kdf_lccnext_6133.exe'
```

If both hash-verified engines are already cached under `artifacts/kdf/windows/`,
both engine file arguments can be omitted. The cache is ignored by Git. The lockfile
is tracked. No KDF is stored in SDK platform `bin` directories.

For a disconnected build, pre-populate a Dart Pub cache with the exact locked
versions and a native dependency cache containing `packages/` (NuGet packages)
and `extracted/firebase_cpp_sdk_windows/` (Firebase C++ SDK 12.7.0):

```powershell
./tool/windows/build.ps1 -Mode Production -Offline -KdfFile 'C:\build-inputs\mm2_lccnext_8762.exe' -GleecKdfFile 'C:\build-inputs\kdf_lccnext_6133.exe' -NativeDependencyCache 'C:\build-inputs\windows-native'
```

Only native SDK headers/libraries and package archives are consumed from this
cache. No previous application DLLs, AOT files or runner binaries are copied.
The same source also supports ordinary online native dependency acquisition.
A successful cache-assisted clean checkout does not prove all online download
endpoints remain available; GitHub Actions execution is verified separately.

Production output uses local RPC ports 17883 and 17884 and the dedicated production mutex/engine name.
Validation uses the isolated runner, RPC 17993, disposable profile and a trading
block. The two modes must not be mixed in the same distributed folder. Use separate clean checkouts for production and validation; the build refuses
to mix engine modes or rebuild an output containing a running process. Verify
each complete package manifest.

The build does not sign or install the application. The original upstream update service remains disabled.

## Portable updates

The production script uses the Windows .NET Framework 4.8 compiler to build `LccUpdate.exe` and embeds its SHA-256 in the Flutter application. Keep that exact helper with its matching application. Validation and manual test profiles do not enable updating.

In the portable ZIP, include the helper beside the runner and cover it in `HASHES.json`. Preserve the production `BUILD_INFO.json` and both engine hashes. Use the filename `LitecoinCashDEXNext-vX.Y.Z-Windows-x64.zip` and exactly one line with its SHA-256, two spaces and its filename in `SHA256SUMS`. Publish both as release assets. Before publishing, run the following command using the actual ZIP path and digest.

```powershell
python tool/windows/check_update_package.py $zipPath $expectedSHA256
```

The check compiles the installer validation code and extracts into temporary storage. It does not launch any package executable. Checksums rely on the release repository. Protect the repository and release permissions accordingly.
