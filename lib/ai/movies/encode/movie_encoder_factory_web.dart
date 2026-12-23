import 'package:yoked_in/ai/movies/encode/movie_encoder.dart';
import 'package:yoked_in/ai/movies/encode/web_encoder.dart';

MovieEncoder? createPlatformMovieEncoder() {
  // Capability is checked inside the encoder, which reports a clear message
  // when this browser has no WebCodecs H.264 encoder.
  return WebMovieEncoder();
}
