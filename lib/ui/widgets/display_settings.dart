import 'package:flutter/material.dart';

import '../../domain/interfaces/config_provider.dart';
import '../../domain/models/playback_mode.dart';
import '../../domain/models/slide_background.dart';
import '../../domain/models/smart_shuffle.dart';
import '../../l10n/app_localizations.dart';
import 'settings_layout.dart';
import 'settings_preview.dart';
import 'smart_shuffle_settings.dart';

/// Shared by the overview and both display pages; not persisted on page changes.
class DisplaySettingsDraft {
  DisplaySettingsDraft(ConfigProvider config)
    : duration = config.slideDurationSeconds,
      fade = (config.transitionDurationMs / 1000).clamp(0.5, 5.0),
      background = config.slideBackground,
      mode = config.playbackMode,
      smart = config.smartShuffle,
      sort = config.photoSort,
      descending = config.sortDescending,
      orientation = config.screenOrientation,
      clock = config.showClock,
      twelveHour = config.clock12Hour,
      clockSize = config.clockSize,
      clockPosition = config.clockPosition,
      info = config.showPhotoInfo,
      infoSize = config.photoInfoSize,
      infoPosition = config.photoInfoPosition,
      geocoding = config.geocodingEnabled,
      script = config.useScriptFontForMetadata;

  int duration;
  double fade;
  SlideBackground background;
  PlaybackMode mode;
  SmartShuffle smart;
  PhotoSort sort;
  bool descending;
  String orientation;
  bool clock, twelveHour, info, geocoding, script;
  String clockSize, clockPosition, infoSize, infoPosition;

  void applyTo(ConfigProvider config) {
    config
      ..slideDurationSeconds = duration
      ..transitionDurationMs = (fade * 1000).round()
      ..slideBackground = background
      ..playbackMode = mode
      ..smartShuffle = smart
      ..photoSort = sort
      ..sortDescending = descending
      ..screenOrientation = orientation
      ..showClock = clock
      ..clock12Hour = twelveHour
      ..clockSize = clockSize
      ..clockPosition = clockPosition
      ..showPhotoInfo = info
      ..photoInfoSize = infoSize
      ..photoInfoPosition = infoPosition
      ..geocodingEnabled = geocoding
      ..useScriptFontForMetadata = script;
  }

  String durationLabel(AppLocalizations text) => [
    if (duration >= 60) '${duration ~/ 60} ${text.unitMinutes}',
    if (duration % 60 != 0 || duration == 0)
      '${duration % 60} ${text.unitSeconds}',
  ].join(' ');

  String slideshowSummary(AppLocalizations text) {
    final label = switch (mode) {
      PlaybackMode.smartShuffle => text.smartShuffle,
      PlaybackMode.shuffle => text.shuffle,
      PlaybackMode.sorted => text.sorted,
    };
    return '$label · ${durationLabel(text)}';
  }

  String overlaysSummary(AppLocalizations text) {
    if (!clock && !info) return text.settingsNoOverlays;
    return [
      if (clock) twelveHour ? text.settingsClock12 : text.settingsClock24,
      if (info) geocoding ? text.settingsDateLocation : text.settingsPhotoDate,
    ].join(' · ');
  }

  SettingsPreview preview(AppLocalizations text) => SettingsPreview(
    showClock: clock,
    clock12Hour: twelveHour,
    clockSize: clockSize,
    clockPosition: clockPosition,
    showPhotoInfo: info,
    photoInfoSize: infoSize,
    photoInfoPosition: infoPosition,
    useScriptFont: script,
    geocodingEnabled: geocoding,
    previewLabel: text.settingsPreviewLabel,
  );
}

class SlideshowSettings extends StatelessWidget {
  const SlideshowSettings({
    super.key,
    required this.draft,
    required this.change,
  });
  final DisplaySettingsDraft draft;
  final void Function(VoidCallback edit) change;

  static final _durations = <int>[
    for (var seconds = 5; seconds <= 60; seconds += 5) seconds,
    for (var seconds = 75; seconds <= 180; seconds += 15) seconds,
    for (var minutes = 4; minutes <= 15; minutes++) minutes * 60,
    20 * 60,
    25 * 60,
    30 * 60,
  ];

  @override
  Widget build(BuildContext context) {
    final text = AppLocalizations.of(context)!;
    // Snap only the thumb, not a custom duration loaded from the config.
    var index = 0;
    while (index < _durations.length - 1 &&
        draft.duration - _durations[index] >
            _durations[index + 1] - draft.duration) {
      index++;
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsHeading(text.settingsPlayback),
        SettingsGroup([
          SmartShuffleSettings(
            mode: draft.mode,
            value: draft.smart,
            photoSort: draft.sort,
            sortDescending: draft.descending,
            onChanged: (mode, smart, sort, descending) => change(() {
              draft.mode = mode;
              draft.smart = smart;
              draft.sort = sort;
              draft.descending = descending;
            }),
          ),
          _slider(
            context,
            text.slideDuration,
            draft.durationLabel(text),
            Slider(
              value: index.toDouble(),
              max: _durations.length - 1.0,
              divisions: _durations.length - 1,
              onChanged: (value) =>
                  change(() => draft.duration = _durations[value.round()]),
            ),
          ),
          _slider(
            context,
            text.transitionDuration,
            '${draft.fade.toStringAsFixed(1)} ${text.unitSeconds}',
            Slider(
              value: draft.fade,
              min: 0.5,
              max: 5,
              divisions: 9,
              onChanged: (value) => change(() => draft.fade = value),
            ),
          ),
        ]),
        SettingsHeading(text.settingsAppearance),
        SettingsGroup([
          SwitchListTile(
            title: Text(text.softPhotoBackground),
            subtitle: Text(text.softPhotoBackgroundHint),
            value: draft.background == SlideBackground.softPhoto,
            onChanged: (enabled) => change(
              () => draft.background = enabled
                  ? SlideBackground.softPhoto
                  : SlideBackground.black,
            ),
          ),
          _Choice(
            title: text.screenOrientation,
            value: draft.orientation,
            options: {
              'auto': text.screenOrientationAuto,
              'portraitUp': text.screenOrientationPortraitUp,
              'portraitDown': text.screenOrientationPortraitDown,
              'landscapeLeft': text.screenOrientationLandscapeLeft,
              'landscapeRight': text.screenOrientationLandscapeRight,
            },
            onChanged: (v) => change(() => draft.orientation = v),
          ),
        ]),
      ],
    );
  }

  Widget _slider(
    BuildContext context,
    String title,
    String value,
    Slider slider,
  ) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ExcludeSemantics(
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            spacing: 12,
            children: [
              Text(title, style: Theme.of(context).textTheme.bodyLarge),
              Text(
                value,
                style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                  color: Theme.of(context).colorScheme.primary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
        Semantics(label: title, value: value, child: slider),
      ],
    ),
  );
}

class OverlaySettings extends StatelessWidget {
  const OverlaySettings({super.key, required this.draft, required this.change});
  final DisplaySettingsDraft draft;
  final void Function(VoidCallback edit) change;

  @override
  Widget build(BuildContext context) {
    final text = AppLocalizations.of(context)!;
    final sizes = {
      'small': text.settingsSizeSmall,
      'medium': text.settingsSizeMedium,
      'large': text.settingsSizeLarge,
    };
    final positions = {
      'topLeft': text.settingsTopLeft,
      'topRight': text.settingsTopRight,
      'bottomLeft': text.settingsBottomLeft,
      'bottomRight': text.settingsBottomRight,
    };
    Widget toggle(
      String label,
      bool value,
      ValueChanged<bool> edit, {
      String? hint,
    }) => SwitchListTile(
      title: Text(label),
      subtitle: hint == null ? null : Text(hint),
      value: value,
      onChanged: (next) => change(() => edit(next)),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsHeading(text.sectionClock),
        SettingsGroup([
          toggle(text.showClock, draft.clock, (v) => draft.clock = v),
          if (draft.clock) ...[
            toggle(
              text.clock12Hour,
              draft.twelveHour,
              (v) => draft.twelveHour = v,
            ),
            _Choice(
              title: text.size,
              options: sizes,
              value: draft.clockSize,
              onChanged: (v) => change(() => draft.clockSize = v),
            ),
            _Choice(
              title: text.position,
              options: positions,
              value: draft.clockPosition,
              onChanged: (v) => change(() => draft.clockPosition = v),
            ),
          ],
        ]),
        SettingsHeading(text.sectionPhotoInfo),
        SettingsGroup([
          toggle(text.showPhotoInfo, draft.info, (v) => draft.info = v),
          if (draft.info) ...[
            _Choice(
              title: text.size,
              options: sizes,
              value: draft.infoSize,
              onChanged: (v) => change(() => draft.infoSize = v),
            ),
            _Choice(
              title: text.position,
              options: positions,
              value: draft.infoPosition,
              onChanged: (v) => change(() => draft.infoPosition = v),
            ),
            toggle(text.useScriptFont, draft.script, (v) => draft.script = v),
            toggle(
              text.resolveLocationNames,
              draft.geocoding,
              (v) => draft.geocoding = v,
              hint: text.resolveLocationNamesSubtitle,
            ),
            if (draft.geocoding)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
                child: Text(
                  text.nominatimHint,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
          ],
        ]),
      ],
    );
  }
}

class _Choice extends StatelessWidget {
  const _Choice({
    required this.title,
    required this.options,
    required this.value,
    required this.onChanged,
  });
  final String title, value;
  final Map<String, String> options;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) => ListTile(
    title: Wrap(
      alignment: WrapAlignment.spaceBetween,
      spacing: 12,
      children: [
        Text(title),
        Text(
          options[value] ?? value,
          style: TextStyle(color: Theme.of(context).colorScheme.primary),
        ),
      ],
    ),
    trailing: const Icon(Icons.expand_more),
    onTap: () async {
      final result = await showDialog<String>(
        context: context,
        builder: (dialog) => SimpleDialog(
          title: Text(title),
          children: [
            for (final option in options.entries)
              ListTile(
                title: Text(option.value),
                selected: option.key == value,
                trailing: option.key == value ? const Icon(Icons.check) : null,
                onTap: () => Navigator.pop(dialog, option.key),
              ),
          ],
        ),
      );
      if (result != null && context.mounted) onChanged(result);
    },
  );
}
