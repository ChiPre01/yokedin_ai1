import 'package:yoked_in/ai/movies/encode/movie_encoder.dart';

/// Platforms with no Movie Studio encoder (desktop).
///
/// Movie Studio is targeted at Android, iOS and web; on a desktop build the
/// export step reports that clearly instead of writing a broken file.
MovieEncoder? createPlatformMovieEncoder() => null;
