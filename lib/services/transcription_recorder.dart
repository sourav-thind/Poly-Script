import 'dart:async';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// Appends final source-language transcription chunks to a local text file.
///
/// Gemini Live streams transcription in small fragments, so incoming chunks are
/// buffered until a sentence boundary (or a short pause) before being written
/// as a single line. Each recording session writes to a timestamped file inside
/// a `poly_cript` folder under the user's documents directory.
class TranscriptionRecorder {
  TranscriptionRecorder({
    Future<Directory> Function()? documentsDirectory,
    this.idleFlushDelay = const Duration(seconds: 2),
  }) : _documentsDirectory =
           documentsDirectory ?? getApplicationDocumentsDirectory;

  final Future<Directory> Function() _documentsDirectory;

  /// How long to wait after the last chunk before writing an unpunctuated line.
  final Duration idleFlushDelay;

  static const int _maxLineLength = 400;
  static final RegExp _sentenceEnd = RegExp(
    r'[.!?…।۔؟。！？]["”’\x27)\]]*$',
  );

  IOSink? _sink;
  File? _file;
  String _pending = '';
  Timer? _flushTimer;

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
    _pending = '';
    return file.path;
  }

  /// Buffers [text] and writes complete lines to the recording file.
  void record(String text) {
    final sink = _sink;
    if (sink == null) return;
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;

    final combined = _pending.isEmpty
        ? trimmed
        : '$_pending $trimmed'.replaceAll(RegExp(r'\s+'), ' ').trim();

    _flushTimer?.cancel();
    if (_sentenceEnd.hasMatch(combined) || combined.length >= _maxLineLength) {
      _pending = '';
      sink.writeln(combined);
      return;
    }

    _pending = combined;
    _flushTimer = Timer(idleFlushDelay, _flush);
  }

  void _flush() {
    _flushTimer?.cancel();
    final sink = _sink;
    final pending = _pending;
    _pending = '';
    if (sink == null || pending.trim().isEmpty) return;
    sink.writeln(pending.trim());
  }

  /// Flushes any buffered text and closes the active recording file.
  Future<String?> stop() async {
    final sink = _sink;
    final file = _file;
    if (sink == null) return null;

    _flush();
    _sink = null;
    _file = null;

    await sink.flush();
    await sink.close();
    return file?.path;
  }
}
