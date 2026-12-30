import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../domain/models/playback_mode.dart';
import '../../domain/models/smart_shuffle.dart';
import '../../l10n/app_localizations.dart';

String _interval(AppLocalizations l10n, int days) => switch (days) {
  7 || 14 || 21 => l10n.smartShuffleWeeks(days ~/ 7),
  365 || 730 => l10n.smartShuffleYears(days ~/ 365),
  _ => l10n.smartShuffleDays(days),
};

String _basis(AppLocalizations l10n, ShuffleTimeBasis basis) => switch (basis) {
  ShuffleTimeBasis.firstSeen => l10n.smartShuffleAdded,
  ShuffleTimeBasis.modified => l10n.smartShuffleModified,
};

class SmartShuffleSettings extends StatelessWidget {
  const SmartShuffleSettings({
    super.key,
    required this.mode,
    required this.value,
    required this.onChanged,
  });

  final PlaybackMode mode;
  final SmartShuffle value;
  final void Function(PlaybackMode, SmartShuffle) onChanged;

  Future<void> _preview(BuildContext context) async {
    var draftMode = mode;
    var draft = value;
    final result = await showDialog<(PlaybackMode, SmartShuffle)>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) {
          final l10n = AppLocalizations.of(context)!;
          return AlertDialog(
            insetPadding: const EdgeInsets.all(16),
            scrollable: true,
            title: Text(l10n.playbackMode),
            content: SizedBox(
              width: 440,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  SegmentedButton<PlaybackMode>(
                    segments: [
                      ButtonSegment(
                        value: PlaybackMode.smartShuffle,
                        label: Text(l10n.smartShuffle),
                      ),
                      ButtonSegment(
                        value: PlaybackMode.shuffle,
                        label: Text(l10n.shuffle),
                      ),
                    ],
                    selected: {draftMode},
                    onSelectionChanged: (selected) =>
                        setState(() => draftMode = selected.single),
                  ),
                  const SizedBox(height: 12),
                  if (draftMode == PlaybackMode.shuffle)
                    Text(l10n.shuffleExplanation)
                  else ...[
                    Text(l10n.smartShuffleExplanation),
                    const SizedBox(height: 16),
                    _Controls(
                      value: draft,
                      onChanged: (next) => setState(() => draft = next),
                    ),
                    _WeightTable(draft),
                    const SizedBox(height: 12),
                    Text(l10n.smartShuffleWeightHint),
                    TextButton(
                      onPressed: () =>
                          setState(() => draft = const SmartShuffle()),
                      child: Text(l10n.resetDefaults),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(l10n.cancel),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, (draftMode, draft)),
                child: Text(l10n.apply),
              ),
            ],
          );
        },
      ),
    );
    if (context.mounted && result != null) onChanged(result.$1, result.$2);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return ListTile(
      leading: const Icon(Icons.shuffle),
      title: Text(
        mode == PlaybackMode.smartShuffle ? l10n.smartShuffle : l10n.shuffle,
      ),
      subtitle: mode == PlaybackMode.smartShuffle
          ? Text(
              '${value.strength}× · ${_interval(l10n, value.durationDays)} · ${_basis(l10n, value.timeBasis)}',
            )
          : null,
      trailing: const Icon(Icons.info_outline),
      onTap: () => _preview(context),
    );
  }
}

class _Controls extends StatelessWidget {
  const _Controls({required this.value, required this.onChanged});

  final SmartShuffle value;
  final ValueChanged<SmartShuffle> onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    Widget slider(
      String title,
      List<int> options,
      int current,
      String Function(int) format,
      ValueChanged<int> update,
    ) {
      final divisions = options.length - 1;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ExcludeSemantics(
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              spacing: 8,
              children: [
                Text(title),
                Text(
                  format(current),
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
              ],
            ),
          ),
          Semantics(
            label: title,
            child: Slider(
              value: options.indexOf(current).toDouble(),
              max: divisions.toDouble(),
              divisions: divisions,
              semanticFormatterCallback: (index) =>
                  format(options[index.round()]),
              onChanged: (index) => update(options[index.round()]),
            ),
          ),
        ],
      );
    }

    return Column(
      children: [
        DropdownButtonFormField<ShuffleTimeBasis>(
          key: ValueKey(value.timeBasis),
          initialValue: value.timeBasis,
          decoration: InputDecoration(
            labelText: l10n.smartShuffleBasis,
            isDense: true,
          ),
          isExpanded: true,
          items: [
            for (final basis in ShuffleTimeBasis.values)
              DropdownMenuItem(
                value: basis,
                child: Text(
                  _basis(l10n, basis),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
          ],
          onChanged: (basis) {
            if (basis != null) onChanged(value.copyWith(timeBasis: basis));
          },
        ),
        const SizedBox(height: 12),
        slider(
          l10n.smartShuffleStrength,
          SmartShuffle.strengths,
          value.strength,
          (strength) => '$strength×',
          (strength) => onChanged(value.copyWith(strength: strength)),
        ),
        slider(
          l10n.smartShuffleDuration,
          SmartShuffle.durations,
          value.durationDays,
          (days) => _interval(l10n, days),
          (days) => onChanged(value.copyWith(durationDays: days)),
        ),
      ],
    );
  }
}

class _WeightTable extends StatelessWidget {
  const _WeightTable(this.value);
  final SmartShuffle value;
  static const _ages = [0, 1, 3, 7, 14, 21, 30, 60, 90, 180, 365, 730];

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final format = NumberFormat('0.##', l10n.localeName);
    final maximum = value.weightAt(0);
    return Column(
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                value.timeBasis == ShuffleTimeBasis.firstSeen
                    ? l10n.smartShuffleTimeSinceAdded
                    : l10n.smartShuffleTimeSinceModified,
              ),
            ),
            Expanded(
              child: Text(l10n.smartShuffleWeight, textAlign: TextAlign.end),
            ),
          ],
        ),
        const Divider(),
        for (final days in _ages)
          Builder(
            builder: (context) {
              final weight = value.weightAt(days.toDouble());
              return MergeSemantics(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    children: [
                      Expanded(child: Text(_interval(l10n, days))),
                      Expanded(
                        child: ExcludeSemantics(
                          child: LinearProgressIndicator(
                            value: weight / maximum,
                            minHeight: 8,
                          ),
                        ),
                      ),
                      Expanded(
                        child: Text(
                          '${format.format(weight)}×',
                          textAlign: TextAlign.end,
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
      ],
    );
  }
}
