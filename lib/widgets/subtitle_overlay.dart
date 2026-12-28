// ignore_for_file: deprecated_member_use

import 'dart:async';
import 'dart:typed_data';

import 'package:desktop_audio_capture/audio_capture.dart';
import 'package:flutter/material.dart';
import 'package:window_manager/legacy.dart';

import '../services/api_key_store.dart';
import '../services/audio_mixer.dart';
import '../services/gemini_live_service.dart';
import '../services/transcription_recorder.dart';
import '../services/translation_languages.dart';
import 'settings_panel.dart';

/// Floating subtitle pill shown in the transparent, always-on-top overlay
/// window.
class SubtitleOverlay extends StatefulWidget {
  const SubtitleOverlay({
    super.key,
    this.keyStore,
    this.gemini,
    this.recorder,
  });

  /// Injectable storage, primarily for tests.
  final ApiKeyStore? keyStore;

  /// Injectable Gemini client, primarily for tests.
  final GeminiLiveService? gemini;

  /// Injectable recorder, primarily for tests.
  final TranscriptionRecorder? recorder;

  @override
  State<SubtitleOverlay> createState() => _SubtitleOverlayState();
}

class _SubtitleOverlayState extends State<SubtitleOverlay> {
  late final GeminiLiveService _gemini;
  late final ApiKeyStore _keyStore;
  late final TranscriptionRecorder _recorder;
  final PcmMixer _mixer = PcmMixer();

  StreamSubscription<String>? _subtitleSub;
  StreamSubscription<String>? _translationSub;
  StreamSubscription<String>? _interimSubtitleSub;
  StreamSubscription<String>? _interimTranslationSub;
  StreamSubscription<GeminiLiveState>? _stateSub;
  StreamSubscription<String>? _errorSub;
  StreamSubscription<Uint8List>? _audioSub;

  SystemAudioCapture? _systemCapture;
  MicAudioCapture? _micCapture;

  bool _isListening = false;
  bool _isSettingsOpen = false;
  bool _hasSavedKey = false;
  bool _includeMicrophone = false;
  bool _showTranslation = false;
  bool _showTranscription = true;
  bool _isRecording = false;
  bool _closeRequested = false;
  String _targetLanguageCode = defaultTargetLanguageCode;
  String _subtitle = '';
  String _translation = '';
  String _interimSubtitle = '';
  String _interimTranslation = '';
  String? _errorMessage;
  GeminiLiveState _connectionState = GeminiLiveState.disconnected;

  @override
  void initState() {
    super.initState();
    _gemini = widget.gemini ?? GeminiLiveService();
    _keyStore = widget.keyStore ?? ApiKeyStore();
    _recorder = widget.recorder ?? TranscriptionRecorder();

    _windowListener = _WindowCloseListener(_requestClose);
    windowManager.addListener(_windowListener);
    unawaited(windowManager.setPreventClose(true));

    _subtitleSub = _gemini.subtitleStream.listen((text) {
      if (!mounted) return;
      _recorder.record(text);
      setState(() => _subtitle = _appendSubtitle(_subtitle, text));
    });
    _translationSub = _gemini.translationStream.listen((text) {
      if (!mounted) return;
      setState(() => _translation = _appendSubtitle(_translation, text));
    });
    _interimSubtitleSub = _gemini.interimSubtitleStream.listen((text) {
      if (!mounted) return;
      setState(() => _interimSubtitle = text);
    });
    _interimTranslationSub = _gemini.interimTranslationStream.listen((text) {
      if (!mounted) return;
      setState(() => _interimTranslation = text);
    });
    _stateSub = _gemini.stateStream.listen((state) {
      if (!mounted) return;
      setState(() => _connectionState = state);
    });
    _errorSub = _gemini.errorStream.listen((message) {
      if (!mounted) return;
      setState(() => _errorMessage = message);
    });

    unawaited(_loadSettings());
  }

  late final WindowListener _windowListener;

  @override
  void dispose() {
    windowManager.removeListener(_windowListener);
    _subtitleSub?.cancel();
    _translationSub?.cancel();
    _interimSubtitleSub?.cancel();
    _interimTranslationSub?.cancel();
    _stateSub?.cancel();
    _errorSub?.cancel();
    unawaited(_stopCapture());
    unawaited(_recorder.stop());
    unawaited(_recorder.discardSession());
    unawaited(_gemini.dispose());
    super.dispose();
  }

  Future<void> _loadSettings() async {
    try {
      final key = await _keyStore.readKey();
      final includeMic = await _keyStore.readIncludeMicrophone();
      final showTranslation = await _keyStore.readShowTranslation();
      final showTranscription = await _keyStore.readShowTranscription();
      final targetLanguage = await _keyStore.readTargetLanguage();
      if (!mounted) return;
      setState(() {
        _hasSavedKey = key != null;
        _includeMicrophone = includeMic;
        _showTranslation = showTranslation;
        _showTranscription = showTranslation ? showTranscription : true;
        _targetLanguageCode = targetLanguage;
      });
      await _startListening();
    } catch (_) {
      // Storage unavailable (e.g. widget tests); stay idle.
    }
  }

  Future<void> _startListening() async {
    if (_isListening) return;

    String? key;
    try {
      key = await _keyStore.readKey();
    } catch (_) {
      key = null;
    }

    if (!mounted) return;

    if (key == null) {
      setState(() {
        _isSettingsOpen = true;
        _errorMessage = 'Add your Gemini API key in Settings.';
      });
      return;
    }

    setState(() {
      _isListening = true;
      _isSettingsOpen = false;
      _errorMessage = null;
      _subtitle = '';
      _translation = '';
      _interimSubtitle = '';
      _interimTranslation = '';
    });

    try {
      await _recorder.startSession();
    } catch (_) {}

    await _gemini.connect(
      key,
      showTranslation: _showTranslation,
      targetLanguageCode: _targetLanguageCode,
    );
    await _startCapture();
  }

  Future<void> _stopListening() async {
    if (!_isListening) return;
    setState(() => _isListening = false);
    await _stopCapture();
    await _gemini.disconnect();
  }

  Future<void> _startCapture() async {
    await _stopCapture();

    final sources = <Stream<Uint8List>>[];

    try {
      // Request a rate above any common device mix rate so the plugin forwards
      // every captured frame instead of truncating them. The actual rate is
      // inferred and resampled to 16 kHz below.
      final system = SystemAudioCapture(
        config: SystemAudioConfig(sampleRate: 192000, channels: 1),
      );
      await system.startCapture();
      _systemCapture = system;
      final stream = system.audioStream;
      if (stream != null) {
        sources.add(resampleSystemAudio(stream));
      }
    } catch (error) {
      _setError('System audio capture failed: $error');
    }

    if (_includeMicrophone) {
      try {
        final mic = MicAudioCapture(
          config: MicAudioConfig(sampleRate: 16000, channels: 1, bitDepth: 16),
        );
        await mic.startCapture();
        _micCapture = mic;
        final stream = mic.audioStream;
        if (stream != null) sources.add(stream);
      } catch (error) {
        _setError('Microphone capture failed: $error');
      }
    }

    if (sources.isEmpty) return;

    _audioSub = _mixer
        .mixStreams(sources)
        .listen((chunk) => _gemini.sendAudioChunk(chunk));
  }

  Future<void> _stopCapture() async {
    await _audioSub?.cancel();
    _audioSub = null;

    final system = _systemCapture;
    _systemCapture = null;
    if (system != null) {
      try {
        await system.stopCapture();
      } catch (_) {}
    }

    final mic = _micCapture;
    _micCapture = null;
    if (mic != null) {
      try {
        await mic.stopCapture();
      } catch (_) {}
    }
  }

  Future<void> _openSettings() async {
    var hasKey = _hasSavedKey;
    try {
      hasKey = (await _keyStore.readKey()) != null;
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _hasSavedKey = hasKey;
      _isSettingsOpen = true;
      _errorMessage = null;
    });
  }

  Future<void> _saveSettings(
    String? apiKey,
    bool includeMic,
    bool showTranslation,
    bool showTranscription,
    String targetLanguageCode,
  ) async {
    final effectiveShowTranscription = showTranslation ? showTranscription : true;
    try {
      if (apiKey != null) {
        await _keyStore.saveKey(apiKey);
      }
      await _keyStore.setIncludeMicrophone(includeMic);
      await _keyStore.setShowTranslation(showTranslation);
      await _keyStore.setShowTranscription(effectiveShowTranscription);
      await _keyStore.setTargetLanguage(targetLanguageCode);
    } catch (error) {
      _setError('Could not save settings: $error');
      return;
    }

    if (!mounted) return;
    setState(() {
      if (apiKey != null) _hasSavedKey = true;
      _includeMicrophone = includeMic;
      _showTranslation = showTranslation;
      _showTranscription = effectiveShowTranscription;
      _targetLanguageCode = targetLanguageCode;
      _isSettingsOpen = false;
      _errorMessage = null;
    });

    if (_isListening) {
      await _stopListening();
    }
    await _startListening();
  }

  Future<void> _removeKey() async {
    try {
      await _keyStore.clearKey();
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _hasSavedKey = false;
      _isSettingsOpen = false;
    });
    if (_isListening) {
      await _stopListening();
    }
  }

  Future<void> _toggleRecording() async {
    if (_isRecording) {
      await _recorder.stop();
      if (!mounted) return;
      setState(() => _isRecording = false);
      return;
    }

    try {
      await _recorder.start();
    } catch (error) {
      _setError('Could not start recording: $error');
      return;
    }
    if (!mounted) {
      await _recorder.stop();
      return;
    }
    setState(() {
      _isRecording = true;
      _errorMessage = null;
    });
  }

  Future<void> _requestClose() async {
    if (_closeRequested || !mounted) return;
    _closeRequested = true;

    var hasContent = false;
    try {
      hasContent = _recorder.hasSessionContent;
    } catch (_) {}
    if (!mounted) return;

    if (hasContent) {
      final choice = await showDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (context) => AlertDialog(
          key: const ValueKey('save-transcription-dialog'),
          title: const Text(
            'Save transcription?',
            style: TextStyle(fontSize: 16),
          ),
          content: const Text(
            'Keep this session\'s transcription?',
            style: TextStyle(fontSize: 13),
          ),
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 20,
            vertical: 8,
          ),
          actionsPadding: const EdgeInsets.symmetric(
            horizontal: 8,
            vertical: 4,
          ),
          actions: [
            TextButton(
              key: const ValueKey('save-transcription-discard-button'),
              onPressed: () => Navigator.pop(context, 'discard'),
              child: const Text("Don't save"),
            ),
            TextButton(
              key: const ValueKey('save-transcription-cancel-button'),
              onPressed: () => Navigator.pop(context, 'cancel'),
              child: const Text('Cancel'),
            ),
            TextButton(
              key: const ValueKey('save-transcription-save-button'),
              onPressed: () => Navigator.pop(context, 'save'),
              child: const Text('Save'),
            ),
          ],
        ),
      );

      if (!mounted) return;
      if (choice == null || choice == 'cancel') {
        _closeRequested = false;
        return;
      }
      try {
        if (choice == 'save') {
          await _recorder.saveSession();
        } else {
          await _recorder.discardSession();
        }
      } catch (_) {}
    }

    await _finishClose();
  }

  Future<void> _finishClose() async {
    try {
      await _recorder.discardSession();
    } catch (_) {}
    await windowManager.setPreventClose(false);
    await windowManager.destroy();
  }

  void _setError(String message) {
    if (!mounted) return;
    setState(() => _errorMessage = message);
  }

  String _appendSubtitle(String current, String chunk) {
    final combined = current.isEmpty ? chunk : '$current $chunk';
    return combined.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  String get _statusLabel {
    switch (_connectionState) {
      case GeminiLiveState.connecting:
        return 'CONNECTING';
      case GeminiLiveState.reconnecting:
        return 'RECONNECTING';
      case GeminiLiveState.connected:
        return 'LISTENING';
      case GeminiLiveState.error:
        return 'ERROR';
      case GeminiLiveState.disconnected:
        return _isListening ? 'STARTING' : 'IDLE';
    }
  }

  Color get _statusColor {
    switch (_connectionState) {
      case GeminiLiveState.connected:
        return const Color(0xFF34C759);
      case GeminiLiveState.connecting:
      case GeminiLiveState.reconnecting:
        return const Color(0xFFFFB020);
      case GeminiLiveState.error:
        return const Color(0xFFFF453A);
      case GeminiLiveState.disconnected:
        return _isListening
            ? const Color(0xFFFFB020)
            : Colors.white.withOpacity(0.38);
    }
  }

  String get _displaySubtitle => _interimSubtitle.isEmpty
      ? _subtitle
      : _appendSubtitle(_subtitle, _interimSubtitle);

  String get _displayTranslation => _interimTranslation.isEmpty
      ? _translation
      : _appendSubtitle(_translation, _interimTranslation);

  String get _message {
    if (_showTranscription && _displaySubtitle.isNotEmpty) {
      return _displaySubtitle;
    }
    if (!_showTranscription && _showTranslation && _displayTranslation.isNotEmpty) {
      return _displayTranslation;
    }
    if (_errorMessage != null) return _errorMessage!;
    if (_isListening) return 'Listening for subtitles…';
    return 'Add your Gemini API key in Settings';
  }

  bool get _messageIsError {
    final hasPrimaryText = _showTranscription
        ? _displaySubtitle.isNotEmpty
        : (_showTranslation && _displayTranslation.isNotEmpty);
    return !hasPrimaryText && _errorMessage != null;
  }

  bool get _primaryIsInterim =>
      _showTranscription ? _interimSubtitle.isNotEmpty : _interimTranslation.isNotEmpty;

  @override
  Widget build(BuildContext context) {
    final Widget view;
    if (_isSettingsOpen) {
      view = Scaffold(
        backgroundColor: Colors.transparent,
        body: Center(
          child: SettingsPanel(
            hasSavedKey: _hasSavedKey,
            includeMicrophone: _includeMicrophone,
            showTranslation: _showTranslation,
            showTranscription: _showTranscription,
            targetLanguageCode: _targetLanguageCode,
            onSave:
                (
                  apiKey,
                  includeMic,
                  showTranslation,
                  showTranscription,
                  targetLanguageCode,
                ) => unawaited(
                  _saveSettings(
                    apiKey,
                    includeMic,
                    showTranslation,
                    showTranscription,
                    targetLanguageCode,
                  ),
                ),
            onRemove: () => unawaited(_removeKey()),
            onCancel: () => setState(() => _isSettingsOpen = false),
          ),
        ),
      );
    } else {
      view = Scaffold(
        backgroundColor: Colors.transparent,
        body: Stack(
          children: [
            Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 14,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black.withOpacity(0.75),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: Colors.white.withOpacity(0.08),
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withOpacity(0.35),
                            blurRadius: 24,
                            offset: const Offset(0, 8),
                          ),
                        ],
                      ),
                      child: Row(
                        children: [
                          Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  AnimatedContainer(
                                    duration: const Duration(milliseconds: 200),
                                    width: 7,
                                    height: 7,
                                    decoration: BoxDecoration(
                                      color: _statusColor,
                                      shape: BoxShape.circle,
                                    ),
                                  ),
                                  const SizedBox(width: 4),
                                  Text(
                                    _statusLabel,
                                    style: TextStyle(
                                      color: Colors.white.withOpacity(0.7),
                                      fontSize: 9,
                                      fontWeight: FontWeight.w700,
                                      letterSpacing: 0.8,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 2),
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  IconButton(
                                    key: const ValueKey('record-transcription-button'),
                                    tooltip: _isRecording
                                        ? 'Stop recording'
                                        : 'Record transcription',
                                    onPressed: () => unawaited(_toggleRecording()),
                                    padding: EdgeInsets.zero,
                                    constraints: const BoxConstraints(
                                      minWidth: 28,
                                      minHeight: 28,
                                    ),
                                    icon: Icon(
                                      _isRecording
                                          ? Icons.stop_circle
                                          : Icons.fiber_manual_record,
                                      size: 20,
                                      color: _isRecording
                                          ? const Color(0xFFFF453A)
                                          : Colors.white70,
                                    ),
                                  ),
                                  const _DragHandle(),
                                ],
                              ),
                            ],
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: _SubtitleText(
                              message: _message,
                              isError: _messageIsError,
                              isInterim: _primaryIsInterim,
                            ),
                          ),
                          const SizedBox(width: 14),
                          IconButton(
                            tooltip: 'Settings',
                            onPressed: () => unawaited(_openSettings()),
                            icon: const Icon(
                              Icons.settings,
                              size: 20,
                              color: Colors.white70,
                            ),
                          ),
                          IconButton(
                            key: const ValueKey('close-button'),
                            tooltip: 'Close',
                            onPressed: () => unawaited(_requestClose()),
                            icon: const Icon(
                              Icons.close,
                              size: 20,
                              color: Colors.white70,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (_showTranslation && _showTranscription) ...[
                      const SizedBox(height: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black.withOpacity(0.6),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: Colors.white.withOpacity(0.08),
                          ),
                        ),
                        child: _TranslationText(
                          text: _displayTranslation,
                          isInterim: _interimTranslation.isNotEmpty,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            Positioned(
              top: 8,
              left: 14,
              child: _ModeBadge(
                showTranslation: _showTranslation,
                showTranscription: _showTranscription,
              ),
            ),
          ],
        ),
      );
    }

    return DragToResizeArea(resizeEdgeSize: 8, child: view);
  }
}

class _WindowCloseListener with WindowListener {
  _WindowCloseListener(this._onClose);

  final void Function() _onClose;

  @override
  void onWindowClose() => _onClose();
}

/// Small indicator in the top-left corner describing the current output mode.
class _ModeBadge extends StatelessWidget {
  const _ModeBadge({
    required this.showTranslation,
    required this.showTranscription,
  });

  final bool showTranslation;
  final bool showTranscription;

  @override
  Widget build(BuildContext context) {
    final label = !showTranslation
        ? 'MONO MODE'
        : (showTranscription ? 'T-MODE' : 'TRANS MODE');
    final color = !showTranslation
        ? const Color(0xFFFF453A)
        : (showTranscription
              ? const Color(0xFF34C759)
              : const Color(0xFF64D2FF));

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: Colors.black.withOpacity(0.55),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withOpacity(0.45)),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontSize: 10,
          fontWeight: FontWeight.w700,
          letterSpacing: 1.1,
        ),
      ),
    );
  }
}

/// Drag handle that lets the user reposition the overlay window.
class _DragHandle extends StatelessWidget {
  const _DragHandle();

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: 'Drag to move the subtitle window',
      child: MouseRegion(
        cursor: SystemMouseCursors.grab,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onPanStart: (_) => windowManager.startDragging(),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 12),
            child: Icon(
              Icons.drag_indicator,
              color: Colors.white.withOpacity(0.6),
              size: 26,
            ),
          ),
        ),
      ),
    );
  }
}

class _SubtitleText extends StatefulWidget {
  const _SubtitleText({
    required this.message,
    required this.isError,
    this.isInterim = false,
  });

  final String message;
  final bool isError;
  final bool isInterim;

  @override
  State<_SubtitleText> createState() => _SubtitleTextState();
}

class _SubtitleTextState extends State<_SubtitleText> {
  static const double _lineHeight = 18 * 1.25;
  static const double _visibleLines = 2;

  final ScrollController _scrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    _scrollToEnd();
  }

  @override
  void didUpdateWidget(_SubtitleText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.message != widget.message) {
      _scrollToEnd(
        animate: oldWidget.message.isNotEmpty && widget.message.isNotEmpty,
      );
    }
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _scrollToEnd({bool animate = false}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      final position = _scrollController.position;
      if (position.maxScrollExtent <= 0) return;
      if (position.pixels < position.maxScrollExtent - 48) return;
      final target = position.maxScrollExtent;
      if (!animate) {
        _scrollController.jumpTo(target);
        return;
      }
      _scrollController.animateTo(
        target,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                color: widget.statusColor,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 8),
            Text(
              widget.statusLabel,
              style: TextStyle(
                color: Colors.white.withOpacity(0.7),
                fontSize: 11,
                fontWeight: FontWeight.w700,
                letterSpacing: 1.2,
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        ConstrainedBox(
          constraints: const BoxConstraints(
            maxHeight: _lineHeight * _visibleLines,
          ),
          child: Scrollbar(
            controller: _scrollController,
            thumbVisibility: true,
            child: SingleChildScrollView(
              key: const ValueKey('subtitle-scroll-view'),
              controller: _scrollController,
              child: Text(
                widget.message,
                style: TextStyle(
                  color: widget.isError
                      ? const Color(0xFFFF8A80)
                      : Colors.white.withOpacity(widget.isInterim ? 0.82 : 1),
                  fontSize: 18,
                  fontWeight: FontWeight.w500,
                  fontStyle: widget.isInterim
                      ? FontStyle.italic
                      : FontStyle.normal,
                  height: 1.25,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Single-line, auto-scrolling view of the translated text.
class _TranslationText extends StatefulWidget {
  const _TranslationText({required this.text, this.isInterim = false});

  final String text;
  final bool isInterim;

  @override
  State<_TranslationText> createState() => _TranslationTextState();
}

class _TranslationTextState extends State<_TranslationText> {
  static const double _lineHeight = 15 * 1.3;

  final ScrollController _scrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    _scrollToEnd();
  }

  @override
  void didUpdateWidget(_TranslationText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text) {
      _scrollToEnd(
        animate: oldWidget.text.isNotEmpty && widget.text.isNotEmpty,
      );
    }
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _scrollToEnd({bool animate = false}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      final target = _scrollController.position.maxScrollExtent;
      if (!animate) {
        _scrollController.jumpTo(target);
        return;
      }
      _scrollController.animateTo(
        target,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final hasText = widget.text.isNotEmpty;

    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: _lineHeight),
      child: SingleChildScrollView(
        controller: _scrollController,
        child: Text(
          hasText ? widget.text : 'Translation…',
          style: TextStyle(
            color: hasText
                ? const Color(0xFFB8F5C8)
                      .withOpacity(widget.isInterim ? 0.82 : 1)
                : Colors.white.withOpacity(0.4),
            fontSize: 15,
            fontWeight: FontWeight.w500,
            fontStyle: hasText && widget.isInterim
                ? FontStyle.italic
                : FontStyle.normal,
            height: 1.3,
          ),
        ),
      ),
    );
  }
}
