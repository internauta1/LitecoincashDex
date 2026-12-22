import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

const String mmRpcVersion = '2.0';
// issue https://github.com/flutter/flutter/issues/19462#issuecomment-478284020
final GlobalKey<ScaffoldState> scaffoldKey = GlobalKey<ScaffoldState>();
const double maxScreenWidth = 1273;
const double mainLayoutPadding = 29;
const double appBarHeight = 70;
const int scaleOnInfinitePrecision = 20; // ETH has 18 decimals, so use more
const String allWalletsStorageKey = 'all-wallets';
const String defaultDexCoin = 'LCC';
const String trezorWalletNamePrefix = 'my trezor';
const List<Locale> localeList = [Locale('en')];
const String assetsPath = 'assets';
const String coinsAssetsPath = 'packages/komodo_defi_framework/assets';

final Uri projectWebsiteUrl = Uri.parse('https://litecoincash.com.br/');
final Uri projectCommunityUrl = Uri.parse(
  'https://litecoincash.com.br/comunidade',
);
final Uri telegramCommunityUrl = Uri.parse('https://t.me/litecoincashBrasil');
final Uri redditCommunityUrl = Uri.parse('https://reddit.com/r/LCCofficial');
final Uri twitterCommunityUrl = Uri.parse('https://twitter.com/LitecoinCash');
// Published community channels, not a company support contract.
final Uri discordSupportChannelUrl = projectCommunityUrl;
final Uri discordInviteUrl = Uri.parse('https://discord.com/invite/F2nZXnW');
// No community release feed has been configured or audited for this fork.
// An upstream Gleec release must never replace this distribution.
const bool communityAppUpdatesConfigured = false;

/// Const to define if Bitrefill integration is enabled in the app.
const bool isBitrefillIntegrationEnabled = false;

/// Const to define whether to show trading warning dialogs and notices.
/// This can be used to control the display of trading-related warnings
/// throughout the application.
///
///! You are solely responsible for any losses/damage that may occur due to
///! compliance issues, bugs, or other unforeseen circumstances. Komodo
///! Platform and its legal entities do not condone the use of this app for
///! trading purposes where it is not legally compliant.
const bool kShowTradingWarning = false;

/// Controls whether the HD mode warning banner is shown on the wallet page.
/// TODO: Replace this static flag with conditional visibility once we can
/// determine whether the wallet has previously been used in legacy mode.
const bool kShowHdWalletWarningBanner = false;

const Duration kPerformanceLogInterval = Duration(minutes: 1);

/// Enable debug logging for electrum connections and RPC methods.
/// When enabled, logs detailed information about:
/// - Electrum server connections and connection counts
/// - RPC method calls with durations and responses
/// - Coin activation events and polling mechanisms
/// - Balance and price update polling
const bool kDebugElectrumLogs = false;

/// Temporary failure simulation toggles for testing UI/flows.
/// Guarded by kDebugMode in calling sites.
const bool kSimulateBestOrdersFailure = false;
const double kSimulatedBestOrdersFailureRate = 0.5; // 50%

// This information is here because it is not contextual and is branded.
// Names of their own are not localized. Also, the application is initialized before
// the localization package is initialized.
String get appTitle => const bool.fromEnvironment('LCC_NEXT_DOC_TRIAL')
    ? 'LCC DEX | TESTNET DOC / MARTY | 17993'
    : const bool.fromEnvironment('LCC_NEXT_PRIVATE_MANUAL_TEST')
    ? 'LCC DEX | Private manual test :17993'
    : const bool.fromEnvironment('LCC_NEXT_ISOLATED') &&
          const bool.fromEnvironment('LCC_NEXT_WALLET_ONLY_TEST')
    ? 'LCC DEX | TEST 17993 | Read-only markets'
    : 'LCC DEX | Litecoin Cash DEX';
String get appShortTitle => 'LCC DEX';

Map<String, int> priorityCoinsAbbrMap = {
  // Prefer the project's asset without relabelling other currencies.
  'LCC': 1000,
  'LCC-segwit': 1000,

  // KMD has high priority (Komodo ecosystem)
  'KMD': 900,

  // Top 10 cryptocurrencies by market cap (as of current data)
  // Rank 1: Bitcoin (~$2.21 trillion)
  'BTC': 100,
  'BTC-segwit': 100,

  // Rank 2: Ethereum (~$335 billion)
  'ETH': 90,

  // Rank 3: Tether (~$159 billion)
  'USDT': 80,
  'USDT-ERC20': 80,
  'USDT-PLG20': 80,
  'USDT-BEP20': 80,
  'USDT-TRC20': 80,

  // Rank 4: XRP (~$145 billion)
  'XRP': 70,

  // Rank 5: BNB (~$93 billion)
  'BNB': 60,

  // Rank 6: Solana (~$84 billion)
  'SOL': 50,

  // Rank 7: USD Coin (~$63 billion)
  'USDC': 40,
  'USDC-ERC20': 40,
  'USDC-PLG20': 40,
  'USDC-BEP20': 40,

  // Rank 8: TRON (~$27.5 billion)
  'TRX': 30,

  // Rank 9: Dogecoin (~$27.1 billion)
  'DOGE': 20,

  // Rank 10: Cardano (~$22.3 billion)
  'ADA': 10,

  // Additional coins with higher than default priority
  'LTC-segwit': 5, // Litecoin (popular)
  'LTC': 5,

  // All other coins get default priority (0)
};

/// Priority ticker symbols for unauthenticated users' asset list.
/// These coins will appear first in the order specified here, before other coins.
/// Order matters: coins are displayed in the order they appear in this list.
const List<String> unauthenticatedUserPriorityTickers = [
  'LCC',
  'BTC',
  'KMD',
  'ETH',
  'TRX',
  'BNB',
  'LTC',
  'DASH',
  'ZEC',
  'DOGE',
];

/// List of coins that are excluded from the list of coins displayed on the
/// coin lists (e.g. wallet page, coin selection dropdowns, etc.)
/// TODO: remove this list once zhltc and NFTs are fully supported in the SDK
const Set<String> excludedAssetList = {
  'ADEXBSCT',
  'ADEXBSC',
  'BRC',
  'WID',
  'EPC',
  'CFUN',
  'ENT',
  'PLY',
  'ILNSW-PLG20',
  'FENIX',
  'AWR',
  'BOT',
  'SMTF-v2',
  'SFUSD',

  // NFT v2 coins: https://github.com/GLEECBTC/coins/pull/1061 will be
  // used in the background, so users do not need to see them.
  'NFT_ETH',
  'NFT_AVAX',
  'NFT_BNB',
  'NFT_FTM',
  // Both spellings: the coins config carries NFT_MATIC before the
  // MATIC -> POL rename and NFT_POL after it, and an entry for a coin
  // that does not exist is inert.
  'NFT_MATIC',
  'NFT_POL',
};

/// Some coins returned by the Banxa API are returning errors when attempting
/// to create an order. This is a temporary workaround to filter out those coins
/// until the issue is resolved.
const banxaUnsupportedCoinsList = [
  'APE', // chain not configured for APE
  'AVAX', // avax & bep20 - invalid wallet address error
  'DOT', // bep20 - invalid wallet address error
  'FIL', // bep20 - invalid wallet address error
  'ONE', // invalid wallet address error (one**** (native) format expected)
  'TON', // erc20 - invalid wallet address error
  'TRX', // bep20 - invalid wallet address error
  'XML', // invalid wallet address error
];

const rampUnsupportedCoinsList = [
  'ONE', // invalid wallet address error (one**** format expected)
];

// Assets in wallet-only mode on app level,
// global wallet-only assets are defined in coins config files.
// Current KDFs cannot settle ZEC or ARRR swaps (GLEECBTC/coins#2142).
const temporarilyWalletOnlyAssets = {'ZEC', 'ARRR'};

const List<String> appWalletOnlyAssetList = [
  ...temporarilyWalletOnlyAssets,
  'BET',
  'BOTS',
  'CRYPTO',
  'DEX',
  'HODL',
  'JUMBLR',
  'MGW',
  'MSHARK',
  'PANGEA',
  'REVS',
  'SUPERNET',
];

/// Coins that are enabled by default on restore from seed or registration.
/// This will not affect existing wallets.
/// Reduced to minimize initial connections and resource usage.
List<String> get enabledByDefaultCoins =>
    const bool.fromEnvironment('LCC_NEXT_DOC_TRIAL')
    ? ['DOC', 'MARTY']
    : [
        'LCC-segwit', // Litecoin Cash
        'LTC-segwit', // Litecoin
        'BTC-segwit', // Bitcoin
      ];

const String logsDbName = 'logs';
const String appFolder = 'LitecoinCashDEXNext';

Future<String> get applicationDocumentsDirectory async => kIsWeb
    ? appFolder
    : '${(await getApplicationDocumentsDirectory()).path}/$appFolder';
