# Windows KDF payment validation candidate

The two patches apply to the unmodified source archives shipped with the v0.1.6 release. Each changes only the placement of the existing ERC-20 amount check in mm2src/coins/eth.rs. The existing reward adjustment, native-value check and fee rules remain in force. The patches are specific to their respective source versions.

| Network | Base commit | Official source ZIP SHA-256 | Compiler |
| --- | --- | --- | --- |
| 8762 | c800ea03f12dab33d2dc04a1d858ee6da111203f | 23CC343B46DA529C14EBBBC2D38D10F2BDD39C9718A16AA9629A3D174AC9EE20 | nightly-2023-06-01 (MSVC x64) |
| 6133 | d56a7bc5028f10b9c1bb8370bb2ee16444796a23 | E2A0FD2147EDC77C24EE4D03215DE37EB07351682ECF16EF7E43462243A979AF | 1.94.1 (MSVC x64), e408947bfd200af42db322daf0fadfe7e26d3bd1 |

Apply the matching unified diff from the source root, preserving the original line endings. On Windows, put protoc and CMake on PATH. Set KDF_BUILD_TAG to c800ea03f_lcc_4e92e963 or d56a7bc_lcc_228efc10, respectively. Build with the original Cargo.lock using cargo build --locked --release --bin mm2 (8762) or --bin kdf (6133) with the compiler above. The package pins the resulting binaries by hash. The build timestamp is embedded, so a separate build can differ byte-for-byte.

These are modified community builds. Preserve the upstream notices, the complete corresponding sources and the change records. The 8762 notice names Pampex LTD and TillyHK LTD. The 6133 notice names Gleec Holding OÜ.
