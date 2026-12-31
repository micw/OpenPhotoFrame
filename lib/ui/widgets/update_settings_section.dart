import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../domain/interfaces/config_provider.dart';
import '../../domain/models/update_channel.dart';
import '../../infrastructure/services/update_service.dart';
import '../../l10n/app_localizations.dart';

// Owned by SettingsScreen so scrolling the section off-screen keeps edits.
class UpdateSettingsDraft {
  UpdateSettingsDraft(ConfigProvider config)
    : enabled = config.autoUpdateEnabled,
      silent = config.autoUpdateSilent,
      channel = config.autoUpdateChannel;

  bool enabled;
  bool silent;
  UpdateChannel channel;

  void applyTo(ConfigProvider config) {
    config.autoUpdateEnabled = enabled;
    config.autoUpdateChannel = channel;
    config.autoUpdateSilent = silent;
  }
}

class UpdateSettingsSection extends StatefulWidget {
  const UpdateSettingsSection({
    super.key,
    required this.draft,
    required this.saveSettings,
    required this.installedVersion,
    required this.isDeviceOwner,
  });

  final UpdateSettingsDraft draft;
  final Future<bool> Function() saveSettings;
  final String installedVersion;
  final bool isDeviceOwner;

  @override
  State<UpdateSettingsSection> createState() => _UpdateSettingsSectionState();
}

class _UpdateSettingsSectionState extends State<UpdateSettingsSection> {
  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final config = context.watch<ConfigProvider>();
    final service = context.watch<UpdateService>();
    final draft = widget.draft;
    final currentChannel = draft.channel == config.autoUpdateChannel;
    final lastCheck = currentChannel
        ? config.autoUpdateLastCheck?.toLocal()
        : null;
    final status = currentChannel
        ? _statusText(l10n, service.lastStatus, service.downloadProgress)
        : null;

    Future<void> checkNow() async {
      if (!await widget.saveSettings()) return;
      await service.checkForUpdate(manual: true);
    }

    String formatCheck(DateTime date) {
      final material = MaterialLocalizations.of(context);
      final time = material.formatTimeOfDay(
        TimeOfDay.fromDateTime(date),
        alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
      );
      return '${material.formatShortDate(date)} $time';
    }

    Widget note(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: Text(text, style: Theme.of(context).textTheme.bodySmall),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SwitchListTile(
          title: Text(l10n.autoUpdateTitle),
          subtitle: Text(l10n.autoUpdateSubtitle),
          secondary: const Icon(Icons.system_update),
          value: draft.enabled,
          onChanged: (value) => setState(() {
            draft.enabled = value;
            if (!value) draft.silent = false;
          }),
        ),
        note(l10n.autoUpdateFdroidNote),
        if (widget.installedVersion.isNotEmpty)
          note(l10n.autoUpdateInstalled(widget.installedVersion)),
        if (draft.enabled) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Text(
              l10n.autoUpdateChannel,
              style: Theme.of(context).textTheme.titleSmall,
            ),
          ),
          RadioGroup<UpdateChannel>(
            groupValue: draft.channel,
            onChanged: (value) {
              if (value != null) setState(() => draft.channel = value);
            },
            child: Column(
              children: [
                RadioListTile<UpdateChannel>(
                  value: UpdateChannel.stable,
                  title: Text(l10n.autoUpdateStable),
                ),
                RadioListTile<UpdateChannel>(
                  value: UpdateChannel.development,
                  title: Text(l10n.autoUpdateDevelopment),
                  subtitle: Text(l10n.autoUpdateDevelopmentWarning),
                ),
              ],
            ),
          ),
          if (widget.isDeviceOwner)
            CheckboxListTile(
              title: Text(l10n.autoUpdateSilentTitle),
              subtitle: Text(l10n.autoUpdateSilentSubtitle),
              value: draft.silent,
              onChanged: (value) =>
                  setState(() => draft.silent = value ?? false),
            )
          else
            note(l10n.autoUpdatePromptNote),
          if (lastCheck != null)
            note(l10n.autoUpdateLastCheck(formatCheck(lastCheck)))
          else if (currentChannel && status == null)
            note(l10n.autoUpdateNoResult),
          if (status != null) Semantics(liveRegion: true, child: note(status)),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: OutlinedButton.icon(
              onPressed: service.isBusy ? null : checkNow,
              icon: const Icon(Icons.refresh, size: 18),
              label: Text(l10n.autoUpdateCheckNow),
            ),
          ),
        ],
      ],
    );
  }

  String? _statusText(
    AppLocalizations l10n,
    UpdateCheckStatus? status,
    double? progress,
  ) =>
      switch (status) {
        null => null,
        UpdateCheckStatus.checking => l10n.autoUpdateChecking,
        UpdateCheckStatus.upToDate => l10n.autoUpdateUpToDate,
        UpdateCheckStatus.available => l10n.updateAvailableTitle,
        UpdateCheckStatus.downloading => progress == null
            ? l10n.updateDownloading
            : l10n.updateDownloadPercent((progress * 100).floor()),
        UpdateCheckStatus.preparingInstall => l10n.updatePreparingInstall,
        UpdateCheckStatus.installStarted => l10n.updateInstallStarted,
        UpdateCheckStatus.installFailed => l10n.updateInstallFailed,
        UpdateCheckStatus.skipped => l10n.autoUpdateSkipped,
        UpdateCheckStatus.incompatible => l10n.autoUpdateIncompatible,
        UpdateCheckStatus.failed => l10n.autoUpdateFailed,
        UpdateCheckStatus.unavailable => l10n.autoUpdateUnavailable,
      };
}
