import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:flutter/foundation.dart';
import 'package:yoked_in/studio/media/studio_media_source.dart';
import 'package:yoked_in/studio/model/studio_project.dart';
import 'package:yoked_in/studio/project/studio_project_store.dart';

@JS('studioMediaBridge')
external JSObject? get _bridge;

/// Project JSON in the browser's own localStorage.
///
/// Media cannot live in localStorage, so a browser project keeps object URLs
/// for this session and reports missing media on reopen; the editor offers a
/// relink action for exactly that case.
class _StudioProjectStoreWeb implements StudioProjectStore {
  static const String _prefix = 'studio_project_';

  @override
  Future<List<StudioProject>> list() async {
    final projects = <StudioProject>[];
    for (final key in _keys()) {
      final raw = _get(key);
      if (raw.isEmpty) continue;
      final project = _decode(raw);
      if (project != null) projects.add(project);
    }
    projects.sort((a, b) {
      final left = a.updatedAt ?? a.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0);
      final right = b.updatedAt ?? b.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0);
      return right.compareTo(left);
    });
    return projects;
  }

  @override
  Future<StudioProject?> load(String id) async {
    final raw = _get('$_prefix$id');
    if (raw.isEmpty) return null;
    return _decode(raw);
  }

  StudioProject? _decode(String raw) {
    try {
      final project = StudioProject.fromMap(jsonDecode(raw));
      return project.id.isEmpty ? null : project;
    } catch (error) {
      debugPrint('Browser project could not be read: $error');
      return null;
    }
  }

  @override
  Future<bool> save(StudioProject project) async {
    final bridge = _bridge;
    if (bridge == null) return false;
    try {
      final stamped = project.copyWith(updatedAt: DateTime.now());
      final json = jsonEncode(stamped.toMap());
      final saved = bridge.callMethod<JSAny?>(
        'storageSet'.toJS,
        '$_prefix${project.id}'.toJS,
        json.toJS,
      );
      return saved?.dartify() == true;
    } catch (error) {
      debugPrint('Browser project could not be saved: $error');
      return false;
    }
  }

  @override
  Future<void> delete(String id) async {
    final project = await load(id);
    _bridge?.callMethod<JSAny?>('storageRemove'.toJS, '$_prefix$id'.toJS);

    // The project's media lives in IndexedDB; remove the copies that only this
    // project used so deleting it really frees the space.
    if (project == null) return;
    final platform = createStudioMediaPlatform();
    for (final asset in project.assets) {
      if (asset.path.startsWith('studio-media://')) {
        await platform.deleteFile(asset.path);
      }
    }
  }

  @override
  Future<String> location() async => 'This browser';

  List<String> _keys() {
    final bridge = _bridge;
    if (bridge == null) return const [];
    try {
      final result = bridge.callMethod<JSAny?>('storageKeys'.toJS, _prefix.toJS);
      final list = result?.dartify();
      if (list is List) {
        return list.map((item) => item.toString()).toList();
      }
      return const [];
    } catch (_) {
      return const [];
    }
  }

  String _get(String key) {
    final bridge = _bridge;
    if (bridge == null) return '';
    try {
      final value = bridge.callMethod<JSAny?>('storageGet'.toJS, key.toJS);
      return (value?.dartify() ?? '').toString();
    } catch (_) {
      return '';
    }
  }
}

StudioProjectStore createPlatformStudioProjectStore() =>
    _StudioProjectStoreWeb();
