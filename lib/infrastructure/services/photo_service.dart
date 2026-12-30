import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';

import '../../domain/interfaces/config_provider.dart';
import '../../domain/interfaces/playlist_strategy.dart';
import '../../domain/interfaces/sync_provider.dart';
import '../../domain/interfaces/storage_provider.dart';
import '../../domain/interfaces/photo_repository.dart';
import '../../domain/models/display_schedule.dart';
import '../../domain/models/photo_entry.dart';
import '../../domain/models/photo_order.dart';
import '../../domain/models/playback_mode.dart';
import '../../domain/models/shuffle_deck.dart';

/// Factory function type that creates a SyncProvider from current config
typedef SyncProviderFactory = SyncProvider Function();

enum SyncStatusKind {
  success,
  cancelled,
  error,
}

class SyncStatus {
  const SyncStatus.success()
    : kind = SyncStatusKind.success,
      error = null;

  const SyncStatus.cancelled()
    : kind = SyncStatusKind.cancelled,
      error = null;

  const SyncStatus.error(this.error) : kind = SyncStatusKind.error;

  final SyncStatusKind kind;
  final Object? error;
}

class PhotoService extends ChangeNotifier {
  final SyncProviderFactory _syncProviderFactory;
  final PlaylistStrategy _playlistStrategy;
  final PhotoRepository _repository;
  final ConfigProvider _configProvider;
  final StorageProvider _storageProvider;
  final _log = Logger('PhotoService');

  bool _isInitialized = false;
  final DateTime Function() _now;
  Timer? _autoSyncTimer;
  DateTime? _lastAttemptFinished;
  int _sourceGeneration = 0;
  final String Function() _sourceKey;
  // A daytime source save requests one fetch independently of the interval.
  // Keep it through a power interruption, but never transfer it to another source.
  String? _initialSource;
  bool get _hasInitialFetch => _initialSource != null && _initialSource == _sourceKey();
  
  // Sync state management
  final ValueListenable<bool>? powerPause;
  bool get _powerPaused => powerPause?.value ?? false;
  bool _automatic = false;
  bool _isSyncing = false;
  bool _cancelRequested = false;
  ManagedPhotoSync? _activeSync;
  bool _disposed = false;
  Completer<void>? _currentSyncCompleter;
  SyncProgress? _syncProgress;
  SyncStatus? _syncStatus;
  
  // History management
  final List<PhotoEntry> _history = [];
  int _historyIndex = -1;
  final ShuffleDeck _deck;
  PhotoEntry? _pendingDraw;
  PhotoEntry? _displayed;
  PlaybackMode? _mode;
  
  // Directory change subscription
  StreamSubscription? _directoryChangeSubscription;

  PhotoService({
    required SyncProviderFactory syncProviderFactory,
    required PlaylistStrategy playlistStrategy,
    required PhotoRepository repository,
    required ConfigProvider configProvider,
    required StorageProvider storageProvider,
    this.powerPause,
    ShuffleDeck? shuffleDeck,
    String Function()? sourceKey,
    DateTime Function()? now,
  })  : _now = now ?? DateTime.now,
        _syncProviderFactory = syncProviderFactory,
        _sourceKey = sourceKey ?? (() => configProvider.activeSourceType),
        _playlistStrategy = playlistStrategy,
        _deck = shuffleDeck ?? ShuffleDeck(),
        _repository = repository,
        _configProvider = configProvider,
        _storageProvider = storageProvider {
    powerPause?.addListener(_onPowerChanged);
  }

  void _onPowerChanged() {
    if (_powerPaused && _automatic && _isSyncing) {
      _cancelRequested = true;
      _activeSync?.cancel();
    }
    recheckAutoSync();
  }

  Stream<void> get onPhotosChanged => _repository.onPhotosChanged;
  
  /// Returns true if a sync is currently in progress
  bool get isSyncing => _isSyncing;
  SyncProgress? get syncProgress => _syncProgress;
  SyncStatus? get syncStatus => _syncStatus;

  Future<void> initialize() async {
    if (_isInitialized || _disposed) return;
    _log.info("Initializing PhotoService...");
    
    // 1. Initialize Repository (Load local photos)
    await _repository.initialize();
    if (_disposed || _isInitialized) return;
    
    // 2. Listen for directory changes
    _directoryChangeSubscription = _storageProvider.onDirectoryChanged.listen((_) {
      // A real source change starts a fresh round. Rechecking access to the
      // same device album on resume must not reset its progress.
      _deck.reset();
      _displayed = null;
      _onDirectoryChanged();
    });
    
    // 3. Start Sync in Background
    _isInitialized = true;
    _configProvider.addListener(recheckAutoSync);
    recheckAutoSync();
  }

  void _updateSyncState({
    bool? isSyncing,
    SyncProgress? progress,
    bool clearProgress = false,
    SyncStatus? status,
    bool clearStatus = false,
  }) {
    var changed = false;

    if (isSyncing != null && _isSyncing != isSyncing) {
      _isSyncing = isSyncing;
      changed = true;
    }

    if (clearProgress) {
      if (_syncProgress != null) {
        _syncProgress = null;
        changed = true;
      }
    } else if (progress != null) {
      _syncProgress = progress;
      changed = true;
    }

    if (clearStatus) {
      if (_syncStatus != null) {
        _syncStatus = null;
        changed = true;
      }
    } else if (status != null && _syncStatus != status) {
      _syncStatus = status;
      changed = true;
    }

    if (changed && !_disposed) {
      notifyListeners();
    }
  }
  
  void recheckDeviceAlbum() {
    if (!_disposed && _configProvider.activeSourceType == 'device_photos') {
      unawaited(_onDirectoryChanged());
    }
  }

  /// Called when the photo directory changes (e.g., user selected different folder)
  Future<void> _onDirectoryChanged() async {
    _log.info("Photo directory changed, reinitializing...");
    
    // 1. Reset slideshow state (history is no longer valid)
    _resetState();
    
    // 2. Reinitialize repository with new directory
    await _repository.reinitialize();
    
    _log.info("Directory change complete");
  }
  
  /// Resets slideshow state (history, current position)
  void _resetState() {
    _pendingDraw = null;
    _history.clear();
    _historyIndex = -1;
    _log.info("Slideshow state reset");
  }

  /// Use wall time after resume: a timer alone can be delayed by deep sleep.
  /// One outstanding timer, never a queue of missed intervals.
  void recheckAutoSync() {
    if (_savingForManualSync) return;
    _autoSyncTimer?.cancel();
    if (!_isInitialized || _disposed || _isSyncing) return;
    final minutes = _configProvider.syncIntervalMinutes;
    if (_initialSource != null && !_hasInitialFetch) {
      // A replacement may still be saving. Do not turn the old source's
      // immediate fetch into a due periodic run for the new draft.
      _initialSource = null;
      _lastAttemptFinished = _now();
    }
    if ((minutes <= 0 && _initialSource == null) || _powerPaused || _storageProvider.isReadOnly) return;

    final now = _now();
    final schedule = DisplaySchedule.at(_configProvider, now);
    if (schedule.isNight) {
      final morning = schedule.nextTransition;
      if (morning != null && morning.isAfter(now)) {
        _autoSyncTimer = Timer(morning.difference(now), recheckAutoSync);
      }
      return;
    }
    final last = _lastAttemptFinished;
    final due = last == null || last.isAfter(now)
        ? now
        : last.add(Duration(minutes: minutes));
    if (due.isAfter(now)) {
      _autoSyncTimer = Timer(due.difference(now), recheckAutoSync);
    } else {
      // Do not notify listeners synchronously during settings saves or builds.
      _autoSyncTimer = Timer(Duration.zero, _runAutoSync);
    }
  }

  Future<void> _runAutoSync() async {
    if (_disposed || _isSyncing || _powerPaused) return;
    if ((_initialSource != null && !_hasInitialFetch) ||
        (_configProvider.syncIntervalMinutes <= 0 && !_hasInitialFetch) ||
        _storageProvider.isReadOnly ||
        DisplaySchedule.at(_configProvider, _now()).isNight) {
      recheckAutoSync();
      return;
    }
    try {
      await _executeSync(automatic: true);
    } catch (e, stackTrace) {
      _log.warning('Scheduled sync failed, will retry on next interval', e, stackTrace);
    }
  }

  /// Saving a new source is an automatic request, not the manual sync button.
  void sourceConfigured() {
    _sourceGeneration++;
    _lastAttemptFinished = null;
    final night = DisplaySchedule.at(_configProvider, _now()).isNight;
    _initialSource = night ? null : _sourceKey();
    if (_powerPaused || night) {
      recheckAutoSync();
      return;
    }
    // Preserve the initial daytime fetch even when periodic sync is off.
    unawaited(_restartSync(automatic: true).catchError((Object error, StackTrace stack) {
      _log.warning('Initial sync failed', error, stack);
    }));
  }

  bool _savingForManualSync = false;

  /// Settings publishes the source before its asynchronous save finishes.
  /// Reserve that interval for the button, including config listener rechecks.
  Future<void> triggerSyncAfterSave(Future<bool> Function() save) async {
    if (_disposed || _savingForManualSync) return;
    _savingForManualSync = true;
    _initialSource = null;
    final generation = _sourceGeneration;
    _autoSyncTimer?.cancel();
    var saved = false;
    try {
      saved = await save();
      if (saved) await triggerSync();
    } finally {
      _savingForManualSync = false;
      // An overdue timer must not immediately fetch a failed save. A button
      // retry or ordinary source save can still request a fetch right away.
      if (!saved && generation == _sourceGeneration) _lastAttemptFinished = _now();
      recheckAutoSync();
    }
  }

  /// Triggers a manual sync. If a sync is already running, it will be cancelled first.
  /// Returns a Future that completes when the new sync is done.
  Future<void> triggerSync() => _restartSync(automatic: false);

  Future<void> _restartSync({required bool automatic}) async {
    if (_disposed) return;
    
    final generation = _sourceGeneration;
    if (!automatic) _initialSource = null;
    // If a sync is already running, request cancellation and wait for it
    if (_isSyncing) {
      _log.info("Cancelling current sync...");
      _cancelRequested = true;
      _activeSync?.cancel();
      
      // Wait for the current sync to finish
      if (_currentSyncCompleter != null) {
        await _currentSyncCompleter!.future;
      }
    }
    
    // Cancelling a download can take us past bedtime. Only an explicit
    // button press is allowed to bypass the schedule after that wait.
    if (_disposed) return;
    if (automatic && (generation != _sourceGeneration || !_hasInitialFetch)) return;
    if (automatic && (_powerPaused || DisplaySchedule.at(_configProvider, _now()).isNight)) {
      if (!_powerPaused) _initialSource = null;
      _lastAttemptFinished = null;
      recheckAutoSync();
      return;
    }
    await _executeSync(automatic: automatic);
  }
  
  /// Internal method that actually executes the sync
  Future<void> _executeSync({required bool automatic}) async {
    // Skip sync if storage is read-only (external user folder)
    if (_storageProvider.isReadOnly) {
      _log.info("Storage is read-only (local folder mode), skipping sync");
      return;
    }
    
    if (_isSyncing || _disposed) return;
    
    _automatic = automatic;
    final generation = _sourceGeneration;
    _cancelRequested = false;
    _currentSyncCompleter = Completer<void>();
    _updateSyncState(
      isSyncing: true,
      clearProgress: true,
      clearStatus: true,
    );
    
    final deleteOrphaned = _configProvider.deleteOrphanedFiles;
    
    try {
      // Create a fresh SyncProvider with current config settings
      final syncProvider = _syncProviderFactory();
      _log.info("Starting sync (delete orphaned: $deleteOrphaned)");
      if (syncProvider is ManagedPhotoSync) _activeSync = syncProvider;
      try {
        await syncProvider.sync(
          deleteOrphanedFiles: deleteOrphaned,
          onProgress: (progress) => _updateSyncState(progress: progress),
        );
      } finally {
        // Refresh completed writes even if a later download failed. A stale
        // source must not publish its snapshot into a different collection.
        final run = _activeSync;
        if (run != null && !_disposed && _repository is RefreshablePhotoRepository &&
            (!run.invalidated || (run.changedPaths.isNotEmpty && run.sourceKey != null))) {
          await _repository.refresh(
            changedPaths: run.changedPaths,
            onlySource: run.sourceKey,
          );
        }
      }
      if (_cancelRequested || _disposed || _activeSync?.invalidated == true) {
        _updateSyncState(status: const SyncStatus.cancelled());
        return;
      }
      
      // A power change during the settings write must not repeat a completed fetch.
      _automatic = false;
      // Save timestamp of successful sync
      _configProvider.lastSuccessfulSync = _now();
      await _configProvider.save();
      
      _log.info("Sync completed successfully");
      _updateSyncState(status: const SyncStatus.success());
    } catch (e, stackTrace) {
      if (_cancelRequested || _disposed || _activeSync?.invalidated == true) {
        _log.info("Sync was cancelled");
        _updateSyncState(status: const SyncStatus.cancelled());
      } else {
        _log.warning("Sync failed", e, stackTrace);
        _updateSyncState(status: SyncStatus.error(e));
        rethrow;
      }
    } finally {
      // An interrupted automatic run is still due once power permits it.
      final interrupted = automatic && _cancelRequested;
      _activeSync = null;
      _cancelRequested = false;
      _currentSyncCompleter?.complete();
      _currentSyncCompleter = null;
      // Finishing a superseded request cannot delay the new source at dawn.
      if (generation == _sourceGeneration && !interrupted) {
        _initialSource = null;
        _lastAttemptFinished = _now();
      }
      _updateSyncState(isSyncing: false, clearProgress: true);
      recheckAutoSync();
    }
  }

  /// If the cursor itself was removed it now points to its predecessor.
  bool _pruneHistory(List<PhotoEntry> photos, Set<String> failedPaths) {
    final byPath = {for (final photo in photos) photo.file.path: photo};
    var removedCurrent = false;
    for (var i = _history.length - 1; i >= 0; i--) {
      final path = _history[i].file.path;
      final entry = byPath[path];
      if (entry != null && !failedPaths.contains(path)) {
        _history[i] = entry; // The file may have been replaced at the same path.
        continue;
      }
      if (i == _historyIndex) removedCurrent = true;
      if (i <= _historyIndex) _historyIndex--;
      _history.removeAt(i);
    }
    return removedCurrent;
  }

  void _beginSelection() {
    // Any earlier in-flight draw was superseded or failed to decode.
    _pendingDraw = null;
    final mode = _configProvider.playbackMode;
    if (_mode != mode) {
      _deck.reset();
      _mode = mode;
      // Do not play ahead through the old mode after changing the order.
      if (mode == PlaybackMode.sorted) {
        // Sorted navigation follows neighbors, not the old random history.
        _history.clear();
        _historyIndex = -1;
      } else {
        _history.length = _historyIndex + 1;
      }
    }
  }

  PhotoEntry? _sortedNeighbor(
    List<PhotoEntry> photos,
    Set<String> failedPaths, {
    bool backwards = false,
  }) {
    final order = PhotoOrder(
      _configProvider.photoSort,
      descending: _configProvider.sortDescending,
    );
    final repository = _repository;
    final displayed = _displayed ??
        (repository is SortedPosition ? repository.lastSortedPhoto : null);
    final anchor = displayed == null ? null : photos.where(
      (photo) => photo.file.path == displayed.file.path,
    ).firstOrNull ?? displayed;
    return order.adjacent(
      photos,
      current: anchor,
      backwards: backwards,
      failedPaths: failedPaths,
    );
  }

  /// Shuffle draws and sorted positions stay provisional until [confirmDisplay].
  PhotoEntry? nextPhoto({Set<String> failedPaths = const {}, String? currentPath}) {
    _beginSelection();
    final photos = _repository.photos;
    if (_mode == PlaybackMode.sorted) return _sortedNeighbor(photos, failedPaths);
    _pruneHistory(photos, failedPaths);
    // 1. If we are in the past, move forward in history
    if (_historyIndex < _history.length - 1) {
      _historyIndex++;
      return _history[_historyIndex];
    }

    if (_mode == PlaybackMode.shuffle) {
      return _pendingDraw = _deck.pick(
        photos,
        currentPath: currentPath,
        failedPaths: failedPaths,
      );
    }

    // 2. Otherwise, generate new photo
    // Retry only untried alternatives, without changing normal shuffle behavior.
    final candidates = failedPaths.isEmpty ? photos : photos.where((photo) =>
        photo.file.path != currentPath && !failedPaths.contains(photo.file.path)).toList();
    if (candidates.isEmpty) return null;
    final photo = _playlistStrategy.nextPhoto(candidates);
    
    if (photo != null) _remember(photo);
    return photo;
  }

  /// History navigation and replacements at the same path are not new draws.
  void confirmDisplay(PhotoEntry photo) {
    _displayed = photo;
    // A replacement may be displayed without a new selection after settings.
    if (_configProvider.playbackMode == PlaybackMode.sorted) {
      photo.lastShown = _now();
      final repository = _repository;
      if (repository is SortedPosition) repository.rememberSortedPhoto(photo);
      return;
    }
    if (_mode != PlaybackMode.shuffle) return;
    final newDraw = identical(_pendingDraw, photo);
    _pendingDraw = null;
    _deck.shown(photo, newDraw: newDraw);
    if (newDraw) _remember(photo);
  }

  void _remember(PhotoEntry photo) {
    photo.lastShown = DateTime.now();
    _history.add(photo);
    if (_history.length > 50) _history.removeAt(0);
    _historyIndex = _history.length - 1;
  }

  PhotoEntry? previousPhoto({Set<String> failedPaths = const {}}) {
    _beginSelection();
    if (_mode == PlaybackMode.sorted) {
      return _sortedNeighbor(_repository.photos, failedPaths, backwards: true);
    }
    final removedCurrent = _pruneHistory(_repository.photos, failedPaths);
    if (!removedCurrent && _historyIndex > 0) _historyIndex--;
    return _historyIndex >= 0 ? _history[_historyIndex] : null;
  }
  
  PhotoEntry? photoAtPath(String path) {
    return _repository.photos.where((p) => p.file.path == path).firstOrNull;
  }

  /// A new entry at the same path invalidates the old decoded image.
  bool containsPhoto(PhotoEntry photo) => _repository.photos.contains(photo);
  
  @override
  void dispose() {
    _disposed = true;
    _activeSync?.cancel();
    _autoSyncTimer?.cancel();
    powerPause?.removeListener(_onPowerChanged);
    _configProvider.removeListener(recheckAutoSync);
    _directoryChangeSubscription?.cancel();
    _repository.dispose();
    super.dispose();
  }
}
