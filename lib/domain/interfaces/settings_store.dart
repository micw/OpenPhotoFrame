/// Computes storage changes from the current configuration. Keys are top-level
/// config keys or `sources.<type>`. A null value removes the key.
typedef SettingsCommitPlan = Map<String, Object?> Function();

abstract class SettingsStore {
  /// Runs [plan] and writes its changes while no other config write is running.
  ///
  /// In-memory values change only after the primary file is written. Throws if
  /// that write fails. Returns false if only the backup file failed.
  Future<bool> commitSettings(SettingsCommitPlan plan);
}
