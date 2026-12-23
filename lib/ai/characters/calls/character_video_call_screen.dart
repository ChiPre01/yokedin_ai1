import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:yoked_in/ai/characters/calls/character_call_controller.dart';
import 'package:yoked_in/ai/characters/calls/character_call_widgets.dart';
import 'package:yoked_in/ai/characters/calls/character_portrait_animator.dart';
import 'package:yoked_in/ai/characters/calls/speech_energy_tracker.dart';
import 'package:yoked_in/ai/characters/expression/character_expression.dart';
import 'package:yoked_in/ai/characters/character_model.dart';
import 'package:yoked_in/ai/characters/characters_service.dart';
import 'package:yoked_in/theme/app_theme.dart';
import 'package:yoked_in/widgets/cloudflare_media_image.dart';

/// Full-screen AI Character Video Call screen with camera PiP.
class CharacterVideoCallScreen extends ConsumerStatefulWidget {
  const CharacterVideoCallScreen({
    super.key,
    required this.characterId,
  });

  final String characterId;

  @override
  ConsumerState<CharacterVideoCallScreen> createState() =>
      _CharacterVideoCallScreenState();
}

class _CharacterVideoCallScreenState
    extends ConsumerState<CharacterVideoCallScreen> {
  List<CameraDescription> _cameras = [];
  CameraController? _cameraController;
  bool _isCameraReady = false;
  bool _isCameraEnabled = true;
  int _selectedCameraIndex = 0;

  @override
  void initState() {
    super.initState();
    _initCamera();
  }

  Future<void> _initCamera() async {
    try {
      final cameraStatus = await Permission.camera.request();
      if (!cameraStatus.isGranted) return;

      _cameras = await availableCameras();
      if (_cameras.isEmpty) return;

      // Prefer front camera for video calls
      final frontIndex = _cameras.indexWhere(
        (c) => c.lensDirection == CameraLensDirection.front,
      );
      _selectedCameraIndex = frontIndex != -1 ? frontIndex : 0;

      await _setupCameraController(_cameras[_selectedCameraIndex]);
    } catch (e) {
      debugPrint('Video call camera init error: $e');
    }
  }

  Future<void> _setupCameraController(CameraDescription description) async {
    try {
      final prevController = _cameraController;
      final controller = CameraController(
        description,
        ResolutionPreset.medium,
        enableAudio: false,
      );

      await prevController?.dispose();
      await controller.initialize();

      if (mounted) {
        setState(() {
          _cameraController = controller;
          _isCameraReady = true;
        });
      }
    } catch (e) {
      debugPrint('Setup camera controller error: $e');
      if (mounted) {
        setState(() {
          _isCameraReady = false;
        });
      }
    }
  }

  Future<void> _flipCamera() async {
    if (_cameras.length < 2) return;
    _selectedCameraIndex = (_selectedCameraIndex + 1) % _cameras.length;
    await _setupCameraController(_cameras[_selectedCameraIndex]);
  }

  void _toggleCamera() {
    setState(() {
      _isCameraEnabled = !_isCameraEnabled;
    });
  }

  String _formatDuration(Duration d) {
    final minutes = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final seconds = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    if (d.inHours > 0) {
      final hours = d.inHours.toString().padLeft(2, '0');
      return '$hours:$minutes:$seconds';
    }
    return '$minutes:$seconds';
  }

  @override
  void dispose() {
    _cameraController?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final characterAsync =
        ref.watch(characterStreamProvider(widget.characterId));
    final character = characterAsync.asData?.value;
    final characterName =
        character?.name.isNotEmpty == true ? character!.name : 'AI Character';

    final callState = ref.watch(
      characterCallControllerProvider((widget.characterId, true)),
    );
    final callController = ref.read(
      characterCallControllerProvider((widget.characterId, true)).notifier,
    );

    ref.listen<CharacterCallState>(
      characterCallControllerProvider((widget.characterId, true)),
      (previous, next) {
        if (next.status == CharacterCallStatus.ended && mounted) {
          Navigator.of(context).pop();
        }
      },
    );

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          callController.endCall();
        }
      },
      child: Scaffold(
        backgroundColor: palette.background,
        body: Stack(
          fit: StackFit.expand,
          children: [
            // 1. Full-screen Character Backdrop with subtle breathing animation
            _CharacterBackdrop(
              character: character,
              characterName: characterName,
              status: callState.status,
              expression: callState.expression,
              speechEnergy: callController.speechEnergy,
              isSpeaking: callState.status == CharacterCallStatus.speaking,
            ),

            // 2. Gradient overlays for legibility
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      palette.background.withValues(alpha: 0.92),
                      palette.background.withValues(alpha: 0.10),
                      palette.background.withValues(alpha: 0.10),
                      palette.background.withValues(alpha: 0.96),
                    ],
                    stops: const [0.0, 0.22, 0.65, 1.0],
                  ),
                ),
              ),
            ),

            // 3. Floating User Camera PiP
            if (_isCameraEnabled)
              DraggableCameraPip(
                cameraController: _cameraController,
                isCameraReady: _isCameraReady,
                onFlipCamera: _flipCamera,
              ),

            // 4. Foreground UI: Top Bar, Captions, Controls
            SafeArea(
              child: Column(
                children: [
                  // Top Navigation Bar
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 12,
                    ),
                    child: Row(
                      children: [
                        IconButton(
                          icon: Icon(Icons.arrow_back, color: palette.text),
                          onPressed: () => callController.endCall(),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                characterName,
                                style: TextStyle(
                                  color: palette.text,
                                  fontSize: 18,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Row(
                                children: [
                                  _VideoCallStatusIndicator(
                                    status: callState.status,
                                  ),
                                  if (callState.status !=
                                      CharacterCallStatus.connecting) ...[
                                    const SizedBox(width: 8),
                                    Text(
                                      _formatDuration(callState.duration),
                                      style: TextStyle(
                                        color: palette.muted,
                                        fontSize: 12,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),

                  const Spacer(),

                  // Live Captions Banner
                  CallCaptionsBanner(
                    status: callState.status,
                    userTranscript: callState.currentTranscript,
                    characterSubtitle: callState.characterSubtitle,
                    characterName: characterName,
                  ),

                  // A voice fallback is worth saying once: the character keeps
                  // its identity even when this device lacks its accent.
                  if ((callState.voiceNotice ?? '').isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 24,
                        vertical: 4,
                      ),
                      child: Text(
                        callState.voiceNotice!,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: palette.muted,
                          fontSize: 11.5,
                        ),
                      ),
                    ),

                  // Helper text
                  if (callState.status == CharacterCallStatus.listening)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 4,
                      ),
                      child: Text(
                        callState.isMuted ? 'Muted' : 'Listening to you…',
                        style: TextStyle(
                          color: palette.muted,
                          fontSize: 13,
                        ),
                      ),
                    ),

                  const SizedBox(height: 12),

                  // Bottom Control Dock
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 16,
                    ),
                    margin: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    decoration: BoxDecoration(
                      color: palette.surface.withValues(alpha: 0.94),
                      borderRadius: BorderRadius.circular(32),
                      border: Border.all(color: palette.line),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceAround,
                      children: [
                        // Mute Mic
                        _VideoCallActionButton(
                          icon: callState.isMuted
                              ? Icons.mic_off
                              : Icons.mic_none_outlined,
                          label: callState.isMuted ? 'Unmute' : 'Mute',
                          isActive: callState.isMuted,
                          onTap: () => callController.toggleMute(),
                        ),

                        // Toggle Camera
                        _VideoCallActionButton(
                          icon: _isCameraEnabled
                              ? Icons.videocam_outlined
                              : Icons.videocam_off_outlined,
                          label: _isCameraEnabled ? 'Cam Off' : 'Cam On',
                          isActive: !_isCameraEnabled,
                          onTap: _toggleCamera,
                        ),

                        // Flip Camera
                        _VideoCallActionButton(
                          icon: Icons.flip_camera_ios_outlined,
                          label: 'Flip',
                          onTap: _flipCamera,
                        ),

                        // End Call
                        _VideoCallActionButton(
                          icon: Icons.call_end,
                          label: 'End',
                          backgroundColor: palette.danger,
                          iconColor: palette.isDark
                              ? const Color(0xFF1A0A0A)
                              : Colors.white,
                          onTap: () => callController.endCall(),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CharacterBackdrop extends StatelessWidget {
  const _CharacterBackdrop({
    required this.character,
    required this.characterName,
    required this.status,
    required this.expression,
    required this.speechEnergy,
    required this.isSpeaking,
  });

  final AiCharacter? character;
  final String characterName;
  final CharacterCallStatus status;
  final CharacterExpression expression;
  final SpeechEnergyTracker speechEnergy;
  final bool isSpeaking;

  @override
  Widget build(BuildContext context) {
    final value = character;

    final scheme = context.colors;
    final fallback = Center(
      child: Container(
        height: 140,
        width: 140,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: scheme.primary,
          shape: BoxShape.circle,
        ),
        child: Text(
          characterName.isNotEmpty ? characterName[0].toUpperCase() : 'AI',
          style: TextStyle(
            fontSize: 48,
            color: scheme.onPrimary,
            fontWeight: FontWeight.bold,
          ),
        ),
      ),
    );

    // The animator owns the breathing, drift, emotion posture and speaking
    // mouth shade; the backdrop keeps the portrait image and the glow.
    return CharacterPortraitAnimator(
      status: status,
      expression: expression,
      category: value?.category ?? '',
      speechEnergy: speechEnergy,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (value != null && value.hasPortrait)
            CloudflareMediaImage(
              imageUrl: value.imageUrl,
              fit: BoxFit.cover,
              cacheWidth: 1080,
              error: fallback,
            )
          else
            fallback,

          // Speaking glow edge effect
          if (isSpeaking)
            Container(
              decoration: BoxDecoration(
                border: Border.all(
                  color: context.colors.primary.withValues(alpha: 0.45),
                  width: 6,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _VideoCallStatusIndicator extends StatelessWidget {
  const _VideoCallStatusIndicator({required this.status});

  final CharacterCallStatus status;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    Color dotColor = palette.success;
    String text = 'Connected';

    switch (status) {
      case CharacterCallStatus.connecting:
        dotColor = palette.warning;
        text = 'Connecting…';
        break;
      case CharacterCallStatus.listening:
        dotColor = palette.success;
        text = 'Listening…';
        break;
      case CharacterCallStatus.thinking:
        dotColor = palette.warning;
        text = 'Thinking…';
        break;
      case CharacterCallStatus.speaking:
        dotColor = context.colors.primary;
        text = 'Speaking…';
        break;
      case CharacterCallStatus.ended:
        dotColor = palette.muted;
        text = 'Ended';
        break;
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          height: 7,
          width: 7,
          decoration: BoxDecoration(
            color: dotColor,
            shape: BoxShape.circle,
          ),
        ),
        const SizedBox(width: 5),
        Text(
          text,
          style: TextStyle(
            color: palette.muted,
            fontSize: 12,
          ),
        ),
      ],
    );
  }
}

class _VideoCallActionButton extends StatelessWidget {
  const _VideoCallActionButton({
    required this.icon,
    required this.label,
    required this.onTap,
    this.isActive = false,
    this.backgroundColor,
    this.iconColor,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool isActive;
  final Color? backgroundColor;
  final Color? iconColor;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final bgColor = backgroundColor ??
        (isActive
            ? context.colors.primary.withValues(alpha: 0.20)
            : palette.surfaceAlt);
    final iColor = iconColor ?? palette.text;

    return InkWell(
      borderRadius: BorderRadius.circular(28),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              height: 48,
              width: 48,
              decoration: BoxDecoration(
                color: bgColor,
                shape: BoxShape.circle,
              ),
              child: Icon(icon, color: iColor, size: 22),
            ),
            const SizedBox(height: 4),
            Text(
              label,
              style: TextStyle(
                color: palette.muted,
                fontSize: 11,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
