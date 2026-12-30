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

String _modeLabel(AppLocalizations l10n, PlaybackMode mode) => switch (mode) {
  PlaybackMode.smartShuffle => l10n.smartShuffle,
  PlaybackMode.shuffle => l10n.shuffle,
  PlaybackMode.sorted => l10n.sorted,
};

String _sortLabel(AppLocalizations l10n, PhotoSort sort) => switch (sort) {
  PhotoSort.fileName => l10n.sortFileName,
  PhotoSort.folderAndName => l10n.sortFolderAndName,
  PhotoSort.fileType => l10n.sortFileType,
  PhotoSort.modified => l10n.smartShuffleModified,
  PhotoSort.firstSeen => l10n.smartShuffleAdded,
};

Widget _dropdown<T extends Object>({
  required String label,
  required T value,
  required List<T> options,
  required String Function(T) format,
  required ValueChanged<T> onChanged,
}) => DropdownButtonFormField<T>(
  key: ValueKey(value),
  initialValue: value,
  decoration: InputDecoration(labelText: label, isDense: true),
  isExpanded: true,
  items: [
    for (final option in options)
      DropdownMenuItem(
        value: option,
        child: Text(format(option), overflow: TextOverflow.ellipsis),
      ),
  ],
  onChanged: (next) {
    if (next != null) onChanged(next);
  },
);

class SmartShuffleSettings extends StatelessWidget {
  const SmartShuffleSettings({
    super.key,
    required this.mode,
    required this.value,
    required this.photoSort,
    required this.sortDescending,
    required this.onChanged,
  });

  final PlaybackMode mode;
  final SmartShuffle value;
  final PhotoSort photoSort;
  final bool sortDescending;
  final void Function(PlaybackMode, SmartShuffle, PhotoSort, bool) onChanged;

  Future<void> _preview(BuildContext context) async {
    var draftMode = mode;
    var draft = value;
    var draftSort = photoSort;
    var draftDescending = sortDescending;
    final applied = await showDialog<bool>(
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
                    direction: MediaQuery.sizeOf(context).width < 480
                        ? Axis.vertical
                        : Axis.horizontal,
                    segments: [
                      for (final option in PlaybackMode.values)
                        ButtonSegment(
                          value: option,
                          label: Text(_modeLabel(l10n, option)),
                        ),
                    ],
                    selected: {draftMode},
                    onSelectionChanged: (selected) =>
                        setState(() => draftMode = selected.single),
                  ),
                  const SizedBox(height: 12),
                  if (draftMode == PlaybackMode.shuffle)
                    Text(l10n.shuffleExplanation)
                  else if (draftMode == PlaybackMode.sorted) ...[
                    _dropdown<PhotoSort>(
                      label: l10n.sortBy,
                      value: draftSort,
                      options: PhotoSort.values,
                      format: (sort) => _sortLabel(l10n, sort),
                      onChanged: (sort) => setState(() => draftSort = sort),
                    ),
                    const SizedBox(height: 12),
                    _dropdown<bool>(
                      label: l10n.sortDirection,
                      value: draftDescending,
                      options: const [false, true],
                      format: (descending) =>
                          descending ? l10n.descending : l10n.ascending,
                      onChanged: (descending) =>
                          setState(() => draftDescending = descending),
                    ),
                  ] else ...[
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
                onPressed: () => Navigator.pop(context, true),
                child: Text(l10n.apply),
              ),
            ],
          );
        },
      ),
    );
    if (context.mounted && applied == true) {
      onChanged(draftMode, draft, draftSort, draftDescending);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return ListTile(
      leading: Icon(mode == PlaybackMode.sorted ? Icons.sort : Icons.shuffle),
      title: Text(_modeLabel(l10n, mode)),
      subtitle: switch (mode) {
        PlaybackMode.smartShuffle => Text(
          '${value.strength}× · ${_interval(l10n, value.durationDays)} · ${_basis(l10n, value.timeBasis)}',
        ),
        PlaybackMode.shuffle => null,
        PlaybackMode.sorted => Text(
          '${_sortLabel(l10n, photoSort)} · ${sortDescending ? l10n.descending : l10n.ascending}',
        ),
      },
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
        _dropdown<ShuffleTimeBasis>(
          label: l10n.smartShuffleBasis,
          value: value.timeBasis,
          options: ShuffleTimeBasis.values,
          format: (basis) => _basis(l10n, basis),
          onChanged: (basis) => onChanged(value.copyWith(timeBasis: basis)),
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
