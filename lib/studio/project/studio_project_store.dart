import 'package:yoked_in/studio/project/studio_project_store_stub.dart'
    if (dart.library.io) 'package:yoked_in/studio/project/studio_project_store_io.dart'
    if (dart.library.js_interop) 'package:yoked_in/studio/project/studio_project_store_web.dart'
    as platform;
import 'package:yoked_in/studio/model/studio_project.dart';

/// Local project storage.
///
/// Projects are JSON on the device (or in the browser's own storage). Media is
/// never copied here as a backup: a project only holds the local path of the
/// user's file, which is what keeps Studio free of cloud storage.
abstract class StudioProjectStore {
  Future<List<StudioProject>> list();

  Future<StudioProject?> load(String id);

  Future<bool> save(StudioProject project);

  Future<void> delete(String id);

  /// Where projects live, for the "storage" line in project settings.
  Future<String> location();
}

StudioProjectStore createStudioProjectStore() =>
    platform.createPlatformStudioProjectStore();
