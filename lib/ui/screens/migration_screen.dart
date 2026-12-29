import 'package:flutter/material.dart';

import '../../infrastructure/services/storage_migration.dart';
import '../../l10n/app_localizations.dart';

class MigrationScreen extends StatelessWidget {
  const MigrationScreen({super.key, required this.progress});

  /// Null when startup cannot safely continue.
  final MigrationProgress? progress;

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: const [Locale('en'), Locale('de')],
    theme: ThemeData(
      colorScheme: ColorScheme.fromSeed(
        seedColor: Colors.deepPurple,
        brightness: Brightness.dark,
      ),
      scaffoldBackgroundColor: Colors.black,
    ),
    home: Builder(builder: _buildStatus),
  );

  Widget _buildStatus(BuildContext context) {
    final strings = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final status = progress;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    status == null
                        ? Icons.error_outline
                        : Icons.photo_library_outlined,
                    size: 40,
                    color: theme.colorScheme.primary,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    status == null
                        ? strings.startupErrorTitle
                        : strings.migrationTitle,
                    style: theme.textTheme.headlineSmall,
                    textAlign: TextAlign.center,
                  ),
                  if (status != null) ..._progressWidgets(strings, status),
                  const SizedBox(height: 20),
                  Text(
                    status == null
                        ? strings.startupErrorAdvice
                        : strings.migrationExplanation,
                    style: theme.textTheme.bodyLarge?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _progressWidgets(
    AppLocalizations strings,
    MigrationProgress status,
  ) {
    final label = switch (status.phase) {
      MigrationPhase.searching => strings.migrationSearching,
      MigrationPhase.checking => strings.migrationChecking,
      MigrationPhase.moving => strings.migrationMoving,
    };
    final total = status.total;
    final hasTotal = total != null && total > 0;
    return [
      const SizedBox(height: 24),
      Text(label, textAlign: TextAlign.center),
      const SizedBox(height: 12),
      LinearProgressIndicator(
        value: hasTotal ? status.completed / total : null,
        minHeight: 6,
        borderRadius: BorderRadius.circular(3),
      ),
      if (hasTotal) ...[
        const SizedBox(height: 12),
        Text(
          strings.migrationProgress(
            status.completed,
            total,
            status.completed * 100 ~/ total,
          ),
          textAlign: TextAlign.center,
        ),
      ],
    ];
  }
}
