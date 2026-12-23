package com.yokedin.app

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {

    private var movieEncoder: MovieEncoderPlugin? = null
    private var studioMedia: StudioMediaPlugin? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        // Movie Studio renders frames in Dart and encodes them with the
        // platform encoder, so this channel is the export pipeline's last step.
        movieEncoder = MovieEncoderPlugin(
            applicationContext,
            flutterEngine.dartExecutor.binaryMessenger,
        )

        // Yoked In Studio reads frames and PCM straight from the user's local
        // files, so the editor never needs the media uploaded anywhere.
        studioMedia = StudioMediaPlugin(
            applicationContext,
            flutterEngine.dartExecutor.binaryMessenger,
        )
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        movieEncoder?.dispose()
        movieEncoder = null
        studioMedia?.dispose()
        studioMedia = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
