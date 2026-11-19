import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:speech_to_text/speech_to_text.dart' as stt;
import 'package:yoked_in/ai/characters/character_ai_service.dart';
import 'package:yoked_in/ai/characters/character_model.dart';
import 'package:yoked_in/ai/characters/characters_service.dart';
import 'package:yoked_in/ai/characters/chat/character_chat_service.dart';
import 'package:yoked_in/ai/characters/calls/speech_energy_tracker.dart';
import 'package:yoked_in/ai/characters/chat/character_memory_service.dart';
import 'package:yoked_in/ai/characters/expression/character_expression.dart';
import 'package:yoked_in/ai/characters/voice/character_voice_controller.dart';

enum CharacterCallStatus {
  connecting,
  listening,
  thinking,
  speaking,
  ended,
}

class CharacterCallState {
  const CharacterCallState({
    required this.status,
    this.currentTranscript = '',
    this.characterSubtitle = '',
    this.duration = Duration.zero,
    this.isMuted = false,
    this.isSpeakerOn = true,
    this.errorMessage,
    this.voiceNotice,
    this.sttAvailable = true,
    this.expression = CharacterExpression.neutral,
  });

  final CharacterCallStatus status;
  final String currentTranscript;
  final String characterSubtitle;
  final Duration duration;
  final bool isMuted;
  final bool isSpeakerOn;
  final String? errorMessage;

  /// Explains a voice fallback, for example when the saved accent is not
  /// installed on this device.
  final String? voiceNotice;

  final bool sttAvailable;

  /// How the character is currently playing its last reply. Kept on the state
  /// so both call screens animate the same way; it stays at its last value
  /// while listening, because posture does not reset between turns.
  final CharacterExpression expression;

  bool get isConnecting => status == CharacterCallStatus.connecting;
  bool get isListening => status == CharacterCallStatus.listening;
  bool get isThinking => status == CharacterCallStatus.thinking;
  bool get isSpeaking => status == CharacterCallStatus.speaking;
  bool get isEnded => status == CharacterCallStatus.ended;

  CharacterCallState copyWith({
    CharacterCallStatus? status,
    String? currentTranscript,
    String? characterSubtitle,
    Duration? duration,
    bool? isMuted,
    bool? isSpeakerOn,
    String? errorMessage,
    String? voiceNotice,
    bool? sttAvailable,
    CharacterExpression? expression,
  }) {
    return CharacterCallState(
      status: status ?? this.status,
      currentTranscript: currentTranscript ?? this.currentTranscript,
      characterSubtitle: characterSubtitle ?? this.characterSubtitle,
      duration: duration ?? this.duration,
      isMuted: isMuted ?? this.isMuted,
      isSpeakerOn: isSpeakerOn ?? this.isSpeakerOn,
      errorMessage: errorMessage,
      voiceNotice: voiceNotice ?? this.voiceNotice,
      sttAvailable: sttAvailable ?? this.sttAvailable,
      expression: expression ?? this.expression,
    );
  }
}

/// Controller managing STT, TTS, LLM conversational turns, and call timer.
class CharacterCallController extends StateNotifier<CharacterCallState> {
  CharacterCallController({
    required this.characterId,
    required this.character,
    required this.ref,
    required this.isVideoCall,
  }) : super(const CharacterCallState(status: CharacterCallStatus.connecting)) {
    _init();
  }

  final String characterId;
  final AiCharacter? character;
  final Ref ref;
  final bool isVideoCall;

  final FlutterTts _flutterTts = FlutterTts();
  final stt.SpeechToText _speechToText = stt.SpeechToText();

  /// Speaking energy for the portrait's mouth shading. Sampled per frame by
  /// the animator; it is not part of [state] so a 60 fps mouth never causes a
  /// Riverpod rebuild of the whole call screen.
  final SpeechEnergyTracker _speechEnergy = SpeechEnergyTracker();

  SpeechEnergyTracker get speechEnergy => _speechEnergy;

  Timer? _callTimer;
  Timer? _connectTimer;
  Timer? _silenceTimer;
  String? _conversationId;
  bool _isDisposed = false;

  Future<void> _init() async {
    try {
      // 1. Ensure Firestore conversation exists
      final chatService = ref.read(characterChatServiceProvider);
      _conversationId = await chatService.ensureConversation(
        characterId: characterId,
        characterName: character?.name ?? 'Character',
        characterImageKey: character?.imageKey ?? '',
      );

      // 2. Setup TTS
      await _setupTts();

      // 3. Setup STT & Microphone permission
      await _setupStt();

      // 4. Simulate realistic call pickup after 1.5 seconds
      _connectTimer = Timer(const Duration(milliseconds: 1500), () {
        if (_isDisposed) return;
        _startCallTimer();
        _greetUser();
      });
    } catch (e) {
      debugPrint('Character call init error: $e');
      if (!_isDisposed) {
        state = state.copyWith(
          status: CharacterCallStatus.listening,
          errorMessage: 'Could not connect. You can tap to talk.',
        );
      }
    }
  }

  Future<void> _setupTts() async {
    try {
      // Accent, voice, rate and pitch all come from the character's saved
      // voice settings, with the resolver handling what this device lacks.
      final resolved = await ref
          .read(characterVoiceControllerProvider)
          .applyTo(_flutterTts, character);

      if (!_isDisposed && (resolved.notice ?? '').isNotEmpty) {
        state = state.copyWith(voiceNotice: resolved.notice);
      }

      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS) {
        await _flutterTts.setSharedInstance(true);
        await _flutterTts.setIosAudioCategory(
          IosTextToSpeechAudioCategory.playAndRecord,
          [
            IosTextToSpeechAudioCategoryOptions.defaultToSpeaker,
            IosTextToSpeechAudioCategoryOptions.allowBluetooth,
            IosTextToSpeechAudioCategoryOptions.allowBluetoothA2DP,
          ],
        );
      }

      _flutterTts.setStartHandler(() {
        if (!_isDisposed && state.status != CharacterCallStatus.ended) {
          state = state.copyWith(status: CharacterCallStatus.speaking);
        }
      });

      // Word progress is available on Android and iOS. Web does not report it,
      // and there the tracker's time-estimated envelope drives the mouth.
      // A platform that ignores the handler simply never calls it.
      _flutterTts.setProgressHandler(
        (String text, int startOffset, int endOffset, String word) {
          if (_isDisposed) return;
          _speechEnergy.onProgress(
            startOffset: startOffset,
            endOffset: endOffset,
          );
        },
      );

      _flutterTts.setCompletionHandler(() {
        if (_isDisposed) return;
        // Close the mouth before anything else can read it.
        _speechEnergy.finish();
        if (state.status != CharacterCallStatus.ended) {
          // Finished speaking -> listen for user's response
          _startListening();
        }
      });

      _flutterTts.setErrorHandler((dynamic msg) {
        debugPrint('TTS Error: $msg');
        if (_isDisposed) return;
        _speechEnergy.finish();
        if (state.status != CharacterCallStatus.ended) {
          _startListening();
        }
      });

      _flutterTts.setCancelHandler(() {
        if (!_isDisposed) _speechEnergy.finish();
      });
    } catch (e) {
      debugPrint('TTS setup error: $e');
    }
  }

  Future<void> _setupStt() async {
    try {
      final micStatus = await Permission.microphone.request();
      if (micStatus.isGranted) {
        final available = await _speechToText.initialize(
          onError: (error) {
            debugPrint('STT error: ${error.errorMsg}');
          },
          onStatus: (status) {
            debugPrint('STT status: $status');
          },
        );
        state = state.copyWith(sttAvailable: available);
      } else {
        state = state.copyWith(
          sttAvailable: false,
          errorMessage: 'Microphone permission needed to speak.',
        );
      }
    } catch (e) {
      debugPrint('STT setup error: $e');
      state = state.copyWith(sttAvailable: false);
    }
  }

  void _startCallTimer() {
    _callTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_isDisposed) return;
      state =
          state.copyWith(duration: state.duration + const Duration(seconds: 1));
    });
  }

  /// Initial greeting spoken by the character when the call answers
  Future<void> _greetUser() async {
    final role = character?.role.toLowerCase() ?? '';

    String greeting = "Hey! Great to hear from you. What's on your mind?";
    if (role == 'tutor') {
      greeting =
          "Hello! Ready for our session today? What would you like to explore?";
    } else if (role == 'musician') {
      greeting = "Hey! What kind of tunes or ideas are we jamming on today?";
    } else if (role == 'storyteller') {
      greeting =
          "Greetings! What world or adventure shall we journey into today?";
    }

    await _speak(greeting);
  }

  /// Start listening to user speech via STT
  Future<void> _startListening() async {
    if (_isDisposed ||
        state.isMuted ||
        state.status == CharacterCallStatus.ended) {
      return;
    }

    // Whatever ended the previous turn (completion, error, interruption) the
    // portrait must be at rest before listening begins.
    _speechEnergy.finish();

    state = state.copyWith(
      status: CharacterCallStatus.listening,
      currentTranscript: '',
    );

    if (!state.sttAvailable) return;

    try {
      if (_speechToText.isListening) {
        await _speechToText.stop();
      }

      await _speechToText.listen(
        onResult: (result) {
          if (_isDisposed || state.status == CharacterCallStatus.ended) return;

          final words = result.recognizedWords;
          state = state.copyWith(currentTranscript: words);

          // Reset silence timer on receiving new speech
          _silenceTimer?.cancel();

          if (result.finalResult) {
            if (words.trim().isNotEmpty) {
              _onUserFinishedSpeaking(words.trim());
            }
          } else {
            // If user pauses for 1.8 seconds after speaking some words
            if (words.trim().isNotEmpty) {
              _silenceTimer = Timer(const Duration(milliseconds: 1800), () {
                if (_speechToText.isListening) {
                  _speechToText.stop();
                }
                _onUserFinishedSpeaking(words.trim());
              });
            }
          }
        },
        listenOptions: stt.SpeechListenOptions(
          listenMode: stt.ListenMode.dictation,
          partialResults: true,
          cancelOnError: false,
        ),
      );
    } catch (e) {
      debugPrint('STT listen error: $e');
    }
  }

  /// Called when user finishes speaking their turn
  Future<void> _onUserFinishedSpeaking(String text) async {
    if (_isDisposed || state.status == CharacterCallStatus.ended) return;
    _silenceTimer?.cancel();

    if (_speechToText.isListening) {
      await _speechToText.stop();
    }

    state = state.copyWith(
      status: CharacterCallStatus.thinking,
      currentTranscript: text,
    );

    final convId = _conversationId;
    if (convId == null) return;

    try {
      final chatService = ref.read(characterChatServiceProvider);

      // 1. Save user speech to Firestore
      await chatService.addUserMessage(
        conversationId: convId,
        text: text,
      );

      // 2. Read recent turns for context
      final recent = await chatService.recentMessages(convId, limit: 10);

      // 3. Request reply from AI, with what earlier chats and calls taught it
      final aiService = ref.read(characterAiServiceProvider);
      final memoryService = ref.read(characterMemoryServiceProvider);
      final memory = await memoryService.memoryFor(convId);

      final reply = await aiService.sendCharacterMessage(
        characterId: characterId,
        recentMessages: recent,
        memory: memory,
      );

      if (_isDisposed || state.status == CharacterCallStatus.ended) return;

      // 4. Save character reply, with how it looked, to Firestore
      await chatService.addCharacterMessage(
        conversationId: convId,
        text: reply.reply,
        expression: reply.expression,
      );

      state = state.copyWith(expression: reply.expression);

      // Fold older turns into the shared memory, so a fact learned on this
      // call is remembered in chat too.
      unawaited(
        memoryService.maybeSummarize(
          characterId: characterId,
          conversationId: convId,
        ),
      );

      // 5. Prefer the reply's spoken version; clean it so an older Worker's
      //    *actions* and markdown are never read aloud.
      final speechText = _cleanTextForSpeech(reply.speech);

      // 6. Speak the response
      await _speak(speechText, displaySubtitle: reply.reply);
    } catch (e) {
      debugPrint('AI call turn error: $e');
      if (!_isDisposed && state.status != CharacterCallStatus.ended) {
        state = state.copyWith(
          status: CharacterCallStatus.listening,
          errorMessage: 'Sorry, I missed that. Could you say that again?',
        );
        _startListening();
      }
    }
  }

  /// Manually submit user speech (for tap-to-talk or on-screen input)
  Future<void> submitManualSpeech(String text) async {
    if (text.trim().isEmpty) return;
    await _onUserFinishedSpeaking(text.trim());
  }

  /// Speak a phrase with TTS
  Future<void> _speak(String text, {String? displaySubtitle}) async {
    if (_isDisposed || state.status == CharacterCallStatus.ended) return;

    state = state.copyWith(
      status: CharacterCallStatus.speaking,
      characterSubtitle: displaySubtitle ?? text,
    );

    // Start the envelope from this utterance. If the platform reports word
    // progress the tracker follows it; otherwise time drives it.
    _speechEnergy.begin(text);

    try {
      await _flutterTts.speak(text);
    } catch (e) {
      debugPrint('TTS speak error: $e');
      _speechEnergy.finish();
      _startListening();
    }
  }

  /// User taps "Interrupt" or starts speaking while character is talking
  Future<void> interrupt() async {
    _speechEnergy.finish();
    try {
      await _flutterTts.stop();
    } catch (_) {}
    _startListening();
  }

  /// Toggle mute
  void toggleMute() {
    final nextMute = !state.isMuted;
    state = state.copyWith(isMuted: nextMute);
    if (nextMute) {
      _speechToText.stop();
    } else {
      if (state.status == CharacterCallStatus.listening) {
        _startListening();
      }
    }
  }

  /// Toggle speakerphone
  void toggleSpeaker() {
    state = state.copyWith(isSpeakerOn: !state.isSpeakerOn);
  }

  /// End the call
  Future<void> endCall() async {
    if (_isDisposed) return;
    _isDisposed = true;

    _callTimer?.cancel();
    _connectTimer?.cancel();
    _silenceTimer?.cancel();

    _speechEnergy.finish();

    try {
      await _flutterTts.stop();
    } catch (_) {}

    try {
      await _speechToText.stop();
    } catch (_) {}

    state = state.copyWith(status: CharacterCallStatus.ended);
  }

  /// Strips roleplay asterisks like *smiles* and markdown characters
  String _cleanTextForSpeech(String input) {
    // Remove text inside asterisks (e.g. *giggles*, *looks thoughtfully*)
    String cleaned = input.replaceAll(RegExp(r'\*[^*]*\*'), '');
    // Remove markdown headers, bullets, or emojis that TTS would awkwardly read
    cleaned = cleaned.replaceAll(RegExp(r'[#*_`~]'), '');
    cleaned = cleaned.replaceAll(RegExp(r'\s+'), ' ').trim();
    return cleaned.isNotEmpty ? cleaned : input;
  }

  @override
  void dispose() {
    _isDisposed = true;
    _callTimer?.cancel();
    _connectTimer?.cancel();
    _silenceTimer?.cancel();
    _speechEnergy.finish();
    _speechEnergy.dispose();
    _flutterTts.stop();
    _speechToText.stop();
    super.dispose();
  }
}

final characterCallControllerProvider = StateNotifierProvider.autoDispose
    .family<CharacterCallController, CharacterCallState, (String, bool)>(
  (ref, params) {
    final (characterId, isVideoCall) = params;
    final character =
        ref.watch(characterStreamProvider(characterId)).asData?.value;
    return CharacterCallController(
      characterId: characterId,
      character: character,
      ref: ref,
      isVideoCall: isVideoCall,
    );
  },
);
