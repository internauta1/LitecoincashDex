import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:web_dex/model/swap.dart';
import 'package:web_dex/views/dex/entity_details/trading_progress_status.dart';

class _Context extends Mock implements BuildContext {}

void main() {
  for (final makerCoin in ['LCC', 'LCC-segwit']) {
    test(
      'Taker confirmation timeout followed by Finished stays failed for $makerCoin',
      () {
        const timeout = 'MakerPaymentWaitConfirmFailed';
        final events = [
          'Started',
          'Negotiated',
          'TakerFeeSent',
          'MakerPaymentReceived',
          'MakerPaymentWaitConfirmStarted',
          timeout,
          'Finished',
        ];
        final swap = Swap.fromJson({
          'uuid': 'synthetic',
          'type': 'Taker',
          'maker_coin': makerCoin,
          'taker_coin': 'LTC-segwit',
          'success_events': [
            'Started',
            'Negotiated',
            'TakerPaymentSent',
            'Finished',
          ],
          'error_events': [timeout],
          'events': [
            for (final (i, name) in events.indexed)
              {
                'timestamp': 1000 * i,
                'event': {'type': name},
              },
          ],
        });
        expect(swap.isTaker, isTrue);
        expect(swap.isFailed, isTrue);
        expect(swap.isSuccessful, isFalse);
        expect(
          swap.events.any((e) => e.event.type == 'TakerPaymentSent'),
          isFalse,
        );
        final indicator = SwapProgressStatus(
          progress: 100,
          isFailed: swap.isFailed,
        );
        expect(
          indicator.build(_Context()).key,
          isNot(const Key('swap-status-success')),
        );
      },
    );
  }
}
