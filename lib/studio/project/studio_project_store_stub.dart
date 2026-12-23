import 'package:yoked_in/studio/model/studio_project.dart';
import 'package:yoked_in/studio/project/studio_project_store.dart';

/// Platforms Studio does not target: projects are kept for the session only.
class _StudioProjectStoreStub implements StudioProjectStore {
  final Map<String, StudioProject> _memory = {};

  @override
  Future<List<StudioProject>> list() async => _memory.values.toList();

  @override
  Future<StudioProject?> load(String id) async => _memory[id];

  @override
  Future<bool> save(StudioProject project) async {
    _memory[project.id] = project;
    return true;
  }

  @override
  Future<void> delete(String id) async {
    _memory.remove(id);
  }

  @override
  Future<String> location() async => 'This device';
}

StudioProjectStore createPlatformStudioProjectStore() =>
    _StudioProjectStoreStub();
