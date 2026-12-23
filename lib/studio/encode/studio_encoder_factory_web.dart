import 'package:yoked_in/studio/encode/studio_encoder.dart';
import 'package:yoked_in/studio/encode/studio_web_encoder.dart';

StudioEncoder? createPlatformStudioEncoder() => StudioWebEncoder();
