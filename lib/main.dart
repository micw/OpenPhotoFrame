import 'dart:io' show Directory;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'l10n/app_localizations.dart';
import 'package:logging/logging.dart';
import 'package:provider/provider.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'domain/interfaces/photo_catalog.dart';
import 'infrastructure/database/photo_dao.dart';
import 'infrastructure/services/storage_migration.dart';

import 'domain/interfaces/config_provider.dart';
import 'domain/interfaces/metadata_provider.dart';
import 'domain/interfaces/playlist_strategy.dart';
import 'domain/interfaces/sync_provider.dart';
import 'domain/interfaces/storage_provider.dart';
import 'domain/interfaces/photo_repository.dart';
import 'domain/interfaces/display_controller.dart';
import 'infrastructure/services/app_initializer.dart';
import 'infrastructure/services/json_config_service.dart';
import 'infrastructure/services/exif_metadata_provider.dart';
import 'infrastructure/services/webdav_source_config.dart';
import 'infrastructure/services/webdav_sync_service.dart';
import 'infrastructure/services/noop_sync_service.dart';
import 'infrastructure/services/photo_service.dart';
import 'infrastructure/services/local_storage_provider.dart';
import 'infrastructure/services/native_display_controller.dart';
import 'infrastructure/services/update_service.dart';
import 'infrastructure/repositories/hybrid_photo_repository.dart';
import 'infrastructure/strategies/weighted_freshness_strategy.dart';
import 'ui/dialogs/update_dialog.dart';
import 'ui/screens/slideshow_screen.dart';
import 'ui/screens/migration_screen.dart';

/// Used by the auto-updater to show the update prompt over the running app.
final GlobalKey<NavigatorState> appNavigatorKey = GlobalKey<NavigatorState>();

void main() async {
  // Setup Logging
  Logger.root.level = Level.ALL;
  Logger.root.onRecord.listen((record) {
    print('${record.level.name}: ${record.time}: ${record.message}');
    if (record.error != null) {
      print('ERROR: ${record.error}');
    }
    if (record.stackTrace != null) {
      print(record.stackTrace);
    }
  });

  WidgetsFlutterBinding.ensureInitialized();

  // Hide Status Bar and Navigation Bar (Immersive Mode)
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);

  final configService = JsonConfigService();
  final appInitializer = AppInitializer(configProvider: configService);
  final initializationResult = await appInitializer.initialize();

  final storage = LocalStorageProvider(configProvider: configService);
  final Directory support;
  try {
    support = await getApplicationSupportDirectory();
  } catch (error, stack) {
    Logger('StorageMigration').severe('Storage unavailable', error, stack);
    storage.dispose();
    runApp(const MigrationScreen(progress: null));
    return;
  }
  final progress = ValueNotifier<MigrationProgress?>(null);
  Future<void>? screenOn;
  Future<void> keepProgressVisible(bool enabled) async {
    try {
      await WakelockPlus.toggle(enable: enabled);
    } catch (error) {
      // A platform without wakelock support must still complete migration.
      Logger('StorageMigration').fine('Cannot control screen timeout', error);
    }
  }

  try {
    await StorageMigration(
      storage,
      stateDirectory: support,
      onProgress: (next) {
        final first = progress.value == null;
        progress.value = next;
        // Do not mount the player or any sync providers before migration.
        // A completed marker emits nothing, so normal starts skip this UI.
        if (first) {
          screenOn = keepProgressVisible(true);
          runApp(ValueListenableBuilder<MigrationProgress?>(
            valueListenable: progress,
            builder: (_, value, _) => MigrationScreen(progress: value),
          ));
        }
      },
    ).run();
  } on StorageMigrationDecisionException catch (error, stack) {
    // Without a durable upgrade decision even changing settings is unsafe.
    Logger('StorageMigration').severe('Cannot prepare storage', error, stack);
    storage.dispose();
    runApp(const MigrationScreen(progress: null));
    return;
  } catch (error, stack) {
    // Keep playback available, but never clean up a partially moved library.
    Logger('StorageMigration').severe(
      'Retrying migration on next start', error, stack,
    );
  } finally {
    if (screenOn != null) {
      await screenOn;
      await keepProgressVisible(false);
    }
  }
  PhotoCatalog catalog;
  try {
    catalog = PhotoDao(sqlite3.open('${support.path}/photos.sqlite'));
  } catch (error, stack) {
    // The catalog is not authoritative. Preserve the on-disk database for recovery.
    Logger('PhotoDao').warning('Using temporary photo catalog', error, stack);
    catalog = PhotoDao(sqlite3.openInMemory());
  }

  runApp(
    OpenPhotoFrameApp(
      storage: storage,
      catalog: catalog,
      configProvider: configService,
      initialConfigLoadResult: initializationResult.configLoadResult,
    ),
  );
}

class OpenPhotoFrameApp extends StatelessWidget {
  final JsonConfigService configProvider;
  final LocalStorageProvider storage;
  final PhotoCatalog catalog;
  final ConfigLoadResult initialConfigLoadResult;

  const OpenPhotoFrameApp({
    super.key,
    required this.configProvider,
    required this.storage,
    required this.catalog,
    this.initialConfigLoadResult = const ConfigLoadResult.clean(),
  });

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        // 1. Infrastructure Services (Singletons)
        ChangeNotifierProvider<ConfigProvider>.value(value: configProvider),
        Provider<StorageProvider>(
          create: (_) => storage,
          dispose: (_, _) => storage.dispose(),
          lazy: false,
        ),
        Provider<PhotoCatalog>(
          create: (_) => catalog,
          dispose: (_, value) => value.close(),
          lazy: false,
        ),
        Provider<MetadataProvider>(
          create: (_) => ExifMetadataProvider(),
        ),
        Provider<PlaylistStrategy>(
          create: (_) => WeightedFreshnessStrategy(),
        ),
        Provider<DisplayController>(
          create: (_) => NativeDisplayController(),
          dispose: (_, controller) => controller.dispose(),
        ),
        
        // Repository needs Storage, Metadata, and Config - REUSE existing instance
        ProxyProvider3<StorageProvider, MetadataProvider, ConfigProvider, PhotoRepository>(
          update: (context, provider, metadata, config, previous) =>
              previous ?? HybridPhotoRepository(
                storageProvider: provider,
                sourceKey: () => storage.sourceKey,
                catalog: context.read<PhotoCatalog>(),
                metadataProvider: metadata,
                configProvider: config,
              ),
          dispose: (_, repo) => repo.dispose(),
        ),
        
        // 2. Application Services (Dependent on Infrastructure)
        // Note: SyncProvider is created dynamically via factory to pick up config changes
        // REUSE existing PhotoService instance
        ChangeNotifierProvider<PhotoService>(
          create: (context) {
            final storage = context.read<StorageProvider>();
            final playlist = context.read<PlaylistStrategy>();
            final repo = context.read<PhotoRepository>();
            final config = context.read<ConfigProvider>();

            // Factory function that creates a SyncProvider with current config
            SyncProvider createSyncProvider() {
              final type = config.activeSourceType;
              final sourceConfig = config.getSourceConfig(type);

              if (type == 'nextcloud_link') {
                final webdavConfig = WebDavSourceConfig.fromMap(sourceConfig);
                if (webdavConfig.url.isNotEmpty) {
                  final revision = configProvider.syncRevision;
                  return WebDavSyncService.fromConfig(
                    webdavConfig,
                    storage,
                    catalog: catalog,
                    sourceKey: this.storage.sourceKey,
                    isCurrent: () => configProvider.syncRevision == revision &&
                        !storage.isReadOnly,
                  );
                }
              }

              return NoOpSyncService();
            }

            return PhotoService(
              syncProviderFactory: createSyncProvider,
              playlistStrategy: playlist,
              repository: repo,
              configProvider: config,
              storageProvider: storage,
            );
          },
        ),

        // Opt-in GitHub self-updater (no-op unless enabled in settings)
        ChangeNotifierProvider<UpdateService>(
          lazy: false,
          create: (context) {
            final service = UpdateService(
              configProvider: context.read<ConfigProvider>(),
            );
            service.onUpdateAvailable = (info) {
              final navContext = appNavigatorKey.currentContext;
              if (navContext != null) {
                showUpdateDialog(navContext, info, service);
              }
            };
            service.start();
            return service;
          },
        ),
      ],
      child: MaterialApp(
        navigatorKey: appNavigatorKey,
        title: 'OpenPhotoFrame',
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: const [
          Locale('en'),
          Locale('de'),
        ],
        themeMode: ThemeMode.dark,
        darkTheme: ThemeData(
          brightness: Brightness.dark,
          colorScheme: ColorScheme.fromSeed(
            seedColor: Colors.deepPurple,
            brightness: Brightness.dark,
          ),
          useMaterial3: true,
          scaffoldBackgroundColor: Colors.black,
          appBarTheme: const AppBarTheme(
            backgroundColor: Colors.black,
            foregroundColor: Colors.white,
          ),
        ),
        theme: ThemeData(
          brightness: Brightness.dark,
          colorScheme: ColorScheme.fromSeed(
            seedColor: Colors.deepPurple,
            brightness: Brightness.dark,
          ),
          useMaterial3: true,
          scaffoldBackgroundColor: Colors.black,
        ),
        home: SlideshowScreen(
          initialConfigLoadResult: initialConfigLoadResult,
        ),
      ),
    );
  }
}
