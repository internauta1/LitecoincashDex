Current public behaviour is documented in [Windows Preview 6](releases/v0.1.2-preview.6.md). The following is the earlier single-session design record.

# Preview 6 network-scoped trading integration (development)

Windows only. Default remains netid 8762 and the pinned original executable. Netid 6133 uses the pinned GLEEC d56a7bc executable; Reloaded is not selected by this integration.

The existing SDK, coin managers, Maker/Taker form, fee/preimage requests, order lists and validators share a single active engine. The selector now changes that transport rather than displaying a separate read-only form. Switching requires signed-out state; no password is retained for automatic relogin. A start or write operation in flight prevents switching. Old-engine stop acknowledgement and a stopped-state check precede selection of the next engine. Responses crossing a transport generation are rejected. Orderbook subscriptions are reset and fee caches are scoped by generation. Swaps/orders are never copied or cancelled to switch networks.

The 6133 supervisor retains executable SHA-256, protected temporary configuration, loopback-only RPC and connected-socket ownership checks. Database records are stored under a network-6133 directory inside the SDK database root. Wallet selection/authentication continues through the SDK. Only the encrypted wallet envelopes are copied on 6133 startup, after offline verification of the copy policy. Live validation must use only the disposable profile.

The vendored SDK change adds an optional host argument to KomodoDefiSdk.fromFramework and forwards it to bootstrap. Without it, injected-framework authentication would construct a separate host config, potentially using a different RPC password/port. Existing callers retain the previous default. The source manifest updates exactly this SDK file; no KDF source, fee rules or transport guards were modified.

Validation: offline tests cover network routing, stale responses, in-flight writes/startup, unconfirmed shutdown, authenticated switch refusal, same-form UI and retry after warmup failure. Native login, activation, fee presentation, order persistence and close still require the next explicitly approved disposable-profile trial. No real order or swap has been performed and financial compatibility is not yet established.

The existing trading-bot settings have no network namespace. Starting the bot on 6133 is therefore explicitly refused at the transport router until that settings integration is implemented. Manual Maker/Taker remains the scope of this candidate; 8762 bot behavior is unchanged.

## Storage review — 2026-11-21: integration not ready for login

The native build completed and the offline suite passed 336 tests (2 conditional skips, executed separately as applicable). This does not validate wallet reuse.

A subsequent review of the exact GLEEC d56a7bc source confirmed:
- `mnemonics_storage.rs::wallet_file_path` and `read_all_wallet_names` use `ctx.db_root()`.
- `mm_ctx.rs::db_root()` uses the configured `dbdir` directly.
- `mm_ctx.rs::dbdir()` appends the wallet hash under that same root for operational data.

Consequently, pointing 6133 to `.kdf/network-6133` also changes its encrypted-wallet catalogue. The earlier build could not list the existing wallet without an explicit copy policy. Sharing the original root would also share order/swap data; it is not an accepted solution.

The user selected application-managed encrypted copies with unchanged originals. The launcher now calls `prepare6133WalletCopies` before starting 6133. It copies only top-level wallet JSON files matching the upstream encrypted envelope; subdirectories, orders, swaps and unrelated database files are not copied. Ciphertext is copied byte-for-byte, without decryption or a password. The exact c800ea03f and d56a7bc sources both define this envelope with a version field.

The new network root is created with an owner-specific protected DACL (current user and SYSTEM only). Existing directories/files must satisfy ownership/permission checks; permissions on the source are never changed. Reparse points in either path are rejected. Source files are held read-only with writes/deletion denied during preflight and copying. Existing destinations must match exactly; different content fails closed before any new copy is written. New files are written inside the protected directory and renamed without overwrite. Only fixed error categories escape the helper: 21 path, 22 ACL/owner, 23 envelope, 24 conflict, 25 I/O/protection failure. Filesystem/process exceptions are also sanitized.

There is no bidirectional synchronization. A later password/envelope change in 8762 causes a conflict, not an automatic overwrite of the 6133 copy. Deleting a wallet or changing its password through 6133 is refused for this preview to prevent silent divergence. Recovery of a conflict requires a separate reviewed action; this implementation never deletes a conflicting copy. Newly created 6133 wallets are not exported back to 8762. Starting the 6133 trading bot is still unavailable; manual Maker/Taker is the current scope.

No real wallet files were opened, copied or modified during development. Eight Windows synthetic filesystem tests verify original preservation, idempotence, conflicts, source changes, invalid content, unrelated operational data, unsafe permissions and junction rejection. Thirteen router tests verify network/session routing and guards, including the copied-wallet management refusal. The focused run passed all 21 tests. Full-suite and native build results are recorded separately. Earlier read-only market tests remain valid; they do not cover this new authenticated integration.

Primary source:
https://github.com/GLEECBTC/komodo-defi-framework/blob/d56a7bc/mm2src/mm2_main/src/lp_wallet/mnemonics_storage.rs
https://github.com/GLEECBTC/komodo-defi-framework/blob/d56a7bc/mm2src/mm2_core/src/mm_ctx.rs

Envelope sources:
https://github.com/GLEECBTC/komodo-defi-framework/blob/c800ea03f/mm2src/crypto/src/encrypt.rs
https://github.com/GLEECBTC/komodo-defi-framework/blob/d56a7bc/mm2src/crypto/src/encrypt.rs


## Offline verification of encrypted copy

- Full Flutter suite: 345 passed, 2 conditional skips. Log: `build/preview6-provision/encrypted-copy-full-suite.txt`.
- After explicitly setting file owner/DACL at creation (including elevated-token defaults), the final focused suite passed all 21 tests. Log: `encrypted-copy-final-tests.txt`.
- Windows token in this run was not elevated. An elevated live execution and foreign-owner refusal requiring administrator setup were not exercised; do not infer them from a passing conditional test.
- 13 synthetic KDF provisioning/identity tests passed (`encrypted-copy-kdf-contract.txt`).
- Static analysis: no errors or warnings; 10 informational findings about existing integration brace style/internal SDK imports. No suppression added.
- Git whitespace check passes when Windows CRLF is recognized (`core.whitespace=cr-at-eol`).

## Next approved disposable-profile trial

No live authenticated 6133 session has yet been tested. After a separate network-test approval, use the isolated profile and RPC 17993, with one engine active at a time and trading blocked. Check 8762 market, log out, select 6133, confirm the same copied wallet appears, log in, check coin activation/balances and Maker/Taker fee/error presentation without submitting anything. Log out before returning to 8762, verify the original wallet remains available, and close normally with process/port checks. Do not claim financial compatibility from zero-balance checks. Reloaded is not part of this candidate.

## Parallel Windows validation candidate — 21 November 2026

The latest isolated wallet-only Windows build uses separate supervisors, credentials and ports. 8762 owns wallet authentication and SSE on 17993. The 6133 market runs on 17994 with its own database. Public market startup uses a separate anonymous directory. Existing-wallet sign-in supplies the same transient login parameters to the two engines. Registration/import is never replayed. Logout requests shutdown from both supervisors. Switching the market does not stop either engine or sign the user out. For 6133 the book uses polling; wallet SSE remains attached to 8762. Late replies and previously displayed orders/swaps are discarded on selection change. A subset of coin activation calls is mirrored; secondary activation and fees need native verification.

These changes apply to the isolated validation build. The previous single-active-engine implementation is still used outside that configuration. Do not distribute it as simultaneous trading. The fixture test starts with 4,993 integer units, reserves 3,001 in the first simulated market, refuses a second commitment that exceeds the remainder by its fee, and fills two simulated orders into separate histories. Its mock balance ledger does not protect production funds. Financial submissions remain disabled in this candidate. The two upstream SetPriceReq structures do not expose a UTXO selector. Safe live concurrent execution still needs an enforceable funding policy for independent signers, including fees, conflicting UTXOs or account nonces and recovery after restart. No signed transaction, real swap or concurrent live trade was tested.

References for the Maker request:
https://github.com/GLEECBTC/komodo-defi-framework/blob/c800ea03f/mm2src/mm2_main/src/lp_ordermatch.rs
https://github.com/GLEECBTC/komodo-defi-framework/blob/d56a7bc/mm2src/mm2_main/src/lp_ordermatch.rs

