import 'package:flutter/material.dart';

class HistoryNotice extends StatelessWidget {
  const HistoryNotice({
    super.key,
    required this.issues,
    required this.retry,
    required this.profit,
    required this.hasResponses,
    this.hasChart = false,
    this.saved = const [],
  });
  final List<String> issues;
  final VoidCallback retry;
  final bool profit;
  final bool hasResponses;
  final bool hasChart;
  final List<String> saved;

  @override
  Widget build(BuildContext context) {
    if (hasChart) {
      return TextButton.icon(
        icon: const Icon(Icons.info_outline, size: 18),
        label: Text(
          saved.isEmpty
              ? 'Partial history - View missing assets'
              : 'Cached history - View details',
        ),
        onPressed: () => showDialog<void>(
          context: context,
          builder: (dialog) => AlertDialog(
            title: Text(
              saved.isEmpty
                  ? 'Excluded from this chart'
                  : 'Historical data coverage',
            ),
            scrollable: true,
            content: Text(
              [
                if (saved.isNotEmpty)
                  'Saved data (up to 24 hours old): ${saved.join(", ")}. These values may be out of date.',
                if (issues.isNotEmpty && saved.isNotEmpty)
                  'Excluded from this chart:',
                ...issues,
              ].join('\n\n'),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialog),
                child: const Text('Close'),
              ),
              TextButton(
                onPressed: () {
                  Navigator.pop(dialog);
                  retry();
                },
                child: const Text('Retry'),
              ),
            ],
          ),
        ),
      );
    }
    final message = !hasResponses
        ? 'History unavailable'
        : profit
        ? 'No realized profit or loss in the available history.'
        : 'No transactions in the available history.';
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              message,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 10),
            if (hasResponses) const Text('Some assets could not be included.'),
            for (final issue in issues)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(issue, textAlign: TextAlign.center),
              ),
            TextButton(onPressed: retry, child: const Text('Retry')),
          ],
        ),
      ),
    );
  }
}
