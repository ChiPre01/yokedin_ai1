import 'package:yoked_in/studio/encode/studio_encoder.dart';

/// Desktop builds have no Studio encoder. Studio targets Android, iOS and the
/// web, so this only keeps the project compiling on other targets.
StudioEncoder? createPlatformStudioEncoder() => null;
