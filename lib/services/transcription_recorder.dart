import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// Appends final source-language transcription chunks to a local text file.
///
/// Each recording session writes to a timestamped file inside a `poly_cript`
/// folder under the user's documents directory.
class TranscriptionRecorder {
  TranscriptionRecorder({Future<Directory> Function()? documentsDirectory})
    : _documentsDirectory =
          documentsDirectory ?? getApplicationDocumentsDirectory;

  final Future<Directory> Function() _documentsDirectory;

  IOSink? _sink;
  File? _file;

  bool get isRecording => _sink != null;

  /// Path of the file for the active recording, if any.
  String? get filePath => _file?.path;

  /// Opens a new timestamped file for writing and returns its path.
  Future<String> start() async {
    if (_sink != null) return _file!.path;

    final documents = await _documentsDirectory();
    final folder = Directory(
      '${documents.path}${Platform.pathSeparator}poly_cript',
    );
    if (!folder.existsSync()) {
      folder.createSync(recursive: true);
    }

    final stamp = DateTime.now()
        .toIso8601String()
        .replaceAll(':', '-')
        .replaceAll('.', '-');
    final file = File(
      '${folder.path}${Platform.pathSeparator}transcription_$stamp.txt',
    );
    final sink = file.openWrite(mode: FileMode.append);

    _file = file;
    _sink = sink;
    return file.path;
  }

  /// Appends [text] as a line in the active recording file.
  void record(String text) {
    final sink = _sink;
    if (sink == null) return;
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    sink.writeln(trimmed);
  }

  /// Flushes and closes the active recording file, returning its path.
  Future<String?> stop() async {
    final sink = _sink;
    final file = _file;
    _sink = null;
    _file = null;
    if (sink == null) return null;
    await sink.flush();
    await sink.close();
    return file?.path;
  }
}
