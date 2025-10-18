// lib/io_stub.dart

class Directory {
  final String path;
  Directory(this.path);
}

class File {
  File(String path);

  // Stubs for io.File methods used in the web's place
  Future<void> writeAsString(String contents) async {}
}

class Platform {
  static const bool isAndroid = false;
  static const bool isIOS = false;
  static const bool isFuchsia = false;
  static const bool isLinux = false;
  static const bool isMacOS = false;
  static const bool isWindows = false;
}

// Stub for getApplicationDocumentsDirectory, etc.
// Not strictly needed in this stub since path_provider is called only in non-web logic.
// But we include the basic types for safety.