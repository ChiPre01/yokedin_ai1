import 'package:yoked_in/studio/encode/studio_encoder.dart';
import 'package:yoked_in/studio/encode/studio_mobile_encoder.dart';

StudioEncoder? createPlatformStudioEncoder() => StudioMobileEncoder();
