package com.yokedin.app

import android.content.Context
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.media.MediaMuxer
import android.os.StatFs
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.nio.ByteBuffer

/**
 * Device-side movie encoder.
 *
 * The Flutter renderer hands over raw RGBA frames; this class turns them into
 * H.264 with the platform MediaCodec, encodes the already-mixed dialogue WAV as
 * AAC, and writes both tracks into one MP4 with MediaMuxer.
 *
 * Nothing here uploads anything: the file is written to the app's own cache
 * directory and the Dart side saves or shares it afterwards.
 *
 * No FFmpeg, no bundled codecs: the encoder ships with Android, so there is no
 * extra binary, no GPL component and no licence review for this path.
 */
class MovieEncoderPlugin(
    private val context: Context,
    messenger: BinaryMessenger,
) : MethodChannel.MethodCallHandler {

    companion object {
        const val CHANNEL = "yoked_in/movie_encoder"
        private const val TIMEOUT_US = 10_000L
    }

    private val channel = MethodChannel(messenger, CHANNEL).also {
        it.setMethodCallHandler(this)
    }

    private var session: MovieEncoderSession? = null

    fun dispose() {
        session?.cancel()
        session = null
        channel.setMethodCallHandler(null)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "start" -> {
                    session?.cancel()
                    session = MovieEncoderSession(
                        width = call.argument<Int>("width") ?: 0,
                        height = call.argument<Int>("height") ?: 0,
                        fps = call.argument<Int>("fps") ?: 24,
                        bitrateKbps = call.argument<Int>("bitrateKbps") ?: 4000,
                        outputPath = call.argument<String>("outputPath") ?: "",
                        audioPath = call.argument<String>("audioPath") ?: "",
                    ).also { it.start() }
                    result.success(null)
                }

                "addFrame" -> {
                    val active = session
                        ?: throw IllegalStateException("The encoder is not running.")
                    val bytes = call.argument<ByteArray>("bytes")
                        ?: throw IllegalArgumentException("No frame data was sent.")
                    active.addFrame(
                        rgba = bytes,
                        timestampMs = (call.argument<Number>("timestampMs") ?: 0).toLong(),
                        keyFrame = call.argument<Boolean>("keyFrame") ?: false,
                    )
                    result.success(null)
                }

                "finish" -> {
                    val active = session
                        ?: throw IllegalStateException("The encoder is not running.")
                    session = null
                    result.success(active.finish())
                }

                "cancel" -> {
                    session?.cancel()
                    session = null
                    result.success(null)
                }

                "freeBytes" -> {
                    val stat = StatFs(context.filesDir.absolutePath)
                    result.success(stat.availableBytes)
                }

                else -> result.notImplemented()
            }
        } catch (error: Exception) {
            result.error(
                "MOVIE_ENCODER",
                error.message ?: "The device video encoder failed.",
                null,
            )
        }
    }
}

/** One in-progress encode. Not reusable: a new session is made per export. */
private class MovieEncoderSession(
    private val width: Int,
    private val height: Int,
    private val fps: Int,
    private val bitrateKbps: Int,
    private val outputPath: String,
    private val audioPath: String,
) {
    private companion object {
        const val TIMEOUT_US = 10_000L
    }

    private var muxer: MediaMuxer? = null
    private var codec: MediaCodec? = null
    private var videoTrack = -1
    private var audioTrack = -1
    private var muxerStarted = false

    private var audioFormat: MediaFormat? = null
    private val audioSamples = mutableListOf<AudioSample>()
    private var audioWritten = false

    private var frameIndex = 0
    private var lastPtsUs = 0L
    private var eosQueued = false

    private data class AudioSample(val bytes: ByteArray, val ptsUs: Long)

    fun start() {
        require(width > 0 && height > 0) { "Invalid frame size." }
        require(width % 2 == 0 && height % 2 == 0) { "Frame size must be even." }
        require(outputPath.isNotEmpty()) { "An output path is required." }

        if (audioPath.isNotEmpty()) {
            encodeAudio(audioPath)
        }

        val file = File(outputPath)
        file.parentFile?.mkdirs()
        if (file.exists()) file.delete()

        muxer = MediaMuxer(outputPath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)

        val format = MediaFormat.createVideoFormat(
            MediaFormat.MIMETYPE_VIDEO_AVC,
            width,
            height,
        ).apply {
            setInteger(
                MediaFormat.KEY_COLOR_FORMAT,
                MediaCodecInfo.CodecCapabilities.COLOR_FormatYUV420Flexible,
            )
            setInteger(MediaFormat.KEY_BIT_RATE, Math.max(500, bitrateKbps) * 1000)
            setInteger(MediaFormat.KEY_FRAME_RATE, if (fps > 0) fps else 24)
            // A key frame every second keeps the file seekable.
            setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
        }

        val encoder = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
        encoder.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        encoder.start()
        codec = encoder
    }

    fun addFrame(rgba: ByteArray, timestampMs: Long, keyFrame: Boolean) {
        val encoder = codec ?: throw IllegalStateException("The encoder is not running.")
        if (eosQueued) return

        val expected = width * height * 4
        require(rgba.size == expected) {
            "Frame data was ${rgba.size} bytes, expected $expected."
        }

        val ptsUs = Math.max(timestampMs, lastPtsUs) * 1000
        lastPtsUs = ptsUs

        var queued = false
        var attempts = 0

        while (!queued && attempts < 20) {
            val index = encoder.dequeueInputBuffer(TIMEOUT_US)
            if (index < 0) {
                attempts += 1
                drain(endOfStream = false)
                continue
            }

            val image = encoder.getInputImage(index)

            if (image != null) {
                fillYuvImage(image, rgba)
                // Presentation size for an Image-backed input buffer.
                encoder.queueInputBuffer(index, 0, width * height * 3 / 2, ptsUs, 0)
            } else {
                val buffer = encoder.getInputBuffer(index)
                    ?: throw IllegalStateException("The encoder gave no input buffer.")
                buffer.clear()
                buffer.put(convertToI420(rgba))
                encoder.queueInputBuffer(index, 0, buffer.position(), ptsUs, 0)
            }

            queued = true
            frameIndex += 1
        }

        if (!queued) {
            throw IllegalStateException("The encoder did not accept a frame.")
        }

        drain(endOfStream = false)
    }

    fun finish(): Map<String, Any> {
        val encoder = codec ?: throw IllegalStateException("The encoder is not running.")

        if (!eosQueued) {
            var attempts = 0
            while (attempts < 20) {
                val index = encoder.dequeueInputBuffer(TIMEOUT_US)
                if (index >= 0) {
                    encoder.queueInputBuffer(
                        index,
                        0,
                        0,
                        lastPtsUs,
                        MediaCodec.BUFFER_FLAG_END_OF_STREAM,
                    )
                    eosQueued = true
                    break
                }
                attempts += 1
                drain(endOfStream = false)
            }
        }

        drain(endOfStream = true)

        try {
            encoder.stop()
        } catch (_: Exception) {
            // Stopping an already-failed encoder is not itself an error.
        }
        encoder.release()
        codec = null

        if (!muxerStarted) {
            // Nothing was ever produced; clean up rather than leave a 0-byte
            // file that looks like a movie.
            releaseMuxer(deleteFile = true)
            throw IllegalStateException(
                "The device encoder produced no video. Try the Battery Saver profile.",
            )
        }

        muxer?.stop()
        releaseMuxer(deleteFile = false)

        val file = File(outputPath)

        return mapOf(
            "path" to outputPath,
            "sizeBytes" to file.length().toInt(),
            "durationMs" to (lastPtsUs / 1000).toInt(),
            "hasAudio" to (audioTrack >= 0),
            "width" to width,
            "height" to height,
            "container" to "mp4",
        )
    }

    fun cancel() {
        try {
            codec?.stop()
        } catch (_: Exception) {
        }
        codec?.release()
        codec = null

        releaseMuxer(deleteFile = true)
    }

    private fun releaseMuxer(deleteFile: Boolean) {
        try {
            muxer?.release()
        } catch (_: Exception) {
        }
        muxer = null
        muxerStarted = false

        if (deleteFile) {
            try {
                File(outputPath).delete()
            } catch (_: Exception) {
            }
        }
    }

    // ---------------------------------------------------------------
    // Muxing
    // ---------------------------------------------------------------

    private fun drain(endOfStream: Boolean) {
        val encoder = codec ?: return
        val info = MediaCodec.BufferInfo()

        while (true) {
            val index = encoder.dequeueOutputBuffer(info, if (endOfStream) TIMEOUT_US else 0)

            when {
                index == MediaCodec.INFO_TRY_AGAIN_LATER -> {
                    if (!endOfStream) return
                }

                index == MediaCodec.INFO_OUTPUT_BUFFERS_CHANGED -> {
                    // Deprecated but still reported by some encoders; the
                    // buffers are re-fetched on every write, so nothing to do.
                }

                index == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                    if (videoTrack < 0) {
                        videoTrack = muxer?.addTrack(encoder.outputFormat) ?: -1
                    }
                    startMuxerIfReady()
                }

                index >= 0 -> {
                    val buffer = encoder.getOutputBuffer(index)
                    if (buffer != null) {
                        if (info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG != 0) {
                            // The muxer takes the codec config from the track
                            // format, so the raw config buffer is dropped.
                            info.size = 0
                        }

                        if (info.size > 0 && muxerStarted && videoTrack >= 0) {
                            buffer.position(info.offset)
                            buffer.limit(info.offset + info.size)
                            muxer?.writeSampleData(videoTrack, buffer, info)
                        }
                    }

                    encoder.releaseOutputBuffer(index, false)

                    if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) {
                        return
                    }
                }
            }

            if (endOfStream && index == MediaCodec.INFO_TRY_AGAIN_LATER) {
                return
            }
        }
    }

    private fun startMuxerIfReady() {
        if (muxerStarted) return
        if (videoTrack < 0) return

        val audio = audioFormat
        if (audio != null && audioTrack < 0) {
            audioTrack = muxer?.addTrack(audio) ?: -1
        }

        // Both tracks must be added before the muxer starts; the audio samples
        // are already encoded and buffered, so they can be written first.
        muxer?.start()
        muxerStarted = true

        if (!audioWritten && audioTrack >= 0) {
            val info = MediaCodec.BufferInfo()
            for (sample in audioSamples) {
                info.set(
                    0,
                    sample.bytes.size,
                    sample.ptsUs,
                    0,
                )
                muxer?.writeSampleData(
                    audioTrack,
                    ByteBuffer.wrap(sample.bytes),
                    info,
                )
            }
            audioWritten = true
            audioSamples.clear()
        }
    }

    // ---------------------------------------------------------------
    // Audio
    // ---------------------------------------------------------------

    /** Encodes the mixed PCM WAV into AAC and keeps the samples in memory. */
    private fun encodeAudio(path: String) {
        val wav = WavData.read(File(path)) ?: return

        val format = MediaFormat.createAudioFormat(
            MediaFormat.MIMETYPE_AUDIO_AAC,
            wav.sampleRate,
            wav.channels,
        ).apply {
            setInteger(
                MediaFormat.KEY_AAC_PROFILE,
                MediaCodecInfo.CodecProfileLevel.AACObjectLC,
            )
            setInteger(MediaFormat.KEY_BIT_RATE, 96_000)
            setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, 16_384)
        }

        val encoder = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_AUDIO_AAC)
        encoder.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        encoder.start()

        val info = MediaCodec.BufferInfo()
        val bytesPerFrame = wav.channels * 2
        var offset = 0
        var inputDone = false
        var outputDone = false

        fun presentationUs(at: Int): Long {
            val frames = at / bytesPerFrame
            return frames * 1_000_000L / wav.sampleRate
        }

        var guard = 0

        while (!outputDone && guard < 200_000) {
            guard += 1

            if (!inputDone) {
                val inIndex = encoder.dequeueInputBuffer(TIMEOUT_US)
                if (inIndex >= 0) {
                    val buffer = encoder.getInputBuffer(inIndex)
                    if (buffer == null) {
                        inputDone = true
                    } else {
                        buffer.clear()
                        val remaining = wav.pcm.size - offset

                        if (remaining <= 0) {
                            encoder.queueInputBuffer(
                                inIndex,
                                0,
                                0,
                                presentationUs(wav.pcm.size),
                                MediaCodec.BUFFER_FLAG_END_OF_STREAM,
                            )
                            inputDone = true
                        } else {
                            val count = Math.min(remaining, buffer.capacity())
                            // Whole frames only, so channel data never splits.
                            val aligned = count - (count % bytesPerFrame)
                            buffer.put(wav.pcm, offset, if (aligned > 0) aligned else count)
                            encoder.queueInputBuffer(
                                inIndex,
                                0,
                                if (aligned > 0) aligned else count,
                                presentationUs(offset),
                                0,
                            )
                            offset += if (aligned > 0) aligned else count
                        }
                    }
                }
            }

            val outIndex = encoder.dequeueOutputBuffer(info, TIMEOUT_US)

            if (outIndex == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                audioFormat = encoder.outputFormat
            } else if (outIndex >= 0) {
                val out = encoder.getOutputBuffer(outIndex)

                if (out != null &&
                    info.size > 0 &&
                    info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG == 0
                ) {
                    val data = ByteArray(info.size)
                    out.position(info.offset)
                    out.get(data)
                    audioSamples.add(AudioSample(data, Math.max(0L, info.presentationTimeUs)))
                }

                encoder.releaseOutputBuffer(outIndex, false)

                if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) {
                    outputDone = true
                }
            }
        }

        try {
            encoder.stop()
        } catch (_: Exception) {
        }
        encoder.release()

        if (audioFormat == null || audioSamples.isEmpty()) {
            audioFormat = null
            audioSamples.clear()
        }
    }

    // ---------------------------------------------------------------
    // Colour conversion
    // ---------------------------------------------------------------

    /** RGBA to YUV420 planars, used only when the codec exposes no Image. */
    private fun convertToI420(rgba: ByteArray): ByteArray {
        val ySize = width * height
        val out = ByteArray(ySize + ySize / 2)

        for (y in 0 until height) {
            for (x in 0 until width) {
                val src = (y * width + x) * 4
                val r = rgba[src].toInt() and 0xFF
                val g = rgba[src + 1].toInt() and 0xFF
                val b = rgba[src + 2].toInt() and 0xFF
                out[y * width + x] = clampY(((66 * r + 129 * g + 25 * b + 128) shr 8) + 16)
            }
        }

        var uIndex = ySize
        var vIndex = ySize + ySize / 4

        for (y in 0 until height / 2) {
            for (x in 0 until width / 2) {
                val src = ((y * 2) * width + x * 2) * 4
                val r = rgba[src].toInt() and 0xFF
                val g = rgba[src + 1].toInt() and 0xFF
                val b = rgba[src + 2].toInt() and 0xFF
                out[uIndex++] = clampUv(((-38 * r - 74 * g + 112 * b + 128) shr 8) + 128)
                out[vIndex++] = clampUv(((112 * r - 94 * g - 18 * b + 128) shr 8) + 128)
            }
        }

        return out
    }

    /** Writes RGBA into whatever YUV layout the codec reports. */
    private fun fillYuvImage(image: android.media.Image, rgba: ByteArray) {
        val yPlane = image.planes[0]
        val uPlane = image.planes[1]
        val vPlane = image.planes[2]

        val yBuffer = yPlane.buffer
        val yRowStride = yPlane.rowStride
        val yPixelStride = yPlane.pixelStride

        for (y in 0 until height) {
            var rowStart = y * yRowStride
            var src = y * width * 4

            for (x in 0 until width) {
                val r = rgba[src].toInt() and 0xFF
                val g = rgba[src + 1].toInt() and 0xFF
                val b = rgba[src + 2].toInt() and 0xFF
                yBuffer.put(
                    rowStart + x * yPixelStride,
                    clampY(((66 * r + 129 * g + 25 * b + 128) shr 8) + 16),
                )
                src += 4
            }
        }

        val uBuffer = uPlane.buffer
        val vBuffer = vPlane.buffer
        val uRowStride = uPlane.rowStride
        val uPixelStride = uPlane.pixelStride
        val vRowStride = vPlane.rowStride
        val vPixelStride = vPlane.pixelStride

        for (y in 0 until height / 2) {
            var uRow = y * uRowStride
            var vRow = y * vRowStride
            var srcRow = y * 2 * width * 4

            for (x in 0 until width / 2) {
                val src = srcRow + x * 2 * 4
                val r = rgba[src].toInt() and 0xFF
                val g = rgba[src + 1].toInt() and 0xFF
                val b = rgba[src + 2].toInt() and 0xFF

                val u = clampUv(((-38 * r - 74 * g + 112 * b + 128) shr 8) + 128)
                val v = clampUv(((112 * r - 94 * g - 18 * b + 128) shr 8) + 128)

                if (uBuffer.capacity() > uRow + x * uPixelStride) {
                    uBuffer.put(uRow + x * uPixelStride, u)
                }
                if (vBuffer.capacity() > vRow + x * vPixelStride) {
                    vBuffer.put(vRow + x * vPixelStride, v)
                }
            }
        }
    }

    private fun clampY(value: Int): Byte =
        Math.max(16, Math.min(235, value)).toByte()

    private fun clampUv(value: Int): Byte =
        Math.max(16, Math.min(240, value)).toByte()
}

/** Minimal 16-bit PCM WAV reader, matching what the app mixes. */
private class WavData(
    val sampleRate: Int,
    val channels: Int,
    val pcm: ByteArray,
) {
    companion object {
        fun read(file: File): WavData? {
            if (!file.exists() || file.length() < 44) return null

            val bytes = try {
                file.readBytes()
            } catch (_: Exception) {
                return null
            }

            if (bytes.size < 44) return null

            fun tag(offset: Int, value: String): Boolean {
                if (offset + value.length > bytes.size) return false
                for (index in value.indices) {
                    if (bytes[offset + index] != value[index].code.toByte()) return false
                }
                return true
            }

            if (!tag(0, "RIFF") || !tag(8, "WAVE")) return null

            var offset = 12
            var sampleRate = 0
            var channels = 0
            var bits = 0
            var dataOffset = -1
            var dataLength = 0

            while (offset + 8 <= bytes.size) {
                val id = String(bytes, offset, 4, Charsets.US_ASCII)
                var size = 0
                for (index in 0 until 4) {
                    size = size or ((bytes[offset + 4 + index].toInt() and 0xFF) shl (index * 8))
                }
                val payload = offset + 8

                if (id == "fmt " && payload + 16 <= bytes.size) {
                    channels = (bytes[payload + 2].toInt() and 0xFF) or
                        ((bytes[payload + 3].toInt() and 0xFF) shl 8)
                    sampleRate = (bytes[payload + 4].toInt() and 0xFF) or
                        ((bytes[payload + 5].toInt() and 0xFF) shl 8) or
                        ((bytes[payload + 6].toInt() and 0xFF) shl 16) or
                        ((bytes[payload + 7].toInt() and 0xFF) shl 24)
                    bits = (bytes[payload + 14].toInt() and 0xFF) or
                        ((bytes[payload + 15].toInt() and 0xFF) shl 8)
                } else if (id == "data") {
                    dataOffset = payload
                    val available = bytes.size - payload
                    dataLength = if (size <= 0 || size > available) available else size
                    break
                }

                if (size % 2 == 1) size += 1
                offset = payload + size
                if (size <= 0) break
            }

            if (channels <= 0 || sampleRate <= 0 || bits != 16) return null
            if (dataOffset < 0 || dataLength <= 0) return null

            val aligned = dataLength - (dataLength % (channels * 2))
            if (aligned <= 0) return null

            return WavData(
                sampleRate = sampleRate,
                channels = channels,
                pcm = bytes.copyOfRange(dataOffset, dataOffset + aligned),
            )
        }
    }
}
