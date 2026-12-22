# LitecoinCash DEX Next

Independent community desktop wallet and atomic-swap interface for Litecoin Cash,
derived from Gleec Wallet / Komodo Wallet and the Komodo DeFi SDK.

Project: https://github.com/internauta1/LitecoincashDex

Community: https://litecoincash.com.br/

## Windows v0.1.11

[Published Windows releases and checksums](https://github.com/internauta1/LitecoincashDex/releases) | [Changes and Windows update instructions](docs/releases/v0.1.11.md)

Starting with v0.1.10, use **Settings → General → Check for updates** for future stable releases. Older versions require one manual upgrade.

Verify the archive against SHA256SUMS, extract it into a new folder and run
`litecoincashdexnext.exe`. This community Windows build is unsigned.
Linux and macOS builds are outside the scope of this release.

The wallet uses independent Komodo 8762 and GLEEC 6133 markets. Review the
selected network before trading. The original Trading Bot can submit real
orders after confirmation. Read the [release notes](docs/releases/v0.1.9.md)
before enabling it.

## Windows build

Requirements: Windows x64, Visual Studio 2022 with Desktop development with C++,
CMake/Ninja as installed with the toolchain, Git, Python 3.12 and Flutter **3.41.4**.

Use the tagged source and both engine executables from the verified portable ZIP.

```powershell
git clone --branch v0.1.11 --single-branch https://github.com/internauta1/LitecoincashDex.git
Set-Location LitecoincashDex
./tool/windows/build.ps1 -Mode Production -KdfFile 'C:\build-inputs\mm2_lccnext_8762.exe' -GleecKdfFile 'C:\build-inputs\kdf_lccnext_6133.exe'
```

See [Windows build instructions](docs/BUILD_WINDOWS.md) and [KDF provenance](docs/KDF_PROVENANCE.md).
Production uses local ports 17883 and 17884. The script checks the SDK manifest and both engine hashes and leaves the application closed.

## Verification

```powershell
python -m unittest discover -s tool/windows -p 'test_*.py'
flutter pub get --enforce-lockfile
flutter test --no-pub --dart-define=LCC_NEXT_WINDOWS_8762=true --dart-define=GEO_BLOCK=disabled --dart-define=LCC_NEXT_DUAL_NETWORK=true --dart-define=LCC_NEXT_VERIFIED_TOKEN_PAYMENTS=true --dart-define=LCC_NEXT_ORIGINAL_BOT=true test
```

## Source and licenses

[LICENSE](LICENSE) contains the application GPLv3 license. SDK package notices
and the Apache-2.0 WebView license are retained. See
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md), [VENDORED_SDK.md](VENDORED_SDK.md)
and [KDF provenance](docs/KDF_PROVENANCE.md). The KDF includes its own LEGAL
notices and restrictions; it is not described as licensed solely by the GUI GPL.

Never upload wallets, seeds, private profiles, logs, databases, build caches,
memory dumps or signing keys. See [SECURITY.md](SECURITY.md) and
[CONTRIBUTING.md](CONTRIBUTING.md).
