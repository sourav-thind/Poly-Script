import 'dart:async';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// Appends final source-language transcription chunks to local text files.
///
/// Gemini Live streams transcription in small fragments, so incoming chunks are
/// buffered until a sentence boundary (or a short pause) before being written
/// as a single line. Session transcription is written to a temporary file while
/// the app is open and is either saved to the documents folder or discarded when
/// the user closes the session. The record button can also write directly to a
/// timestamped file inside `poly_cript` under the documents directory.
class TranscriptionRecorder {
  TranscriptionRecorder({
    Future<Directory> Function()? documentsDirectory,
    Directory? temporaryDirectory,
    this.idleFlushDelay = const Duration(seconds: 2),
  })  : _documentsDirectory =
            documentsDirectory ?? getApplicationDocumentsDirectory,
        _temporaryDirectory = temporaryDirectory ?? Directory.systemTemp;

  final Future<Directory> Function() _documentsDirectory;
  final Directory _temporaryDirectory;

  /// How long to wait after the last chunk before writing an unpunctuated line.
  final Duration idleFlushDelay;

  static const int _maxLineLength = 400;
  static final RegExp _sentenceEnd = RegExp(
    r'[.!?…।۔؟。！？]["”’\x27)\]]*$',
  );

  final _FileChannel _session = _FileChannel();
  final _FileChannel _recording = _FileChannel();

  bool get isRecording => _recording.isOpen;

  /// Path of the file for the active manual recording, if any.
  String? get filePath => _recording.path;

  /// Path of the temporary file holding the current session's transcription.
  String? get sessionFilePath => _session.path;

  /// Whether the current session has any transcription worth prompting to save.
  bool get hasSessionContent => _session.hasContent;

  /// Opens a temporary file for the current listening session.
  Future<String> startSession() async {
    if (_session.isOpen) return _session.path!;

    final folder = Directory(
      '${_temporaryDirectory.path}${Platform.pathSeparator}poly_cript_session',
    );
    if (!folder.existsSync()) {
      folder.createSync(recursive: true);
    }
    final stamp = _timestamp();
    final file = File(
      '${folder.path}${Platform.pathSeparator}session_$stamp.txt',
    );
    await _session.open(file);
    return file.path;
  }

  /// Opens a timestamped file in the documents folder for manual recording.
  Future<String> start() async {
    if (_recording.isOpen) return _recording.path!;

    final documents = await _documentsDirectory();
    final folder = Directory(
      '${documents.path}${Platform.pathSeparator}poly_cript',
    );
    if (!folder.existsSync()) {
      folder.createSync(recursive: true);
    }

    final stamp = _timestamp();
    final file = File(
      '${folder.path}${Platform.pathSeparator}transcription_$stamp.txt',
    );
    await _recording.open(file);
    return file.path;
  }

  /// Buffers [text] and writes complete lines to the active files.
  void record(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    _session.append(
      trimmed,
      idleFlushDelay: idleFlushDelay,
      sentenceEnd: _sentenceEnd,
      maxLineLength: _maxLineLength,
    );
    _recording.append(
      trimmed,
      idleFlushDelay: idleFlushDelay,
      sentenceEnd: _sentenceEnd,
      maxLineLength: _maxLineLength,
    );
  }

  /// Flushes any buffered text and closes the active manual recording file.
  Future<String?> stop() => _recording.close();

  /// Moves the session's transcription into the documents folder.
  ///
  /// Returns the saved path, or `null` if there is no session transcription.
  Future<String?> saveSession() async {
    final sessionPath = await _session.close();
    if (sessionPath == null || !_session.hasContent) return null;

    final source = File(sessionPath);
    if (!source.existsSync()) return null;

    final documents = await _documentsDirectory();
    final folder = Directory(
      '${documents.path}${Platform.pathSeparator}poly_cript',
    );
    if (!folder.existsSync()) {
      folder.createSync(recursive: true);
    }
    final stamp = _timestamp();
    final target = File(
      '${folder.path}${Platform.pathSeparator}transcription_$stamp.txt',
    );

    try {
      source.renameSync(target.path);
    } on FileSystemException {
      target.writeAsStringSync(source.readAsStringSync(), mode: FileMode.append);
      source.deleteSync();
    }
    _session.reset();
    return target.path;
  }

  /// Closes and deletes the temporary session file.
  Future<void> discardSession() async {
    final sessionPath = await _session.close();
    _session.reset();
    if (sessionPath == null) return;
    final file = File(sessionPath);
    if (file.existsSync()) {
      try {
        file.deleteSync();
      } on FileSystemException {}
    }
  }

  static String _timestamp() => DateTime.now()
      .toIso8601String()
      .replaceAll(':', '-')
      .replaceAll('.', '-');
}

class _FileChannel {
  IOSink? _sink;
  File? _file;
  String _pending = '';
  Timer? _flushTimer;
  bool hasContent = false;

  bool get isOpen => _sink != null;
  String? get path => _file?.path;

  Future<void> open(File file) async {
    _sink = file.openWrite(mode: FileMode.append);
    _file = file;
    _pending = '';
    _flushTimer = null;
    hasContent = false;
  }

  void append(
    String trimmed, {
    required Duration idleFlushDelay,
    required RegExp sentenceEnd,
    required int maxLineLength,
  }) {
    final sink = _sink;
    if (sink == null) return;

    final combined = _pending.isEmpty
        ? trimmed
        : '$_pending $trimmed'.replaceAll(RegExp(r'\s+'), ' ').trim();

    _flushTimer?.cancel();
    if (sentenceEnd.hasMatch(combined) || combined.length >= maxLineLength) {
      _pending = '';
      hasContent = true;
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
    hasContent = true;
    sink.writeln(pending.trim());
  }

  Future<String?> close() async {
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

  void reset() {
    _flushTimer?.cancel();
    _flushTimer = null;
    _pending = '';
    _sink = null;
    _file = null;
    hasContent = false;
  }
}
