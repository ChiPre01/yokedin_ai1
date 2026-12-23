package com.yokedin.app

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RectF
import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMetadataRetriever
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.Executors
import kotlin.math.max
import kotlin.math.min

/**
 * Device-side media access for Yoked In Studio.
 *
 * The Dart editor asks this channel for three things only: what a local file
 * contains, one decoded frame, and the audio track as PCM WAV. Everything is
 * read from the file the user already picked and decoded with the codecs that
 * ship with Android. There is no upload, no download and no third-party binary.
 *
 * Work runs on a single background executor because decoding a frame or an
 * audio track on the platform thread would stall the UI.
 */
class StudioMediaPlugin(
    private val context: Context,
    messenger: BinaryMessenger,
) : MethodChannel.MethodCallHandler {

    companion object {
        const val CHANNEL = "yoked_in/studio_media"
        private const val TIMEOUT_US = 10_000L
    }

    private val channel = MethodChannel(messenger, CHANNEL).also {
        it.setMethodCallHandler(this)
    }

    private val worker = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "studio-media").apply { isDaemon = true }
    }
    private val main = Handler(Looper.getMainLooper())
    private var disposed = false

    fun dispose() {
        disposed = true
        channel.setMethodCallHandler(null)
        worker.shutdownNow()
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        worker.execute {
            val value: Any?
            try {
                value = when (call.method) {
                    "probe" -> probe(call)
                    "frame" -> frame(call)
                    "pcm" -> pcm(call)
                    else -> {
                        main.post { result.notImplemented() }
                        return@execute
                    }
                }
            } catch (error: Exception) {
                main.post {
                    result.error(
                        "STUDIO_MEDIA",
                        error.message ?: "The device could not read this media file.",
                        null,
                    )
                }
                return@execute
            }

            if (!disposed) {
                main.post { result.success(value) }
            }
        }
    }

    // ---------------------------------------------------------------
    // Probe
    // ---------------------------------------------------------------

    private fun probe(call: MethodCall): Map<String, Any> {
        val path = call.argument<String>("path") ?: ""
        val kind = call.argument<String>("kind") ?: "video"
        require(path.isNotEmpty()) { "No file path was given." }
        require(File(path).exists()) { "That file is no longer on this device." }

        val retriever = MediaMetadataRetriever()
        try {
            retriever.setDataSource(path)

            val duration = retriever
                .extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)
                ?.toLongOrNull() ?: 0L

            var width = retriever
                .extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)
                ?.toIntOrNull() ?: 0
            var height = retriever
                .extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)
                ?.toIntOrNull() ?: 0
            val rotation = retriever
                .extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)
                ?.toIntOrNull() ?: 0

            if (rotation == 90 || rotation == 270) {
                val swap = width
                width = height
                height = swap
            }

            val hasAudio = kind == "audio" ||
                retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_HAS_AUDIO) == "yes"

            return mapOf(
                "durationMs" to duration,
                "width" to width,
                "height" to height,
                "hasAudio" to hasAudio,
            )
        } finally {
            try {
                retriever.release()
            } catch (_: Exception) {
            }
        }
    }

    // ---------------------------------------------------------------
    // One frame
    // ---------------------------------------------------------------

    private fun frame(call: MethodCall): Map<String, Any> {
        val path = call.argument<String>("path") ?: ""
        val timeMs = (call.argument<Number>("timeMs") ?: 0).toLong()
        val targetWidth = call.argument<Int>("width") ?: 0
        val targetHeight = call.argument<Int>("height") ?: 0

        require(path.isNotEmpty()) { "No file path was given." }
        require(targetWidth > 0 && targetHeight > 0) { "Invalid frame size." }

        val retriever = MediaMetadataRetriever()
        val bitmap: Bitmap?
        try {
            retriever.setDataSource(path)
            bitmap = retriever.getFrameAtTime(
                max(0L, timeMs) * 1000L,
                MediaMetadataRetriever.OPTION_CLOSEST_SYNC,
            )
        } finally {
            try {
                retriever.release()
            } catch (_: Exception) {
            }
        }

        if (bitmap == null) {
            throw IllegalStateException("This position has no decodable frame.")
        }

        val canvasBitmap = Bitmap.createBitmap(
            targetWidth,
            targetHeight,
            Bitmap.Config.ARGB_8888,
        )
        canvasBitmap.eraseColor(Color.TRANSPARENT)

        val scale = min(
            targetWidth.toFloat() / bitmap.width,
            targetHeight.toFloat() / bitmap.height,
        )
        val drawWidth = bitmap.width * scale
        val drawHeight = bitmap.height * scale
        val left = (targetWidth - drawWidth) / 2f
        val top = (targetHeight - drawHeight) / 2f

        val canvas = Canvas(canvasBitmap)
        canvas.drawBitmap(
            bitmap,
            null,
            RectF(left, top, left + drawWidth, top + drawHeight),
            Paint(Paint.FILTER_BITMAP_FLAG or Paint.ANTI_ALIAS_FLAG),
        )
        if (bitmap !== canvasBitmap) bitmap.recycle()

        val pixels = IntArray(targetWidth * targetHeight)
        canvasBitmap.getPixels(pixels, 0, targetWidth, 0, 0, targetWidth, targetHeight)
        canvasBitmap.recycle()

        // Flutter wants straight RGBA; Android hands us ARGB ints.
        val rgba = ByteArray(targetWidth * targetHeight * 4)
        var out = 0
        for (pixel in pixels) {
            rgba[out++] = ((pixel shr 16) and 0xFF).toByte()
            rgba[out++] = ((pixel shr 8) and 0xFF).toByte()
            rgba[out++] = (pixel and 0xFF).toByte()
            rgba[out++] = ((pixel ushr 24) and 0xFF).toByte()
        }

        return mapOf(
            "bytes" to rgba,
            "width" to targetWidth,
            "height" to targetHeight,
        )
    }

    // ---------------------------------------------------------------
    // Audio track to PCM WAV
    // ---------------------------------------------------------------

    private fun pcm(call: MethodCall): String {
        val path = call.argument<String>("path") ?: ""
        require(path.isNotEmpty()) { "No file path was given." }

        val extractor = MediaExtractor()
        var codec: MediaCodec? = null
        val output = File(context.cacheDir, "studio_pcm_${System.currentTimeMillis()}.wav")

        try {
            extractor.setDataSource(path)

            var trackIndex = -1
            var format: MediaFormat? = null
            for (index in 0 until extractor.trackCount) {
                val candidate = extractor.getTrackFormat(index)
                val mime = candidate.getString(MediaFormat.KEY_MIME) ?: ""
                if (mime.startsWith("audio/")) {
                    trackIndex = index
                    format = candidate
                    break
                }
            }

            if (trackIndex < 0 || format == null) {
                throw IllegalStateException("This file has no audio track.")
            }

            extractor.selectTrack(trackIndex)

            val mime = format.getString(MediaFormat.KEY_MIME) ?: ""
            val sampleRate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
            val channels = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT)

            // Ask for plain 16-bit PCM when the format supports the key.
            if (!format.containsKey(MediaFormat.KEY_PCM_ENCODING)) {
                try {
                    format.setInteger(
                        MediaFormat.KEY_PCM_ENCODING,
                        AudioFormat.ENCODING_PCM_16BIT,
                    )
                } catch (_: Exception) {
                }
            }

            val decoder = MediaCodec.createDecoderByType(mime)
            decoder.configure(format, null, null, 0)
            decoder.start()
            codec = decoder

            FileOutputStream(output).use { stream ->
                // Reserve the 44-byte header; the real sizes are patched after
                // decoding, so a cancelled export never leaves a broken file.
                stream.write(ByteArray(44))

                val info = MediaCodec.BufferInfo()
                var inputDone = false
                var outputDone = false
                var written = 0L
                var guard = 0

                while (!outputDone && guard < 2_000_000) {
                    guard += 1

                    if (!inputDone) {
                        val inputIndex = decoder.dequeueInputBuffer(TIMEOUT_US)
                        if (inputIndex >= 0) {
                            val buffer = decoder.getInputBuffer(inputIndex)
                                ?: throw IllegalStateException("No decoder input buffer.")
                            buffer.clear()

                            val size = extractor.readSampleData(buffer, 0)
                            if (size < 0) {
                                decoder.queueInputBuffer(
                                    inputIndex,
                                    0,
                                    0,
                                    0,
                                    MediaCodec.BUFFER_FLAG_END_OF_STREAM,
                                )
                                inputDone = true
                            } else {
                                decoder.queueInputBuffer(
                                    inputIndex,
                                    0,
                                    size,
                                    extractor.sampleTime,
                                    0,
                                )
                                extractor.advance()
                            }
                        }
                    }

                    val outputIndex = decoder.dequeueOutputBuffer(info, TIMEOUT_US)

                    when {
                        outputIndex == MediaCodec.INFO_TRY_AGAIN_LATER -> {
                            // Keep draining; the loop guard handles a stuck codec.
                        }

                        outputIndex == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                            // The decoder's actual rate/channels can differ from
                            // the container's; the WAV must match the samples.
                        }

                        outputIndex >= 0 -> {
                            val buffer = decoder.getOutputBuffer(outputIndex)
                            if (buffer != null && info.size > 0) {
                                val chunk = ByteArray(info.size)
                                buffer.position(info.offset)
                                buffer.limit(info.offset + info.size)
                                buffer.get(chunk)
                                stream.write(chunk)
                                written += chunk.size
                            }
                            decoder.releaseOutputBuffer(outputIndex, false)

                            if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) {
                                outputDone = true
                            }
                        }
                    }
                }

                if (written <= 0) {
                    throw IllegalStateException("The audio track decoded to silence.")
                }

                stream.flush()
            }

            writeWavHeader(output, sampleRate, channels, (output.length() - 44).toInt())
            return output.absolutePath
        } catch (error: Exception) {
            output.delete()
            throw error
        } finally {
            try {
                codec?.stop()
            } catch (_: Exception) {
            }
            try {
                codec?.release()
            } catch (_: Exception) {
            }
            try {
                extractor.release()
            } catch (_: Exception) {
            }
        }
    }

    private fun writeWavHeader(file: File, sampleRate: Int, channels: Int, dataLength: Int) {
        val byteRate = sampleRate * channels * 2
        val header = ByteBuffer.allocate(44).order(ByteOrder.LITTLE_ENDIAN)

        header.put("RIFF".toByteArray(Charsets.US_ASCII))
        header.putInt(36 + dataLength)
        header.put("WAVE".toByteArray(Charsets.US_ASCII))
        header.put("fmt ".toByteArray(Charsets.US_ASCII))
        header.putInt(16)
        header.putShort(1) // PCM
        header.putShort(channels.toShort())
        header.putInt(sampleRate)
        header.putInt(byteRate)
        header.putShort((channels * 2).toShort())
        header.putShort(16)
        header.put("data".toByteArray(Charsets.US_ASCII))
        header.putInt(dataLength)

        RandomAccessFile(file, "rw").use { raf ->
            raf.seek(0)
            raf.write(header.array())
        }
    }
}
