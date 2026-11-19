import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
import 'package:yoked_in/ai/characters/expression/character_reply.dart';
import 'package:yoked_in/ai/config/ai_config.dart';
import 'package:yoked_in/services/cloudflare_media_service.dart';
import 'package:yoked_in/services/network_http_client.dart';

final characterAiServiceProvider = Provider<CharacterAiService>((ref) {
  return CharacterAiService();
});

/// The portrait model rejects a reference picture at or above 512 px on either
/// side, so references are downscaled to this before they are used.
const int portraitReferenceMaxDimension = 480;

/// Returns reference keys the portrait provider accepts.
///
/// New photos are already picked at [portraitReferenceMaxDimension], but
/// pictures uploaded before that limit existed are stored at up to 1440 px.
/// Those are downscaled into a new upload and the original is left untouched.
/// [preparedKeys] replays an earlier downscale so a character is only shrunk
/// once; it is ignored when it no longer lines up with [referenceKeys].
Future<List<String>> preparePortraitReferenceKeys({
  required String characterId,
  required List<String> referenceKeys,
  List<String> preparedKeys = const [],
}) async {
  final originals = referenceKeys
      .map((key) => key.trim())
      .where((key) => key.isNotEmpty)
      .take(3)
      .toList();

  if (originals.isEmpty) return const <String>[];

  final prepared = preparedKeys
      .map((key) => key.trim())
      .where((key) => key.isNotEmpty)
      .toList();
  final reusable =
      prepared.length == originals.length ? prepared : const <String>[];

  final keys = <String>[];

  for (var index = 0; index < originals.length; index += 1) {
    if (index < reusable.length) {
      keys.add(reusable[index]);
      continue;
    }

    keys.add(
      await _downscaledReferenceKey(originals[index], characterId) ??
          originals[index],
    );
  }

  return keys;
}

/// Uploads a downscaled copy of [key] and returns its key.
///
/// Returns the original key when it is already small enough, and null when the
/// picture cannot be read or re-uploaded, so the caller can carry on with the
/// original instead of losing the reference entirely.
Future<String?> _downscaledReferenceKey(String key, String characterId) async {
  try {
    final media = CloudflareMediaService.instance;
    final bytes = await media.downloadMedia(
      '${CloudflareMediaService.baseUrl}/media/$key',
    );

    // Decode once to learn the real size: the picker's resize hints are not
    // honoured on every platform, and R2 metadata carries no dimensions.
    final probe = await ui.instantiateImageCodec(bytes);
    final frame = await probe.getNextFrame();
    final sourceWidth = frame.image.width;
    final sourceHeight = frame.image.height;
    frame.image.dispose();

    if (sourceWidth <= portraitReferenceMaxDimension &&
        sourceHeight <= portraitReferenceMaxDimension) {
      return key;
    }

    final largest = sourceWidth > sourceHeight ? sourceWidth : sourceHeight;
    final scale = portraitReferenceMaxDimension / largest;
    final targetWidth = (sourceWidth * scale)
        .round()
        .clamp(1, portraitReferenceMaxDimension)
        .toInt();
    final targetHeight = (sourceHeight * scale)
        .round()
        .clamp(1, portraitReferenceMaxDimension)
        .toInt();

    final codec = await ui.instantiateImageCodec(
      bytes,
      targetWidth: targetWidth,
      targetHeight: targetHeight,
    );
    final smallFrame = await codec.getNextFrame();

    final ByteData? png;
    try {
      png = await smallFrame.image.toByteData(format: ui.ImageByteFormat.png);
    } finally {
      smallFrame.image.dispose();
    }

    if (png == null) return null;

    final upload = await media.uploadFile(
      XFile.fromData(
        png.buffer.asUint8List(),
        name: 'reference-$characterId.png',
        mimeType: 'image/png',
      ),
      purpose: 'character',
      characterId: characterId,
    );

    final smallKey = (upload['key'] ?? '').toString();
    return smallKey.isEmpty ? null : smallKey;
  } catch (error) {
    debugPrint('Character reference could not be downscaled: $error');
    return null;
  }
}

/// A user-facing character-generation failure. Widgets show [message].
class CharacterAiException implements Exception {
  final String message;
  final bool isNotConfigured;

  /// The user spent today's message allowance; retrying now cannot help.
  final bool isDailyLimit;

  const CharacterAiException(
    this.message, {
    this.isNotConfigured = false,
    this.isDailyLimit = false,
  });

  @override
  String toString() => message;
}

/// Calls the Worker's character endpoints.
///
/// Same contract as [GroqService]: the Worker verifies the Firebase ID token
/// and holds the provider keys, so nothing secret exists in this app.
class CharacterAiService {
  CharacterAiService({http.Client? client, String? baseUrl})
      : _client = client ?? workerHttpClient,
        _baseUrl = baseUrl ?? AIConfig.workerBaseUrl;

  final http.Client _client;
  final String _baseUrl;

  /// Turns a description (and optional category/role hints) into a structured
  /// character. When [imageKey] is supplied the Worker lets the AI study that
  /// uploaded picture first; otherwise it works from the text alone.
  Future<Map<String, dynamic>> draftCharacter({
    required String description,
    String? category,
    String? role,
    String? imageKey,
  }) {
    return _invoke(
      AIConfig.characterDraftPath,
      {
        'description': description,
        if (category != null && category.trim().isNotEmpty)
          'category': category.trim(),
        if (role != null && role.trim().isNotEmpty) 'role': role.trim(),
        if (imageKey != null && imageKey.trim().isNotEmpty)
          'imageKey': imageKey.trim(),
      },
      AIConfig.characterDraftTimeout,
    );
  }

  /// Generates the portrait for an existing (or just-created) character and
  /// stores it in R2 under the caller's own prefix.
  ///
  /// [referenceKeys] are uploaded pictures of the same character; when present
  /// the Worker uses the reference-aware model so the face is kept instead of
  /// invented.
  Future<Map<String, dynamic>> generatePortrait({
    required String characterId,
    required String prompt,
    List<String> referenceKeys = const [],
  }) {
    return _invoke(
      AIConfig.characterImagePath,
      {
        'characterId': characterId,
        'prompt': prompt,
        if (referenceKeys.isNotEmpty)
          'referenceKeys': referenceKeys.take(3).toList(),
      },
      AIConfig.characterImageTimeout,
    );
  }

  /// One chat turn: the user's own recent messages plus the character's stored
  /// memory. The character profile is read by the Worker, never sent from here.
  ///
  /// The Worker returns `reply`, `speech`, `emotion`, `action` and `intensity`.
  /// A Worker that only sends `reply` (the pre-expression contract) still
  /// works: the reply becomes a neutral expression whose speech equals its
  /// text.
  Future<CharacterReply> sendCharacterMessage({
    required String characterId,
    required List<Map<String, String>> recentMessages,
    String memory = '',
  }) async {
    final result = await _invoke(
      AIConfig.characterChatPath,
      {
        'characterId': characterId,
        'recentMessages': recentMessages,
        if (memory.trim().isNotEmpty) 'memory': memory.trim(),
      },
      AIConfig.characterChatTimeout,
    );

    final reply = CharacterReply.tryParse(result);
    if (reply == null) {
      throw const CharacterAiException(
        'The character did not answer. Please try again.',
      );
    }
    return reply;
  }

  /// Folds older turns into the stored memory summary.
  Future<String> summarizeCharacterMemory({
    required String characterId,
    required List<Map<String, String>> messages,
    String memory = '',
  }) async {
    final result = await _invoke(
      AIConfig.characterMemoryPath,
      {
        'characterId': characterId,
        'messages': messages,
        if (memory.trim().isNotEmpty) 'memory': memory.trim(),
      },
      AIConfig.characterChatTimeout,
    );

    return (result['summary'] ?? '').toString().trim();
  }

  Future<Map<String, dynamic>> _invoke(
    String path,
    Map<String, dynamic> payload,
    Duration timeout,
  ) async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) {
      throw const CharacterAiException(
        'Please sign in again to create characters.',
      );
    }

    var token = await user.getIdToken();
    if (token == null || token.isEmpty) {
      throw const CharacterAiException(
        'Please sign in again to create characters.',
      );
    }

    var response = await _post(path, payload, token, timeout);

    // A session that sat idle can hold an expired token; refresh once before
    // asking the user to sign in again.
    if (response.statusCode == 401) {
      token = await user.getIdToken(true);
      if (token == null || token.isEmpty) {
        throw const CharacterAiException(
          'Please sign in again to create characters.',
        );
      }
      response = await _post(path, payload, token, timeout);
    }

    return _decode(response, path);
  }

  Future<http.Response> _post(
    String path,
    Map<String, dynamic> payload,
    String token,
    Duration timeout,
  ) async {
    final uri = Uri.parse('$_baseUrl$path');

    try {
      return await _client
          .post(
            uri,
            headers: {
              'Authorization': 'Bearer $token',
              'Content-Type': 'application/json',
            },
            body: jsonEncode(payload),
          )
          .timeout(timeout + AIConfig.callTimeoutGrace);
    } on TimeoutException {
      throw CharacterAiException(
        'The character request took longer than ${timeout.inSeconds} seconds '
        'and was cancelled. Please try again.',
      );
    } catch (error) {
      debugPrint('Character request to $path failed: $error');
      throw const CharacterAiException(
        'Could not reach the AI service. Please check your connection and '
        'try again.',
      );
    }
  }

  Map<String, dynamic> _decode(http.Response response, String path) {
    Map<String, dynamic> body = const <String, dynamic>{};
    if (response.body.isNotEmpty) {
      try {
        final decoded = jsonDecode(response.body);
        if (decoded is Map) body = Map<String, dynamic>.from(decoded);
      } catch (_) {
        // Handled by the status checks below.
      }
    }

    final status = response.statusCode;
    if (status >= 200 && status < 300) {
      if (body.isEmpty) {
        throw const CharacterAiException(
          'The AI service returned an unexpected response. Please try again.',
        );
      }
      return body;
    }

    final error = body['error'];
    String? code;
    String? serverMessage;

    if (error is Map) {
      code = (error['code'] ?? '').toString();
      serverMessage = (error['message'] ?? '').toString().trim();
    } else if (error is String) {
      serverMessage = error.trim();
    }

    debugPrint(
      'Character request to $path failed (HTTP $status, '
      'code ${code ?? "unknown"}): ${serverMessage ?? "no message"}',
    );

    final message = serverMessage == null || serverMessage.isEmpty
        ? _defaultMessage(status)
        : serverMessage;

    throw CharacterAiException(
      message,
      isNotConfigured: code == 'AI_NOT_CONFIGURED',
      isDailyLimit: code == 'DAILY_LIMIT',
    );
  }

  String _defaultMessage(int status) {
    switch (status) {
      case 400:
      case 422:
        return 'The character description was rejected. Please change it and '
            'try again.';
      case 401:
        return 'Please sign in again to create characters.';
      case 429:
        return 'That is a lot of character requests in a short time. '
            'Please wait a moment and try again.';
      case 503:
        return 'Character generation is not available right now. '
            'Please try again later.';
      default:
        return 'The character request failed. Please try again.';
    }
  }
}
