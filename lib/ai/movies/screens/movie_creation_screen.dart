import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yoked_in/ai/characters/character_model.dart';
import 'package:yoked_in/ai/characters/characters_service.dart';
import 'package:yoked_in/ai/movies/models/movie_model.dart';
import 'package:yoked_in/ai/movies/models/movie_screenplay.dart';
import 'package:yoked_in/ai/movies/screens/movie_screenplay_screen.dart';
import 'package:yoked_in/ai/movies/services/movie_ai_service.dart';
import 'package:yoked_in/ai/movies/services/movies_service.dart';
import 'package:yoked_in/ai/movies/widgets/movie_ui.dart';
import 'package:yoked_in/helper/navigation_helper.dart';
import 'package:yoked_in/widgets/cloudflare_media_image.dart';
import 'package:yoked_in/theme/app_theme.dart';

/// How the scenes and dialogue are produced.
enum _ScriptMode {
  /// The AI writes the scenes from the idea.
  ai,

  /// The user writes the scenes and dialogue, and the AI keeps to them.
  manual,
}

/// Idea, cast and length: everything the screenplay generator needs.
class MovieCreationScreen extends ConsumerStatefulWidget {
  const MovieCreationScreen({super.key, this.existing});

  /// A draft that was already saved, re-opened from the studio.
  final MovieModel? existing;

  @override
  ConsumerState<MovieCreationScreen> createState() =>
      _MovieCreationScreenState();
}

class _MovieCreationScreenState extends ConsumerState<MovieCreationScreen> {
  late final TextEditingController _idea;
  late final TextEditingController _script;
  final Set<String> _selected = {};
  MovieLength _length = MovieLength.standard;
  _ScriptMode _mode = _ScriptMode.ai;
  bool _busy = false;
  String _error = '';

  /// The Worker generates at most this many characters per screenplay; a story
  /// with more speakers than this stops fitting in 15–60 seconds.
  static const int _maxCharacters = 4;

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    _idea = TextEditingController(text: existing?.idea ?? '');
    _script = TextEditingController();
    if (existing != null) {
      _selected.addAll(existing.characterIds);
      _length = existing.length;
    }
  }

  @override
  void dispose() {
    _idea.dispose();
    _script.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final characters = ref.watch(charactersStreamProvider);

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: AppColors.background,
        elevation: 0,
        title:  Text(
          'New story',
          style: TextStyle(fontWeight: FontWeight.w600, color: AppColors.text),
        ),
        iconTheme:  IconThemeData(color: AppColors.text),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(18, 16, 18, 28),
        children: [
          const MovieSectionHeading(
            title: 'What is the story about?',
            subtitle: 'Describe the moment you want to see. The AI writes the '
                'scenes and the dialogue from here.',
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _idea,
            minLines: 4,
            maxLines: 10,
            maxLength: 6000,
            textInputAction: TextInputAction.newline,
            decoration: InputDecoration(
              hintText: 'Two friends open a bakery on the moon and discover '
                  'their oven is a portal.',
              filled: true,
              fillColor: AppColors.surfaceAlt,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: BorderSide(color: AppColors.line),
              ),
            ),
          ),
          const SizedBox(height: 16),
          MovieSectionHeading(
            title: 'Who is in it?',
            subtitle: 'Pick up to $_maxCharacters of your characters. '
                'They keep their face, personality and voice.',
          ),
          const SizedBox(height: 10),
          characters.when(
            loading: () => const Padding(
              padding: EdgeInsets.symmetric(vertical: 24),
              child: Center(child: CircularProgressIndicator()),
            ),
            error: (error, _) => MovieNotice(
              icon: Icons.error_outline,
              title: 'Characters could not be loaded',
              message: '$error',
            ),
            data: (list) {
              if (list.isEmpty) {
                return const MovieNotice(
                  icon: Icons.person_add_alt,
                  title: 'No characters yet',
                  message: 'Create a character in AI Universe → Characters '
                      'first, then come back to put them in a story.',
                );
              }

              return Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  for (final character in list)
                    _CharacterChip(
                      character: character,
                      selected: _selected.contains(character.id),
                      onTap: () => _toggle(character),
                    ),
                ],
              );
            },
          ),
          const SizedBox(height: 22),
          const MovieSectionHeading(
            title: 'Who writes the scenes?',
            subtitle: 'Let the AI write them, or write them yourself. Either '
                'way the AI turns your words into a screenplay.',
          ),
          const SizedBox(height: 10),
          MovieChoiceTile(
            title: 'AI writes the scenes',
            subtitle: 'The AI builds the scenes and dialogue from your idea.',
            selected: _mode == _ScriptMode.ai,
            onTap: () => setState(() => _mode = _ScriptMode.ai),
          ),
          const SizedBox(height: 8),
          MovieChoiceTile(
            title: 'I write the scenes',
            subtitle: 'You write the scenes and dialogue. The AI keeps close '
                'to your words and fills in the details around them.',
            selected: _mode == _ScriptMode.manual,
            onTap: () => setState(() => _mode = _ScriptMode.manual),
          ),
          if (_mode == _ScriptMode.manual) ...[
            const SizedBox(height: 14),
            TextField(
              controller: _script,
              minLines: 8,
              maxLines: 18,
              maxLength: 6000,
              textInputAction: TextInputAction.newline,
              decoration: InputDecoration(
                labelText: 'Your scenes and dialogue',
                alignLabelWithHint: true,
                hintText: 'Scene 1 – The Moon Bakery\n'
                    'Mia opens the oven and a blue light pours out.\n'
                    'Mia: "Leo, the oven is a portal!"\n\n'
                    'Scene 2 – Inside the portal\n'
                    'Leo steps through and looks back at her.\n'
                    'Leo: "Then we bake somewhere else."',
                filled: true,
                fillColor: AppColors.surfaceAlt,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide(color: AppColors.line),
                ),
              ),
            ),
            Text(
              'Write each scene in order. Put the action on its own line and '
              'start each spoken line with the character name. The AI follows '
              'your scenes, keeps your dialogue and adds only what is needed.',
              style: TextStyle(
                fontSize: 11.5,
                height: 1.35,
                color: AppColors.muted,
              ),
            ),
          ],
          const SizedBox(height: 22),
          const MovieSectionHeading(
            title: 'How long should it be?',
            subtitle: 'Longer stories take more images and more time to render.',
          ),
          const SizedBox(height: 10),
          for (final length in MovieLength.values)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: MovieChoiceTile(
                title: length.label,
                subtitle: '${length.description} · up to '
                    '${length.maxScenes} scenes',
                selected: _length == length,
                onTap: () => setState(() => _length = length),
              ),
            ),
          if (_error.isNotEmpty) ...[
            const SizedBox(height: 14),
            MovieNotice(
              icon: Icons.error_outline,
              title: 'Could not write the screenplay',
              message: _error,
              color: Colors.red,
            ),
          ],
          const SizedBox(height: 20),
          MoviePrimaryButton(
            label: _busy ? 'Writing the screenplay…' : 'Generate screenplay',
            icon: Icons.auto_awesome,
            busy: _busy,
            onPressed: _generate,
          ),
          const SizedBox(height: 10),
          Text(
            'The screenplay is generated by AI, so review it before the '
            'scenes are illustrated. This uses your story allowance on the '
            'server.',
            style: TextStyle(
              fontSize: 11.5,
              height: 1.35,
              color: AppColors.muted,
            ),
          ),
        ],
      ),
    );
  }

  void _toggle(AiCharacter character) {
    setState(() {
      if (_selected.contains(character.id)) {
        _selected.remove(character.id);
        return;
      }
      if (_selected.length >= _maxCharacters) {
        _error = 'A short story can hold up to $_maxCharacters characters.';
        return;
      }
      _error = '';
      _selected.add(character.id);
    });
  }

  Future<void> _generate() async {
    final idea = _idea.text.trim();
    if (idea.length < 8) {
      setState(() => _error = 'Describe the idea in a little more detail.');
      return;
    }
    final manualScript = _script.text.trim();
    if (_mode == _ScriptMode.manual && manualScript.length < 20) {
      setState(
        () => _error = 'Write at least one scene with some dialogue, or let '
            'the AI write them.',
      );
      return;
    }
    if (_selected.isEmpty) {
      setState(() => _error = 'Choose at least one character.');
      return;
    }

    final characters = ref.read(charactersStreamProvider).value ?? const [];
    final cast = characters
        .where((character) => _selected.contains(character.id))
        .toList();

    if (cast.isEmpty) {
      setState(() => _error = 'Those characters are no longer available.');
      return;
    }

    setState(() {
      _busy = true;
      _error = '';
    });

    final service = ref.read(movieAiServiceProvider);
    final movies = ref.read(moviesServiceProvider);

    try {
      final screenplay = await service.generateScreenplay(
        idea: idea,
        length: _length,
        characters: cast,
        manualScript:
            _mode == _ScriptMode.manual ? manualScript : null,
      );

      final id = widget.existing?.id ?? movies.newMovieId();
      final movie = MovieModel(
        id: id,
        ownerUid: FirebaseAuth.instance.currentUser?.uid ?? '',
        title: screenplay.title,
        description: screenplay.description,
        idea: idea,
        characterIds: cast.map((character) => character.id).toList(),
        length: _length,
        status: MovieStatus.script,
        scenes: screenplay.scenes,
        createdAt: widget.existing?.createdAt ?? DateTime.now(),
      );

      await movies.create(movie);

      if (!mounted) return;

      NavigationHelper.pushReplacement(
        context,
        MovieScreenplayScreen(movieId: id),
      );
    } on MovieScreenplayException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } on MovieAiException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } catch (error) {
      if (mounted) {
        setState(() => _error = 'The screenplay could not be generated: $error');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }
}

class _CharacterChip extends StatelessWidget {
  const _CharacterChip({
    required this.character,
    required this.selected,
    required this.onTap,
  });

  final AiCharacter character;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected ? AppColors.primary : Colors.white,
      borderRadius: BorderRadius.circular(30),
      child: InkWell(
        borderRadius: BorderRadius.circular(30),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(6, 6, 14, 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ClipOval(
                child: SizedBox(
                  width: 34,
                  height: 34,
                  child: character.imageUrl.isEmpty
                      ? Container(
                          color: AppColors.primary.withValues(alpha: 0.16),
                          alignment: Alignment.center,
                          child: Text(
                            character.initial,
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              color: AppColors.primary,
                            ),
                          ),
                        )
                      : CloudflareMediaImage(
                          imageUrl: character.imageUrl,
                          width: 34,
                          height: 34,
                          cacheWidth: 120,
                        ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                character.name,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: selected ? Colors.white : AppColors.text,
                ),
              ),
              if (selected) ...[
                const SizedBox(width: 6),
                const Icon(Icons.check, size: 15, color: Colors.white),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
