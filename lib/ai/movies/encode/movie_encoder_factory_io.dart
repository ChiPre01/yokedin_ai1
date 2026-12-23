import 'package:yoked_in/ai/movies/encode/movie_encoder.dart';
import 'package:yoked_in/ai/movies/encode/mobile_encoder.dart';

MovieEncoder? createPlatformMovieEncoder() {
  final encoder = MobileMovieEncoder();
  return encoder.isAvailable ? encoder : null;
}
