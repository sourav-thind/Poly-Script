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
  final Map<String, String> _pending = <String, String>{};
  final Map<String, Timer> _timers = <String, Timer>{};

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

  /// Buffers [text] for the given [source] and writes complete lines.
  void record(String text, {String source = 'source'}) {
    final sink = _sink;
    if (sink == null) return;
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;

    final current = _pending[source] ?? '';
    final combined = current.isEmpty
        ? trimmed
        : '$current $trimmed'.replaceAll(RegExp(r'\s+'), ' ').trim();

    _timers[source]?.cancel();
    if (_sentenceEnd.hasMatch(combined) || combined.length >= _maxLineLength) {
      _pending.remove(source);
      _timers.remove(source);
      sink.writeln(combined);
      return;
    }

    _pending[source] = combined;
    _timers[source] = Timer(idleFlushDelay, () => _flush(source));
  }

  void _flush(String source) {
    final sink = _sink;
    if (sink == null) return;
    _timers.remove(source)?.cancel();
    final pending = _pending.remove(source);
    if (pending == null || pending.trim().isEmpty) return;
    sink.writeln(pending.trim());
  }

  /// Flushes any buffered text and closes the active recording file.
  Future<String?> stop() async {
    final sink = _sink;
    final file = _file;
    if (sink == null) return null;

    for (final source in _pending.keys.toList()) {
      _flush(source);
    }
    for (final timer in _timers.values) {
      timer.cancel();
    }
    _timers.clear();
    _sink = null;
    _file = null;

    await sink.flush();
    await sink.close();
    return file?.path;
  }
}
