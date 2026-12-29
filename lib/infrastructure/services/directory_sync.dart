import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

/// Makes file renames in [directory] survive a power cut.
///
/// Flushing a file does not make its rename permanent. Some frames keep a
/// rename in memory for minutes, and a power cut then brings back the old file.
Future<void> syncDirectory(Directory directory) async {
  if (Platform.isWindows) return; // Windows cannot flush a directory.
  final path = directory.path;
  // Flushing can take a while, so keep it off the UI thread.
  await Isolate.run(() => _syncDirectory(path));
}

void _syncDirectory(String path) {
  final libc = DynamicLibrary.process();
  final malloc = libc
      .lookupFunction<Pointer<Uint8> Function(Size), Pointer<Uint8> Function(int)>(
        'malloc',
      );
  final free = libc
      .lookupFunction<Void Function(Pointer<Uint8>), void Function(Pointer<Uint8>)>(
        'free',
      );
  final open = libc
      .lookupFunction<
        Int Function(Pointer<Uint8>, Int),
        int Function(Pointer<Uint8>, int)
      >('open');
  final fsync = libc.lookupFunction<Int Function(Int), int Function(int)>(
    'fsync',
  );
  final close = libc.lookupFunction<Int Function(Int), int Function(int)>(
    'close',
  );

  final bytes = systemEncoding.encode(path);
  final cPath = malloc(bytes.length + 1);
  if (cPath == nullptr) throw FileSystemException('Out of memory', path);
  try {
    cPath.asTypedList(bytes.length + 1)
      ..setAll(0, bytes)
      ..[bytes.length] = 0;
    const readOnly = 0;
    final descriptor = open(cPath, readOnly);
    if (descriptor < 0) {
      throw FileSystemException('Could not open the directory', path);
    }
    try {
      if (fsync(descriptor) != 0) {
        throw FileSystemException('Could not flush the directory', path);
      }
    } finally {
      close(descriptor);
    }
  } finally {
    free(cPath);
  }
}
