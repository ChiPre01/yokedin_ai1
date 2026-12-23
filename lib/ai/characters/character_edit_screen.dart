import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yoked_in/ai/characters/character_model.dart';
import 'package:yoked_in/ai/characters/characters_service.dart';
import 'package:yoked_in/ai/characters/voice/character_gender.dart';
import 'package:yoked_in/ai/characters/voice/character_voice_settings.dart';
import 'package:yoked_in/ai/characters/voice/character_voice_sheet.dart';
import 'package:yoked_in/theme/app_theme.dart';

/// Edits the parts of a character that are safe to change after creation.
///
/// Only these fields are written, so the portrait, reference photos,
/// personality, backstory and interests are never touched by a save here.
class CharacterEditScreen extends ConsumerStatefulWidget {
  const CharacterEditScreen({super.key, required this.characterId});

  final String characterId;

  @override
  ConsumerState<CharacterEditScreen> createState() =>
      _CharacterEditScreenState();
}

class _CharacterEditScreenState extends ConsumerState<CharacterEditScreen> {
  final TextEditingController _name = TextEditingController();

  bool _loading = true;
  bool _saving = false;
  String? _error;

  String _category = CharacterCategory.all.first.id;
  String _role = CharacterRole.all.first.id;
  String _gender = '';
  CharacterVoiceSettings _voice = CharacterVoiceSettings.defaults;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final character = await ref
          .read(charactersServiceProvider)
          .watchCharacter(widget.characterId)
          .first;

      if (!mounted) return;
      if (character == null) {
        setState(() {
          _loading = false;
          _error = 'This character no longer exists.';
        });
        return;
      }

      setState(() {
        _loading = false;
        _name.text = character.name;
        _category = character.category;
        _role = character.role;
        _gender = CharacterGender.normalized(character.gender);
        _voice = character.voice;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'This character could not be loaded.';
      });
    }
  }

  Future<void> _openVoiceSheet() async {
    final updated = await CharacterVoiceSheet.show(
      context,
      settings: _voice,
      role: _role,
      language: '',
    );

    if (updated == null || !mounted) return;
    setState(() => _voice = updated);
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    if (name.isEmpty) {
      setState(() => _error = 'Give the character a name before saving.');
      return;
    }

    setState(() {
      _saving = true;
      _error = null;
    });

    try {
      // A partial update: everything not listed here keeps its stored value.
      await ref.read(charactersServiceProvider).updateCharacter(
        widget.characterId,
        {
          'name': name,
          'category': _category,
          'role': _role,
          'gender': CharacterGender.normalized(_gender),
          'voice': _voice.toMap(),
        },
      );

      if (!mounted) return;
      Navigator.pop(context);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = 'The changes could not be saved. Please try again.';
      });
    }
  }

  String get _voiceSummary {
    final accent = _voice.accentLabel.trim();
    final parts = <String>[
      accent.isEmpty ? 'Default accent' : accent,
      _voice.genderPreference.label,
      _voice.hasExplicitPitch
          ? 'pitch ${_voice.pitch!.toStringAsFixed(2)}'
          : 'role pitch',
    ];
    return parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: AppColors.background,
        elevation: 0,
        iconTheme:  IconThemeData(color: AppColors.text),
        title:  Text(
          'Edit character',
          style: TextStyle(fontWeight: FontWeight.w600, color: AppColors.text),
        ),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
              children: [
                TextField(
                  controller: _name,
                  decoration: const InputDecoration(
                    labelText: 'Name',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(
                      child: DropdownButtonFormField<String>(
                        initialValue: _category,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'Category',
                          isDense: true,
                          border: OutlineInputBorder(),
                        ),
                        items: [
                          for (final category in CharacterCategory.all)
                            DropdownMenuItem(
                              value: category.id,
                              child: Text(category.label),
                            ),
                        ],
                        onChanged: (value) {
                          if (value == null) return;
                          setState(() => _category = value);
                        },
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: DropdownButtonFormField<String>(
                        initialValue: _role,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'Role',
                          isDense: true,
                          border: OutlineInputBorder(),
                        ),
                        items: [
                          for (final role in CharacterRole.all)
                            DropdownMenuItem(
                              value: role.id,
                              child: Text(role.label),
                            ),
                        ],
                        onChanged: (value) {
                          if (value == null) return;
                          setState(() => _role = value);
                        },
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                DropdownButtonFormField<String>(
                  initialValue: CharacterGender.normalized(_gender),
                  decoration: const InputDecoration(
                    labelText: 'Gender (optional)',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                  items: [
                    for (final gender in CharacterGender.all)
                      DropdownMenuItem(
                        value: gender.id,
                        child: Text(gender.label),
                      ),
                  ],
                  onChanged: (value) {
                    setState(() => _gender = CharacterGender.normalized(value));
                  },
                ),
                const SizedBox(height: 18),
                Text(
                  'Voice',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: AppColors.muted,
                  ),
                ),
                const SizedBox(height: 6),
                OutlinedButton.icon(
                  onPressed: _openVoiceSheet,
                  icon: const Icon(Icons.record_voice_over_outlined, size: 18),
                  label: Text(
                    _voiceSummary,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'Appearance, personality, backstory, interests and the '
                  'portrait stay as they are.',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: AppColors.muted,
                  ),
                ),
                if (_error != null) ...[
                  const SizedBox(height: 14),
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: Colors.red.shade50,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      _error!,
                      style: const TextStyle(
                        fontSize: 12.5,
                        color: Colors.red,
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 18),
                FilledButton(
                  onPressed: _saving ? null : _save,
                  child: Text(_saving ? 'Saving…' : 'Save changes'),
                ),
              ],
            ),
    );
  }
}
