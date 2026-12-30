import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../l10n/app_localizations.dart';

class ReleaseHistoryScreen extends StatefulWidget {
  const ReleaseHistoryScreen({super.key});

  @override
  State<ReleaseHistoryScreen> createState() => _ReleaseHistoryScreenState();
}

class _ReleaseHistoryScreenState extends State<ReleaseHistoryScreen> {
  final _history = _load();

  static Future<List<Map<String, dynamic>>> _load() async {
    final json = await rootBundle.loadString('assets/release_history.json');
    return (jsonDecode(json) as List).cast<Map<String, dynamic>>();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final language = Localizations.localeOf(context).languageCode;
    return Scaffold(
      appBar: AppBar(title: Text(l10n.releaseHistory)),
      body: SafeArea(
        child: FutureBuilder(
          future: _history,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return Center(child: Text(l10n.releaseHistoryUnavailable));
            }
            final releases = snapshot.data;
            if (releases == null) {
              return const Center(child: CircularProgressIndicator());
            }
            return ListView.separated(
              padding: const EdgeInsets.all(16),
              itemCount: releases.length,
              separatorBuilder: (_, _) => const Divider(height: 32),
              itemBuilder: (context, index) {
                final release = releases[index];
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      release['version'],
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                    const SizedBox(height: 8),
                    Text(release[language] ?? release['en']),
                  ],
                );
              },
            );
          },
        ),
      ),
    );
  }
}
