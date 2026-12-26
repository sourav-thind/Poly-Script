import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:window_manager/legacy.dart' show DragToResizeArea;

import 'package:poly_cript/services/api_key_store.dart';
import 'package:poly_cript/services/gemini_live_service.dart';
import 'package:poly_cript/services/transcription_recorder.dart';
import 'package:poly_cript/services/translation_languages.dart';
import 'package:poly_cript/widgets/subtitle_overlay.dart';

class _FakeApiKeyStore extends ApiKeyStore {
  String? key;
  bool includeMic = false;
  bool showTranslation = false;
  bool showTranscription = true;
  String targetLanguageCode = defaultTargetLanguageCode;

  @override
  Future<String?> readKey() async => key;

  @override
  Future<void> saveKey(String value) async => key = value.trim();

  @override
  Future<void> clearKey() async => key = null;

  @override
  Future<bool> readIncludeMicrophone() async => includeMic;

  @override
  Future<void> setIncludeMicrophone(bool include) async => includeMic = include;

  @override
  Future<bool> readShowTranslation() async => showTranslation;

  @override
  Future<void> setShowTranslation(bool show) async => showTranslation = show;

  @override
  Future<bool> readShowTranscription() async => showTranscription;

  @override
  Future<void> setShowTranscription(bool show) async => showTranscription = show;

  @override
  Future<String> readTargetLanguage() async => targetLanguageCode;

  @override
  Future<void> setTargetLanguage(String code) async =>
      targetLanguageCode = code.trim();
}

class _FakeGeminiLiveService extends GeminiLiveService {
  final StreamController<GeminiLiveState> _states =
      StreamController<GeminiLiveState>.broadcast();
  final StreamController<String> _subtitles =
      StreamController<String>.broadcast();
  final StreamController<String> _translations =
      StreamController<String>.broadcast();
  final StreamController<String> _interimSubtitles =
      StreamController<String>.broadcast();
  final StreamController<String> _interimTranslations =
      StreamController<String>.broadcast();

  String? connectedTargetLanguageCode;
  String? connectedModel;

  @override
  Stream<GeminiLiveState> get stateStream => _states.stream;

  @override
  Stream<String> get subtitleStream => _subtitles.stream;

  @override
  Stream<String> get translationStream => _translations.stream;

  @override
  Stream<String> get interimSubtitleStream => _interimSubtitles.stream;

  @override
  Stream<String> get interimTranslationStream => _interimTranslations.stream;

  void emitSubtitle(String text) => _subtitles.add(text);

  void emitTranslation(String text) => _translations.add(text);

  void emitInterimSubtitle(String text) => _interimSubtitles.add(text);

  void emitInterimTranslation(String text) => _interimTranslations.add(text);

  @override
  Future<void> connect(
    String apiKey, {
    bool showTranslation = false,
    String? targetLanguageCode,
  }) async {
    connectedTargetLanguageCode = targetLanguageCode;
    connectedModel = modelForMode(showTranslation);
  }

  @override
  Future<void> disconnect() async {}

  @override
  Future<void> dispose() async {
    await _states.close();
    await _subtitles.close();
    await _translations.close();
    await _interimSubtitles.close();
    await _interimTranslations.close();
  }
}

class _FakeTranscriptionRecorder extends TranscriptionRecorder {
  bool started = false;
  bool stopped = false;
  bool sessionStarted = false;
  bool sessionSaved = false;
  bool sessionDiscarded = false;
  final List<String> lines = <String>[];
  final List<String> sessionLines = <String>[];

  @override
  bool get hasSessionContent => sessionStarted && sessionLines.isNotEmpty;

  @override
  Future<String> startSession() async {
    sessionStarted = true;
    return 'session.txt';
  }

  @override
  Future<String> start() async {
    started = true;
    return 'transcription.txt';
  }

  @override
  void record(String text) {
    if (started && !stopped) lines.add(text.trim());
    if (sessionStarted && !stopped) sessionLines.add(text.trim());
  }

  @override
  Future<String?> stop() async {
    stopped = true;
    return started ? 'transcription.txt' : null;
  }

  @override
  Future<String?> saveSession() async {
    sessionSaved = true;
    return 'saved.txt';
  }

  @override
  Future<void> discardSession() async {
    sessionDiscarded = true;
  }
}

void main() {
  testWidgets('opens settings automatically when no key is saved', (
    WidgetTester tester,
  ) async {
    final store = _FakeApiKeyStore();

    await tester.pumpWidget(
      MaterialApp(
        home: SubtitleOverlay(
          keyStore: store,
          gemini: _FakeGeminiLiveService(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Gemini API Key'), findsOneWidget);
    expect(find.text('No key set'), findsOneWidget);
    expect(find.text('Start'), findsNothing);
    expect(find.text('Stop'), findsNothing);
  });

  testWidgets('saving a key persists it and starts listening automatically', (
    WidgetTester tester,
  ) async {
    final store = _FakeApiKeyStore();

    await tester.pumpWidget(
      MaterialApp(
        home: SubtitleOverlay(
          keyStore: store,
          gemini: _FakeGeminiLiveService(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'test-api-key');
    await tester.pump();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(store.key, 'test-api-key');
    expect(find.text('Gemini API Key'), findsNothing);
    expect(find.text('STARTING'), findsOneWidget);
    expect(find.text('MONO MODE'), findsOneWidget);
  });

  testWidgets('toggling microphone preference is persisted with the key', (
    WidgetTester tester,
  ) async {
    final store = _FakeApiKeyStore();

    await tester.pumpWidget(
      MaterialApp(
        home: SubtitleOverlay(
          keyStore: store,
          gemini: _FakeGeminiLiveService(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'saved-key');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('include-microphone-toggle')));
    await tester.pump();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(store.key, 'saved-key');
    expect(store.includeMic, isTrue);
    expect(store.showTranslation, isFalse);
  });

  testWidgets('show translation is off by default and can be enabled', (
    WidgetTester tester,
  ) async {
    final store = _FakeApiKeyStore();

    await tester.pumpWidget(
      MaterialApp(
        home: SubtitleOverlay(
          keyStore: store,
          gemini: _FakeGeminiLiveService(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final transcriptionToggle = find.byKey(
      const ValueKey('show-transcription-toggle'),
    );
    final translationToggle = find.byKey(
      const ValueKey('show-translation-toggle'),
    );
    expect(tester.widget<Checkbox>(transcriptionToggle).value, isTrue);
    expect(tester.widget<Checkbox>(translationToggle).value, isFalse);

    await tester.tap(transcriptionToggle);
    await tester.pump();
    expect(tester.widget<Checkbox>(transcriptionToggle).value, isTrue);

    await tester.enterText(find.byType(TextField), 'saved-key');
    await tester.pump();
    await tester.tap(translationToggle);
    await tester.pump();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(store.showTranslation, isTrue);
    expect(store.showTranscription, isTrue);
    expect(find.text('T-MODE'), findsOneWidget);
  });

  testWidgets('shows a separate translation box when translation is on', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(800, 160);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final store = _FakeApiKeyStore()
      ..key = 'saved-key'
      ..showTranslation = true;

    await tester.pumpWidget(
      MaterialApp(
        home: SubtitleOverlay(
          keyStore: store,
          gemini: _FakeGeminiLiveService(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('T-MODE'), findsOneWidget);
    expect(find.text('Translation…'), findsOneWidget);
    expect(find.byTooltip('Settings'), findsOneWidget);
    expect(find.byTooltip('Close'), findsOneWidget);
  });

  testWidgets('transcription can be turned off only when translation is on', (
    WidgetTester tester,
  ) async {
    final store = _FakeApiKeyStore();

    await tester.pumpWidget(
      MaterialApp(
        home: SubtitleOverlay(
          keyStore: store,
          gemini: _FakeGeminiLiveService(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final transcriptionToggle = find.byKey(
      const ValueKey('show-transcription-toggle'),
    );
    final translationToggle = find.byKey(
      const ValueKey('show-translation-toggle'),
    );

    await tester.enterText(find.byType(TextField), 'saved-key');
    await tester.pump();
    await tester.tap(translationToggle);
    await tester.pump();
    await tester.tap(transcriptionToggle);
    await tester.pump();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(store.showTranslation, isTrue);
    expect(store.showTranscription, isFalse);
  });

  testWidgets('translation-only mode shows translation in main subtitle area', (
    WidgetTester tester,
  ) async {
    final store = _FakeApiKeyStore()
      ..key = 'saved-key'
      ..showTranslation = true
      ..showTranscription = false;
    final gemini = _FakeGeminiLiveService();

    await tester.pumpWidget(
      MaterialApp(
        home: SubtitleOverlay(keyStore: store, gemini: gemini),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('TRANS MODE'), findsOneWidget);
    gemini.emitTranslation('Bonjour');
    await tester.pumpAndSettle();
    expect(find.text('Bonjour'), findsOneWidget);
  });

  testWidgets('target language defaults to French and can be saved', (
    WidgetTester tester,
  ) async {
    final store = _FakeApiKeyStore();
    final gemini = _FakeGeminiLiveService();

    await tester.pumpWidget(
      MaterialApp(
        home: SubtitleOverlay(keyStore: store, gemini: gemini),
      ),
    );
    await tester.pumpAndSettle();

    final dropdown = find.byKey(const ValueKey('target-language-dropdown'));
    expect(tester.widget<DropdownButton<String>>(dropdown).value, 'fr');

    await tester.enterText(find.byType(TextField), 'test-api-key');
    await tester.pump();
    await tester.tap(dropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text('German').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(store.targetLanguageCode, 'de');
    expect(gemini.connectedTargetLanguageCode, 'de');
  });

  testWidgets('settings panel fits the 800x160 window with language dropdown', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(800, 160);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        home: SubtitleOverlay(
          keyStore: _FakeApiKeyStore(),
          gemini: _FakeGeminiLiveService(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('target-language-dropdown')),
      findsOneWidget,
    );
  });

  testWidgets('interim source text is replaced by final text', (
    WidgetTester tester,
  ) async {
    final store = _FakeApiKeyStore()..key = 'saved-key';
    final gemini = _FakeGeminiLiveService();

    await tester.pumpWidget(
      MaterialApp(
        home: SubtitleOverlay(keyStore: store, gemini: gemini),
      ),
    );
    await tester.pumpAndSettle();

    expect(gemini.connectedModel, 'models/gemini-3.5-transcribe-live');

    gemini.emitInterimSubtitle('Hello wor');
    await tester.pumpAndSettle();
    expect(find.text('Hello wor'), findsOneWidget);

    gemini.emitInterimSubtitle('');
    gemini.emitSubtitle('Hello world');
    await tester.pumpAndSettle();

    expect(find.text('Hello wor'), findsNothing);
    expect(find.text('Hello world'), findsOneWidget);
  });

  testWidgets('interim translation is replaced by final translation', (
    WidgetTester tester,
  ) async {
    final store = _FakeApiKeyStore()
      ..key = 'saved-key'
      ..showTranslation = true;
    final gemini = _FakeGeminiLiveService();

    await tester.pumpWidget(
      MaterialApp(
        home: SubtitleOverlay(keyStore: store, gemini: gemini),
      ),
    );
    await tester.pumpAndSettle();

    expect(gemini.connectedModel, 'models/gemini-3.5-live-translate-preview');

    gemini.emitInterimTranslation('Bonjour le mon');
    await tester.pumpAndSettle();
    expect(find.text('Bonjour le mon'), findsOneWidget);

    gemini.emitInterimTranslation('');
    gemini.emitTranslation('Bonjour le monde');
    await tester.pumpAndSettle();

    expect(find.text('Bonjour le mon'), findsNothing);
    expect(find.text('Bonjour le monde'), findsOneWidget);
  });

  testWidgets('overlay exposes cursor-driven resize handles', (
    WidgetTester tester,
  ) async {
    final store = _FakeApiKeyStore()..key = 'saved-key';

    await tester.pumpWidget(
      MaterialApp(
        home: SubtitleOverlay(
          keyStore: store,
          gemini: _FakeGeminiLiveService(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(DragToResizeArea), findsOneWidget);
  });

  testWidgets('record button records transcription to a local file', (
    WidgetTester tester,
  ) async {
    final store = _FakeApiKeyStore()..key = 'saved-key';
    final gemini = _FakeGeminiLiveService();
    final recorder = _FakeTranscriptionRecorder();

    await tester.pumpWidget(
      MaterialApp(
        home: SubtitleOverlay(
          keyStore: store,
          gemini: gemini,
          recorder: recorder,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final recordButton = find.byKey(const ValueKey('record-transcription-button'));
    expect(find.byTooltip('Record transcription'), findsOneWidget);

    gemini.emitSubtitle('Hello before recording');
    await tester.pumpAndSettle();
    expect(recorder.lines, isEmpty);

    await tester.tap(recordButton);
    await tester.pumpAndSettle();
    expect(recorder.started, isTrue);
    expect(find.byTooltip('Stop recording'), findsOneWidget);

    gemini.emitInterimSubtitle('Partial wor');
    await tester.pumpAndSettle();
    expect(recorder.lines, isEmpty);

    gemini.emitInterimSubtitle('');
    gemini.emitSubtitle('Final line one');
    gemini.emitSubtitle('Final line two');
    await tester.pumpAndSettle();

    expect(recorder.lines, ['Final line one', 'Final line two']);

    await tester.tap(recordButton);
    await tester.pumpAndSettle();
    expect(recorder.stopped, isTrue);
    expect(find.byTooltip('Record transcription'), findsOneWidget);

    gemini.emitSubtitle('After stopping');
    await tester.pumpAndSettle();
    expect(recorder.lines, ['Final line one', 'Final line two']);
  });

  test('TranscriptionRecorder writes final lines into a local file', () async {
    final dir = await Directory.systemTemp.createTemp('poly_cript_recorder_');
    addTearDown(() async {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });

    final recorder = TranscriptionRecorder(documentsDirectory: () async => dir);
    final path = await recorder.start();
    expect(recorder.isRecording, isTrue);
    expect(path, contains('poly_cript'));
    expect(path, endsWith('.txt'));

    recorder.record('Bonjour,');
    recorder.record('ça va');
    recorder.record('très bien !');
    await recorder.stop();

    expect(recorder.isRecording, isFalse);
    expect(await File(path).readAsString(), 'Bonjour, ça va très bien !\n');
  });

  test('TranscriptionRecorder assembles streamed fragments into sentences', () async {
    final dir = await Directory.systemTemp.createTemp('poly_cript_recorder_');
    addTearDown(() async {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });

    final recorder = TranscriptionRecorder(
      documentsDirectory: () async => dir,
      idleFlushDelay: const Duration(seconds: 10),
    );
    addTearDown(() async {
      await recorder.stop();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final path = await recorder.start();

    recorder.record('on my floor');
    recorder.record('while another');
    recorder.record('studied the staircase.');
    recorder.record('and made the');
    recorder.record('expression of a man');

    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(
      await File(path).readAsString(),
      'on my floor while another studied the staircase.\n',
    );

    await recorder.stop();
    expect(
      await File(path).readAsString(),
      'on my floor while another studied the staircase.\n'
      'and made the expression of a man\n',
    );
  });

  testWidgets('records only source transcription, never translation', (
    WidgetTester tester,
  ) async {
    final store = _FakeApiKeyStore()
      ..key = 'saved-key'
      ..showTranslation = true
      ..showTranscription = true;
    final gemini = _FakeGeminiLiveService();
    final recorder = _FakeTranscriptionRecorder();

    await tester.pumpWidget(
      MaterialApp(
        home: SubtitleOverlay(
          keyStore: store,
          gemini: gemini,
          recorder: recorder,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('record-transcription-button')));
    await tester.pumpAndSettle();

    gemini.emitSubtitle('Hello world');
    gemini.emitTranslation('Bonjour le monde');
    await tester.pumpAndSettle();

    expect(recorder.lines, ['Hello world']);
  });

  testWidgets('scroll view keeps full session transcription beyond 300 chars', (
    WidgetTester tester,
  ) async {
    final store = _FakeApiKeyStore()..key = 'saved-key';
    final gemini = _FakeGeminiLiveService();
    final recorder = _FakeTranscriptionRecorder();

    await tester.pumpWidget(
      MaterialApp(
        home: SubtitleOverlay(
          keyStore: store,
          gemini: gemini,
          recorder: recorder,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final first = 'START_OF_SESSION.';
    final middle = List.generate(30, (i) => 'Sentence number $i is here.').join(' ');
    gemini.emitSubtitle(first);
    await tester.pumpAndSettle();
    gemini.emitSubtitle(middle);
    await tester.pumpAndSettle();

    final view = tester.widget<SingleChildScrollView>(
      find.byKey(const ValueKey('subtitle-scroll-view')),
    );
    final message = (view.child as Text).data!;
    expect(message.startsWith(first), isTrue);
    expect(message.length, greaterThan(300));
    expect(view.controller!.position.maxScrollExtent, greaterThan(0));
  });

  testWidgets('close button saves session transcription when confirmed', (
    WidgetTester tester,
  ) async {
    final store = _FakeApiKeyStore()..key = 'saved-key';
    final gemini = _FakeGeminiLiveService();
    final recorder = _FakeTranscriptionRecorder();

    await tester.pumpWidget(
      MaterialApp(
        home: SubtitleOverlay(
          keyStore: store,
          gemini: gemini,
          recorder: recorder,
        ),
      ),
    );
    await tester.pumpAndSettle();

    gemini.emitSubtitle('Keep this sentence.');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('close-button')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('save-transcription-dialog')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('save-transcription-save-button')));
    await tester.pumpAndSettle();

    expect(recorder.sessionSaved, isTrue);
    expect(recorder.sessionDiscarded, isTrue);
  });

  testWidgets('close button discards session transcription when declined', (
    WidgetTester tester,
  ) async {
    final store = _FakeApiKeyStore()..key = 'saved-key';
    final gemini = _FakeGeminiLiveService();
    final recorder = _FakeTranscriptionRecorder();

    await tester.pumpWidget(
      MaterialApp(
        home: SubtitleOverlay(
          keyStore: store,
          gemini: gemini,
          recorder: recorder,
        ),
      ),
    );
    await tester.pumpAndSettle();

    gemini.emitSubtitle('Discard this sentence.');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('close-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('save-transcription-discard-button')));
    await tester.pumpAndSettle();

    expect(recorder.sessionSaved, isFalse);
    expect(recorder.sessionDiscarded, isTrue);
  });

  testWidgets('cancel on close prompt keeps session open', (
    WidgetTester tester,
  ) async {
    final store = _FakeApiKeyStore()..key = 'saved-key';
    final gemini = _FakeGeminiLiveService();
    final recorder = _FakeTranscriptionRecorder();

    await tester.pumpWidget(
      MaterialApp(
        home: SubtitleOverlay(
          keyStore: store,
          gemini: gemini,
          recorder: recorder,
        ),
      ),
    );
    await tester.pumpAndSettle();

    gemini.emitSubtitle('Still here.');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('close-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('save-transcription-cancel-button')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('save-transcription-dialog')), findsNothing);
    expect(recorder.sessionSaved, isFalse);
    expect(recorder.sessionDiscarded, isFalse);
  });

  test('TranscriptionRecorder saves and deletes session files', () async {
    final temp = await Directory.systemTemp.createTemp('poly_cript_session_');
    final docs = await Directory.systemTemp.createTemp('poly_cript_docs_');
    addTearDown(() async {
      if (temp.existsSync()) temp.deleteSync(recursive: true);
      if (docs.existsSync()) docs.deleteSync(recursive: true);
    });

    final recorder = TranscriptionRecorder(
      documentsDirectory: () async => docs,
      temporaryDirectory: temp,
      idleFlushDelay: const Duration(seconds: 10),
    );
    await recorder.startSession();
    final sessionPath = recorder.sessionFilePath!;
    expect(File(sessionPath).existsSync(), isTrue);

    recorder.record('First sentence.');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(recorder.hasSessionContent, isTrue);
    expect(await File(sessionPath).readAsString(), 'First sentence.\n');

    final savedPath = await recorder.saveSession();
    expect(savedPath, isNotNull);
    expect(File(savedPath!).existsSync(), isTrue);
    expect(await File(savedPath).readAsString(), 'First sentence.\n');
    expect(File(sessionPath).existsSync(), isFalse);

    await recorder.startSession();
    final secondPath = recorder.sessionFilePath!;
    recorder.record('Temporary sentence.');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await recorder.discardSession();
    expect(File(secondPath).existsSync(), isFalse);
  });

  testWidgets('save transcription prompt fits the 800x160 window', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(800, 160);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final store = _FakeApiKeyStore()..key = 'saved-key';
    final gemini = _FakeGeminiLiveService();
    final recorder = _FakeTranscriptionRecorder();

    await tester.pumpWidget(
      MaterialApp(
        home: SubtitleOverlay(
          keyStore: store,
          gemini: gemini,
          recorder: recorder,
        ),
      ),
    );
    await tester.pumpAndSettle();

    gemini.emitSubtitle('Keep this sentence.');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('close-button')));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('save-transcription-dialog')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('save-transcription-cancel-button')));
    await tester.pumpAndSettle();
  });

  test('model constants remain unchanged and switch by mode', () async {
    final service = GeminiLiveService();

    expect(GeminiLiveService.modelTranscribe, 'gemini-3.5-transcribe-live');
    expect(
      GeminiLiveService.modelLiveTranslate,
      'gemini-3.5-live-translate-preview',
    );
    expect(service.modelForMode(false), 'models/gemini-3.5-transcribe-live');
    expect(
      service.modelForMode(true),
      'models/gemini-3.5-live-translate-preview',
    );

    await service.dispose();
  });
}
