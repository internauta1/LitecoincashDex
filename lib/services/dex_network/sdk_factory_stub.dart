import 'package:komodo_defi_sdk/komodo_defi_sdk.dart';

KomodoDefiSdk createTradingSdk({
  required KomodoDefiSdkConfig config,
  required void Function(String) onLog,
}) => KomodoDefiSdk(config: config, onLog: onLog);
