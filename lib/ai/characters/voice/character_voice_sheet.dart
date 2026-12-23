import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yoked_in/ai/characters/voice/character_accent.dart';
import 'package:yoked_in/ai/characters/voice/character_voice_controller.dart';
import 'package:yoked_in/ai/characters/voice/character_voice_settings.dart';
import 'package:yoked_in/ai/characters/voice/device_voice.dart';
import 'package:yoked_in/theme/app_theme.dart';

/// Edits one character's voice preferences and returns them, so the caller can
/// save them with the rest of the character.
///
/// Nothing here is device-specific except the optional preferred voice, which
/// is a hint: a phone that does not have it falls back without losing the
/// accent the user chose.
class CharacterVoiceSheet extends ConsumerStatefulWidget {
  const CharacterVoiceSheet({
    super.key,
    required this.initialSettings,
    this.role = '',
    this.language = '',
  });

  final CharacterVoiceSettings initialSettings;
  final String role;
  final String language;

  static Future<CharacterVoiceSettings?> show(
    BuildContext context, {
    required CharacterVoiceSettings settings,
    String role = '',
    String language = '',
  }) {
    return showModalBottomSheet<CharacterVoiceSettings>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.background,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) => CharacterVoiceSheet(
        initialSettings: settings,
        role: role,
        language: language,
      ),
    );
  }

  @override
  ConsumerState<CharacterVoiceSheet> createState() =>
      _CharacterVoiceSheetState();
}

class _CharacterVoiceSheetState extends ConsumerState<CharacterVoiceSheet> {
  late CharacterVoiceSettings _settings;
  late Future<List<DeviceVoice>> _voices;
  late final CharacterVoiceController _controller;

  @override
  void initState() {
    super.initState();
    _settings = widget.initialSettings;
    _controller = ref.read(characterVoiceControllerProvider);
    _voices = ref.read(deviceVoiceCatalogProvider).load();
  }

  @override
  void dispose() {
    // A preview must not keep talking after the sheet closes.
    _controller.stopPreview();
    super.dispose();
  }

  Future<void> _preview() async {
    await _controller.previewSettings(
      _settings,
      role: widget.role,
      language: widget.language,
    );
  }

  void _setAccent(String? accentId) {
    final id = (accentId ?? '').trim();
    final accent = CharacterAccentCatalog.byId(id);
    setState(() {
      // An unset accent stays unset: nothing is chosen on the user's behalf.
      _settings = _settings.copyWith(
        accentId: accent?.id ?? '',
        accentLabel: accent?.label ?? '',
      );
    });
  }

  void _setPreferredVoice(String? name) {
    setState(() {
      _settings = _settings.copyWith(preferredVoiceName: (name ?? '').trim());
    });
  }

  @override
  Widget build(BuildContext context) {
    final accentValue = CharacterAccentCatalog.byId(_settings.accentId) == null
        ? ''
        : _settings.accentId;
    final rolePitch = CharacterVoiceSettings.rolePitch(widget.role);
    final pitchValue =
        _settings.pitch ?? CharacterVoiceSettings.clampPitch(rolePitch);

    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Center(
                child: Container(
                  height: 4,
                  width: 40,
                  decoration: BoxDecoration(
                    color: AppColors.line,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 14),
               Text(
                'Voice',
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                  color: AppColors.text,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'Choose how this character sounds. What is actually installed '
                'is checked on each device.',
                style: TextStyle(fontSize: 12.5, color: AppColors.muted),
              ),
              const SizedBox(height: 18),
              _label('Accent'),
              DropdownButtonFormField<String>(
                initialValue: accentValue,
                isExpanded: true,
                decoration: const InputDecoration(
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
                items: [
                  const DropdownMenuItem(
                    value: '',
                    child: Text('No accent chosen'),
                  ),
                  for (final accent in CharacterAccentCatalog.all)
                    DropdownMenuItem(
                      value: accent.id,
                      child: Text('${accent.label} · ${accent.id}'),
                    ),
                ],
                onChanged: _setAccent,
              ),
              const SizedBox(height: 16),
              _label('Voice type'),
              DropdownButtonFormField<VoiceGenderPreference>(
                initialValue: _settings.genderPreference,
                isExpanded: true,
                decoration: const InputDecoration(
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
                items: [
                  for (final preference in VoiceGenderPreference.values)
                    DropdownMenuItem(
                      value: preference,
                      child: Text(preference.label),
                    ),
                ],
                onChanged: (value) {
                  if (value == null) return;
                  setState(() {
                    _settings = _settings.copyWith(genderPreference: value);
                  });
                },
              ),
              const SizedBox(height: 6),
              Text(
                'Devices that do not report a voice\'s gender are still used, '
                'so this never leaves a character silent.',
                style: TextStyle(fontSize: 11.5, color: AppColors.muted),
              ),
              const SizedBox(height: 16),
              _label('Preferred installed voice'),
              FutureBuilder<List<DeviceVoice>>(
                future: _voices,
                builder: (context, snapshot) {
                  final voices = snapshot.data ?? const <DeviceVoice>[];
                  if (voices.isEmpty) {
                    return Text(
                      snapshot.connectionState == ConnectionState.waiting
                          ? 'Checking this device\'s voices…'
                          : 'This device did not list any voices. Its default '
                              'voice will be used.',
                      style: TextStyle(
                        fontSize: 12,
                        color: AppColors.muted,
                      ),
                    );
                  }

                  final selected = voices.any(
                    (voice) =>
                        voice.name.toLowerCase() ==
                        _settings.preferredVoiceName.toLowerCase(),
                  )
                      ? _settings.preferredVoiceName
                      : '';

                  return DropdownButtonFormField<String>(
                    initialValue: selected,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                    items: [
                      const DropdownMenuItem(
                        value: '',
                        child: Text('Automatic (match the accent)'),
                      ),
                      for (final voice in voices)
                        DropdownMenuItem(
                          value: voice.name,
                          child: Text(
                            voice.displayLabel,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    onChanged: _setPreferredVoice,
                  );
                },
              ),
              const SizedBox(height: 18),
              Row(
                children: [
                  Expanded(child: _label('Speed')),
                  Text(
                    _settings.rate.toStringAsFixed(2),
                    style: TextStyle(
                      fontSize: 12,
                      color: AppColors.muted,
                    ),
                  ),
                ],
              ),
              Slider(
                value: CharacterVoiceSettings.clampRate(_settings.rate),
                min: CharacterVoiceSettings.minRate,
                max: CharacterVoiceSettings.maxRate,
                divisions: 20,
                onChanged: (value) {
                  setState(() {
                    _settings = _settings.copyWith(rate: value);
                  });
                },
              ),
              Row(
                children: [
                  Expanded(child: _label('Pitch')),
                  Text(
                    _settings.hasExplicitPitch
                        ? _settings.pitch!.toStringAsFixed(2)
                        : 'Role default (${rolePitch.toStringAsFixed(2)})',
                    style: TextStyle(
                      fontSize: 12,
                      color: AppColors.muted,
                    ),
                  ),
                ],
              ),
              Slider(
                value: CharacterVoiceSettings.clampPitch(pitchValue),
                min: CharacterVoiceSettings.minPitch,
                max: CharacterVoiceSettings.maxPitch,
                divisions: 22,
                onChanged: (value) {
                  setState(() {
                    _settings = _settings.copyWith(pitch: value);
                  });
                },
              ),
              if (_settings.hasExplicitPitch)
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    onPressed: () {
                      setState(() {
                        _settings = _settings.copyWith(pitch: null);
                      });
                    },
                    child: const Text('Use role default'),
                  ),
                ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _preview,
                      icon: const Icon(Icons.play_arrow, size: 18),
                      label: const Text('Preview voice'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton(
                      onPressed: () => Navigator.pop(context, _settings),
                      child: const Text('Done'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _label(String text) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: AppColors.muted,
        ),
      ),
    );
  }
}
