import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:yoked_in/studio/model/studio_project.dart';
import 'package:yoked_in/studio/project/studio_project_store.dart';

/// Project JSON in the app's own documents directory.
///
/// Only edit decisions are stored here. The media stays wherever the user
/// picked it, so a deleted project never deletes their video.
class _StudioProjectStoreIo implements StudioProjectStore {
  Directory? _cached;

  @override
  Future<List<StudioProject>> list() async {
    final directory = await _directory();
    if (directory == null) return const [];

    final projects = <StudioProject>[];
    try {
      final entries = await directory.list().toList();
      for (final entry in entries) {
        if (entry is! File || !entry.path.endsWith('.json')) continue;
        final project = await _read(entry);
        if (project != null) projects.add(project);
      }
    } catch (error) {
      debugPrint('Studio projects could not be listed: $error');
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
    final directory = await _directory();
    if (directory == null) return null;
    final file = File('${directory.path}/$id.json');
    return _read(file);
  }

  Future<StudioProject?> _read(File file) async {
    try {
      if (!await file.exists()) return null;
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) return null;
      final decoded = jsonDecode(raw);
      final project = StudioProject.fromMap(decoded);
      return project.id.isEmpty ? null : project;
    } catch (error) {
      debugPrint('Studio project could not be read: $error');
      return null;
    }
  }

  @override
  Future<bool> save(StudioProject project) async {
    final directory = await _directory();
    if (directory == null) return false;
    try {
      final stamped = project.copyWith(updatedAt: DateTime.now());
      final file = File('${directory.path}/${project.id}.json');

      // Write beside the target and rename, so an interrupted save cannot
      // leave a half-written project that fails to reopen.
      final temporary = File('${file.path}.tmp');
      await temporary.writeAsString(jsonEncode(stamped.toMap()), flush: true);
      await temporary.rename(file.path);
      return true;
    } catch (error) {
      debugPrint('Studio project could not be saved: $error');
      return false;
    }
  }

  @override
  Future<void> delete(String id) async {
    final directory = await _directory();
    if (directory == null) return;
    try {
      final file = File('${directory.path}/$id.json');
      if (await file.exists()) await file.delete();
    } catch (error) {
      debugPrint('Studio project could not be deleted: $error');
    }
  }

  @override
  Future<String> location() async {
    final directory = await _directory();
    return directory?.path ?? '';
  }

  Future<Directory?> _directory() async {
    final cached = _cached;
    if (cached != null) return cached;
    try {
      final base = await getApplicationDocumentsDirectory();
      final directory = Directory('${base.path}/studio_projects');
      if (!await directory.exists()) {
        await directory.create(recursive: true);
      }
      _cached = directory;
      return directory;
    } catch (error) {
      debugPrint('Studio project directory failed: $error');
      return null;
    }
  }
}

StudioProjectStore createPlatformStudioProjectStore() =>
    _StudioProjectStoreIo();
