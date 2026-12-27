package com.shimu.vibely

import android.app.Activity
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Intent
import android.database.Cursor
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.PorterDuff
import android.graphics.PorterDuffXfermode
import android.graphics.Rect
import kotlin.math.roundToInt
import kotlin.math.roundToLong
import android.media.MediaMetadataRetriever
import androidx.media3.common.C
import androidx.media3.common.audio.AudioProcessor
import androidx.media3.common.audio.ChannelMixingAudioProcessor
import androidx.media3.common.audio.ChannelMixingMatrix
import androidx.media3.common.audio.SonicAudioProcessor
import androidx.media3.common.Effect
import androidx.media3.effect.MatrixTransformation
import androidx.media3.effect.RgbMatrix
import android.net.Uri
import android.os.Build
import android.os.Bundle
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.OverlaySettings
import androidx.media3.common.VideoCompositorSettings
import androidx.media3.common.util.UnstableApi
import androidx.media3.common.util.Size
import androidx.media3.effect.BitmapOverlay
import androidx.media3.effect.OverlayEffect
import androidx.media3.effect.Presentation
import androidx.media3.effect.SpeedChangeEffect
import androidx.media3.effect.StaticOverlaySettings
import androidx.media3.effect.TextureOverlay
import androidx.media3.transformer.Composition
import androidx.media3.transformer.DefaultEncoderFactory
import androidx.media3.transformer.EditedMediaItem
import androidx.media3.transformer.EditedMediaItemSequence
import androidx.media3.transformer.Effects
import androidx.media3.transformer.ExportException
import androidx.media3.transformer.ExportResult
import androidx.media3.transformer.Transformer
import androidx.media3.transformer.VideoEncoderSettings
import com.google.common.collect.ImmutableList
import android.provider.OpenableColumns
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.util.UUID

class MainActivity : FlutterActivity() {
    private var pendingVideoPickerResult: MethodChannel.Result? = null
    private var pendingAudioEditResult: MethodChannel.Result? = null
    private var pendingVideoEditResult: MethodChannel.Result? = null
    private var pendingAudioPickerResult: MethodChannel.Result? = null
    private var activeTransformer: Transformer? = null
    private lateinit var videoPickerChannel: MethodChannel
    private var sharedVideoUri: Uri? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            DEVICE_INFO_CHANNEL,
        ).setMethodCallHandler { call, result ->
            if (call.method == "getDeviceInfo") {
                result.success(
                    mapOf(
                        "brand" to Build.MANUFACTURER,
                        "model" to Build.MODEL,
                    ),
                )
            } else {
                result.notImplemented()
            }
        }

        videoPickerChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            VIDEO_PICKER_CHANNEL,
        )
        videoPickerChannel.setMethodCallHandler { call, result ->
            if (call.method == "takeSharedVideo") {
                val uri = sharedVideoUri
                sharedVideoUri = null
                if (uri == null) {
                    result.success(null)
                } else {
                    Thread { copyPickedMedia(uri, result, "shared_video", "video.mp4") }.start()
                }
                return@setMethodCallHandler
            }
            if (call.method != "pickVideoFromStorage") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            if (pendingVideoPickerResult != null) {
                result.error("picker_busy", "A video picker is already open.", null)
                return@setMethodCallHandler
            }

            pendingVideoPickerResult = result
            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = "video/*"
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            try {
                startActivityForResult(intent, PICK_VIDEO_REQUEST)
            } catch (_: Exception) {
                pendingVideoPickerResult = null
                result.error("picker_unavailable", "No video picker is available.", null)
            }
        }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            VIDEO_AUDIO_EDITOR_CHANNEL,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "addAudioTrackToVideo" -> addAudioTrackToVideo(call, result)
                "applyVideoEdits" -> applyVideoEdits(call, result)
                "pickAudioFromDevice" -> pickAudioFromDevice(result)
                else -> result.notImplemented()
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        receiveSharedVideo(intent)
    }

    @Suppress("DEPRECATION")
    private fun receiveSharedVideo(intent: Intent) {
        if (intent.action != Intent.ACTION_SEND || intent.type?.startsWith("video/") != true) return
        val uri = if (Build.VERSION.SDK_INT >= 33) {
            intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
        } else {
            intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)
        }
        if (uri?.scheme != "content") return
        sharedVideoUri = uri
        if (::videoPickerChannel.isInitialized) {
            videoPickerChannel.invokeMethod("sharedVideoAvailable", null)
        }
    }

    private fun pickAudioFromDevice(result: MethodChannel.Result) {
        if (pendingAudioPickerResult != null) {
            result.error("picker_busy", "An audio picker is already open.", null)
            return
        }
        pendingAudioPickerResult = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "audio/*"
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        try {
            startActivityForResult(intent, PICK_AUDIO_REQUEST)
        } catch (_: Exception) {
            pendingAudioPickerResult = null
            result.error("picker_unavailable", "No audio picker is available.", null)
        }
    }

    @androidx.annotation.OptIn(UnstableApi::class)
    private fun applyVideoEdits(call: MethodCall, result: MethodChannel.Result) {
        if (pendingAudioEditResult != null || pendingVideoEditResult != null) {
            result.error("editor_busy", "A video edit is already running.", null)
            return
        }

        val canvasAspect = (call.argument<Number>("canvasAspectRatio")?.toFloat() ?: 0f)
        val scale = (call.argument<Number>("backgroundScale")?.toFloat() ?: 1f).coerceIn(.4f, 1f)
        val ranges = call.argument<List<Map<String, Any>>>("segments").orEmpty()
        if (canvasAspect !in .2f..5f || ranges.isEmpty()) {
            result.error("invalid_video_edit", "Choose a canvas and at least one clip.", null)
            return
        }
        val clips = ranges.mapIndexed { index, range ->
            readClip(range) ?: run {
                result.error("invalid_video_edit", "Check the file and trim for clip ${index + 1}.", null)
                return
            }
        }
        val speed = (call.argument<Number>("speed")?.toFloat() ?: 1f).coerceIn(0.5f, 2f)
        val originalVolume = (call.argument<Number>("originalVolume")?.toFloat() ?: 1f).coerceIn(0f, 1f)
        val musicVolume = (call.argument<Number>("musicVolume")?.toFloat() ?: 1f).coerceIn(0f, 1f)
        val musicFile = call.argument<String>("musicPath")?.let(::File)
        val musicTrimStartMs = (call.argument<Number>("musicTrimStartMs")?.toLong() ?: 0L)
            .coerceAtLeast(0L)
        val musicTrimEndMs = call.argument<Number>("musicTrimEndMs")?.toLong()
        val musicDelayMs = (call.argument<Number>("musicDelayMs")?.toLong() ?: 0L)
            .coerceIn(0L, 60_000L)
        val stickerPath = call.argument<String>("stickerPath")
        val backgroundPath = call.argument<String>("backgroundPath")
        val colorMatrix = call.argument<List<Number>>("colorMatrix")
        val overlayPath = call.argument<String>("overlayPath")
        val overlayType = call.argument<String>("overlayType")
        val overlayDurationMs = call.argument<Number>("overlayDurationMs")?.toLong()
        val overlayX = (call.argument<Number>("overlayX")?.toFloat() ?: 0.72f)
            .coerceIn(0.05f, 0.95f)
        val overlayY = (call.argument<Number>("overlayY")?.toFloat() ?: 0.72f)
            .coerceIn(0.05f, 0.95f)
        val overlayScale = (call.argument<Number>("overlayScale")?.toFloat() ?: 0.26f)
            .coerceIn(0.12f, 0.5f)

        val overlayFile = overlayPath?.takeIf(String::isNotBlank)?.let(::File)
        if (overlayPath != null && (overlayFile == null || !overlayFile.isFile)) {
            result.error("missing_overlay", "The selected overlay file is missing.", null)
            return
        }
        if (overlayFile != null && (overlayType != "video" ||
            (speed != 1f && (overlayDurationMs == null || overlayDurationMs <= 0L)))
        ) {
            result.error("invalid_overlay", "Choose a playable video overlay.", null)
            return
        }
        val durationMs = (clips.sumOf { it.endMs - it.startMs } / speed.toDouble()).roundToLong()
        val music = musicFile?.takeIf { musicVolume > 0f && musicDelayMs < durationMs }
        if (music != null) {
            if (!music.isFile) {
                result.error("missing_music", "The selected music file is missing. Choose it again.", null)
                return
            }
            if ((musicTrimEndMs != null && musicTrimEndMs <= musicTrimStartMs) ||
                (musicTrimEndMs == null && (musicDelayMs > 0L || speed != 1f))
            ) {
                result.error("invalid_music_trim", "Choose a playable section of the music and retry.", null)
                return
            }
        }
        if (backgroundPath != null && !File(backgroundPath).isFile) {
            result.error("missing_background", "The background image is missing. Choose it again.", null)
            return
        }
        if (stickerPath != null && !File(stickerPath).isFile) {
            result.error("missing_sticker", "The text/sticker layer is missing. Retry the export.", null)
            return
        }

        val outputFile = File(cacheDir, "edited_${UUID.randomUUID()}.mp4")
        pendingVideoEditResult = result
        try {

            val background = backgroundPath?.let {
                decodeEditorBitmap(it, "Choose another background image.")
            }
            // Every item produces the same upright, even-sized canvas. This
            // includes the original ratio when other sources are appended.
            val height = minOf(1280f, 1280f / canvasAspect,
                if (canvasAspect >= 1f) 720f else 720f / canvasAspect)
            val canvasWidth = (height * canvasAspect / 2).roundToInt() * 2
            val canvasHeight = (height / 2).roundToInt() * 2
            val canvas = Size(canvasWidth, canvasHeight)
            val matrix = colorMatrix?.takeIf { it.size == 20 }?.let { colors ->
                FloatArray(16) { index ->
                    val col = index / 4
                    val row = index % 4
                    if (col == 3 && row < 3) colors[row * 5 + 4].toFloat() / 255f
                    else colors[row * 5 + col].toFloat()
                }
            }

            val withAudio = originalVolume > 0f &&
                clips.distinctBy { it.file }.any { hasAudioTrack(it.file) }
            val items = clips.mapIndexed { index, clip ->
                val effects = mutableListOf<Effect>()
                if (matrix != null) effects += RgbMatrix { _, _ -> matrix }
                effects += Presentation.createForWidthAndHeight(
                    canvasWidth, canvasHeight,
                    if (background == null) Presentation.LAYOUT_SCALE_TO_FIT_WITH_CROP
                    else Presentation.LAYOUT_SCALE_TO_FIT,
                )
                if (background != null) {
                    effects += MatrixTransformation { Matrix().apply { setScale(scale, scale) } }
                }
                // Transition the video first, then paint the static
                // background margins over the edges, matching preview.
                if (index > 0) addTransition(effects, clip.transition)
                if (background != null) {
                    // Draw only the margins of the fitted video. A still image
                    // must not become the primary clock of a looping sequence.
                    effects += backgroundMargins(background, canvas, clip.aspect, scale)
                }
                val media = MediaItem.Builder()
                    .setUri(Uri.fromFile(clip.file))
                    .setClippingConfiguration(
                        MediaItem.ClippingConfiguration.Builder()
                            .setStartPositionMs(clip.startMs)
                            .apply {
                                if (clip.endMs < clip.durationMs) setEndPositionMs(clip.endMs)
                            }
                            .build(),
                    ).build()
                // Apply the constant speed to each clip's local timestamps.
                // setSpeed also scales the preceding clips' offsets in Media3 1.9.2.
                if (speed != 1f) effects += SpeedChangeEffect(speed)
                val audioEffects = if (withAudio) volumeEffects(originalVolume, speed) else emptyList()
                EditedMediaItem.Builder(media)
                    .setRemoveAudio(!withAudio)
                    .setEffects(Effects(audioEffects, effects))
                    .build()
            }
            val sourceSequence = if (withAudio) {
                EditedMediaItemSequence.withAudioAndVideoFrom(items)
            } else {
                EditedMediaItemSequence.withVideoFrom(items)
            }

            val sequences = mutableListOf(sourceSequence)
            if (music != null) {
                sequences += repeatedSequence(
                    C.TRACK_TYPE_AUDIO, musicTrimEndMs?.minus(musicTrimStartMs), durationMs,
                    musicDelayMs, speed,
                ) { lengthMs ->
                    val trim = MediaItem.ClippingConfiguration.Builder()
                        .setStartPositionMs(musicTrimStartMs)
                    if (lengthMs != null) trim.setEndPositionMs(musicTrimStartMs + lengthMs)
                    val media = MediaItem.Builder().setUri(Uri.fromFile(music))
                        .setClippingConfiguration(trim.build()).build()
                    EditedMediaItem.Builder(media)
                        .setRemoveVideo(true)
                        .setEffects(Effects(volumeEffects(musicVolume), emptyList()))
                        .build()
                }
            }
            val compositionBuilder = if (overlayFile != null) {
                // Media3 composites inputs back to front, with input 0 on top.
                val overlaySequence = repeatedSequence(
                    C.TRACK_TYPE_VIDEO, overlayDurationMs, durationMs, 0L, speed,
                ) { lengthMs ->
                    val media = MediaItem.Builder().setUri(Uri.fromFile(overlayFile))
                    if (lengthMs != null && lengthMs != overlayDurationMs) {
                        media.setClippingConfiguration(
                            MediaItem.ClippingConfiguration.Builder().setEndPositionMs(lengthMs).build(),
                        )
                    }
                    EditedMediaItem.Builder(media.build()).setRemoveAudio(true).build()
                }
                val compositorSettings = object : VideoCompositorSettings {
                    private var overlaySettings = StaticOverlaySettings.Builder().build()
                    private val baseSettings = StaticOverlaySettings.Builder().build()

                    override fun getOutputSize(inputSizes: MutableList<Size>): Size {
                        val overlay = inputSizes.first()
                        val factor = minOf(
                            overlayScale * canvasWidth / overlay.width,
                            canvasHeight.toFloat() / overlay.height,
                        )
                        val halfWidth = factor * overlay.width / canvasWidth / 2
                        val halfHeight = factor * overlay.height / canvasHeight / 2
                        overlaySettings = StaticOverlaySettings.Builder()
                            .setScale(factor, factor)
                            .setBackgroundFrameAnchor(
                                overlayX.coerceIn(halfWidth, 1f - halfWidth) * 2 - 1,
                                1 - overlayY.coerceIn(halfHeight, 1f - halfHeight) * 2,
                            ).build()
                        return canvas
                    }

                    override fun getOverlaySettings(inputId: Int, presentationTimeUs: Long) =
                        if (inputId == 0) overlaySettings else baseSettings
                }
                Composition.Builder(listOf(overlaySequence) + sequences)
                    .setVideoCompositorSettings(compositorSettings)
            } else {
                Composition.Builder(sequences)
            }
            val outputEffects = mutableListOf<androidx.media3.common.Effect>()
            if (stickerPath != null) {
                val bitmap = decodeEditorBitmap(
                    stickerPath,
                    "The text/sticker layer could not be read. Retry the export.",
                )
                val stickerOverlay = object : BitmapOverlay() {
                    private var scaleX = 1f
                    private var scaleY = 1f

                    override fun configure(videoSize: Size) {
                        scaleX = videoSize.width.toFloat() / bitmap.width
                        scaleY = videoSize.height.toFloat() / bitmap.height
                    }

                    override fun getBitmap(presentationTimeUs: Long): Bitmap = bitmap

                    override fun getOverlaySettings(presentationTimeUs: Long): OverlaySettings =
                        StaticOverlaySettings.Builder().setScale(scaleX, scaleY).build()
                }
                outputEffects += OverlayEffect(ImmutableList.of<TextureOverlay>(stickerOverlay))
            }
            val composition = compositionBuilder
                .setHdrMode(Composition.HDR_MODE_TONE_MAP_HDR_TO_SDR_USING_OPEN_GL)
                .setEffects(Effects(emptyList(), outputEffects)).build()
            val encoderFactory = DefaultEncoderFactory.Builder(this)
                .setRequestedVideoEncoderSettings(VideoEncoderSettings.Builder().setBitrate(2_500_000).build())
                .build()

            activeTransformer = Transformer.Builder(this)
                .setEncoderFactory(encoderFactory)
                .setAudioMimeType(MimeTypes.AUDIO_AAC)
                .setVideoMimeType(MimeTypes.VIDEO_H264)
                .addListener(object : Transformer.Listener {
                    override fun onCompleted(
                        composition: Composition,
                        exportResult: ExportResult,
                    ) {
                        runOnUiThread {
                            if (pendingVideoEditResult !== result) return@runOnUiThread
                            pendingVideoEditResult = null
                            activeTransformer = null
                            result.success(outputFile.absolutePath)
                        }
                    }

                    override fun onError(
                        composition: Composition,
                        exportResult: ExportResult,
                        exportException: ExportException,
                    ) {
                        runOnUiThread {
                            if (pendingVideoEditResult !== result) return@runOnUiThread
                            pendingVideoEditResult = null
                            activeTransformer = null
                            outputFile.delete()
                            result.error(
                                "video_edit_failed",
                                when (exportException.errorCode) {
                                    ExportException.ERROR_CODE_AUDIO_PROCESSING_FAILED ->
                                        "Could not mix the audio. Try muting the original sound or choosing another audio file."
                                    ExportException.ERROR_CODE_DECODER_INIT_FAILED,
                                    ExportException.ERROR_CODE_DECODING_FAILED,
                                    ExportException.ERROR_CODE_DECODING_FORMAT_UNSUPPORTED -> "A clip could not be decoded. Try an H.264 video."
                                    ExportException.ERROR_CODE_ENCODER_INIT_FAILED,
                                    ExportException.ERROR_CODE_ENCODING_FAILED,
                                    ExportException.ERROR_CODE_ENCODING_FORMAT_UNSUPPORTED -> "Video encoding failed. Close other video apps and retry."
                                    else -> "Could not render this edit (Media3 ${exportException.errorCode}). Check the selected clips and audio."
                                },
                                "code=" + exportException.errorCode + " " +
                                    (exportException.cause?.message
                                        ?: exportException.message),
                            )
                        }
                    }
                })
                .build()
            activeTransformer?.start(composition, outputFile.absolutePath)
        } catch (error: Exception) {
            pendingVideoEditResult = null
            activeTransformer = null
            outputFile.delete()
            result.error("video_edit_failed", "Could not start the export. Check the selected files.", error.message)
        }
    }

    @androidx.annotation.OptIn(UnstableApi::class)
    private fun repeatedSequence(
        track: Int, itemDurationMs: Long?, videoDurationMs: Long, delayMs: Long, speed: Float,
        item: (Long?) -> EditedMediaItem,
    ): EditedMediaItemSequence {
        val sequence = EditedMediaItemSequence.Builder(setOf(track))
        if (delayMs == 0L && speed == 1f) {
            return sequence.addItem(item(itemDurationMs)).setIsLooping(true).build()
        }

        // Media3 1.9.2 cannot render gaps in looping audio. Its loops also
        // follow the unscaled input duration. Bound repeats to the output.
        if (delayMs > 0L) sequence.addGap(delayMs * 1000L)
        val lengthMs = requireNotNull(itemDurationMs)
        val availableMs = videoDurationMs - delayMs
        val repeats = availableMs / lengthMs
        if (repeats > 0L) {
            // Each pass is sequential, as in a normal Media3 loop. Keep one
            // copy of the item and its processors even for very short trims.
            val fullRange = item(lengthMs)
            for (i in 0L until repeats) sequence.addItem(fullRange)
        }
        val tailMs = availableMs % lengthMs
        if (tailMs > 0L) sequence.addItem(item(tailMs))
        return sequence.build()
    }

    private data class Clip(
        val file: File, val startMs: Long, val endMs: Long, val durationMs: Long,
        val aspect: Float, val transition: String,
    )

    private fun readClip(values: Map<String, Any>): Clip? {
        val file = (values["videoPath"] as? String)?.let(::File) ?: return null
        val start = (values["startMs"] as? Number)?.toLong() ?: return null
        val end = (values["endMs"] as? Number)?.toLong() ?: return null
        val duration = (values["durationMs"] as? Number)?.toLong() ?: return null
        val aspect = (values["aspect"] as? Number)?.toFloat() ?: return null
        if (!file.isFile || start < 0 || end <= start || end > duration ||
            !aspect.isFinite() || aspect <= 0) return null
        return Clip(file, start, end, duration, aspect, values["transition"] as? String ?: "none")
    }

    /** Decode an editor layer bitmap safely: capped at 1280px and
     *  converted to a software ARGB_8888 bitmap Media3 can upload. */
    private fun decodeEditorBitmap(path: String, errorMessage: String): Bitmap {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(path, bounds)
        require(bounds.outWidth > 0 && bounds.outHeight > 0) { errorMessage }
        var sampleSize = 1
        while (maxOf(bounds.outWidth, bounds.outHeight) / sampleSize > 1280) {
            sampleSize *= 2
        }
        val options = BitmapFactory.Options().apply {
            inSampleSize = sampleSize
            inPreferredConfig = Bitmap.Config.ARGB_8888
        }
        val decoded = requireNotNull(BitmapFactory.decodeFile(path, options)) {
            errorMessage
        }
        return if (decoded.config == Bitmap.Config.ARGB_8888) {
            decoded
        } else {
            decoded.copy(Bitmap.Config.ARGB_8888, false) ?: decoded
        }
    }

    @OptIn(UnstableApi::class)
    private fun backgroundMargins(
        image: Bitmap, canvas: Size, aspect: Float, scale: Float,
    ): OverlayEffect {
        val width = canvas.width
        val height = canvas.height
        val dx = (width - minOf(width.toFloat(), height * aspect) * scale) / 2
        val dy = (height - minOf(height.toFloat(), width / aspect) * scale) / 2
        val overlay = object : BitmapOverlay() {
            // Allocate only while this clip is being rendered, even when
            // the timeline contains many copies of the same clip.
            private var margins: Bitmap? = null
            override fun getBitmap(presentationTimeUs: Long): Bitmap {
                margins?.let { return it }
                val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
                val target = Canvas(bitmap)
                target.drawImageMargins(image, width, height, dx, dy)
                margins = bitmap
                return bitmap
            }
            override fun release() {
                super.release()
                margins = null
            }
        }
        return OverlayEffect(ImmutableList.of<TextureOverlay>(overlay))
    }

    private fun Canvas.drawImageMargins(
        image: Bitmap, width: Int, height: Int, dx: Float, dy: Float,
    ) {
        drawBitmap(image, null, Rect(0, 0, width, height), Paint(Paint.FILTER_BITMAP_FLAG))
        val clear = Paint().apply { xfermode = PorterDuffXfermode(PorterDuff.Mode.CLEAR) }
        drawRect(dx, dy, width - dx, height - dy, clear)
    }

    @OptIn(UnstableApi::class)
    private fun addTransition(effects: MutableList<Effect>, transition: String) {
        // One effect per cut avoids restarting decoders every 100 ms.
        var firstUs = C.TIME_UNSET
        fun progress(timeUs: Long): Float {
            if (firstUs == C.TIME_UNSET) firstUs = timeUs
            return ((timeUs - firstUs) / 400_000f).coerceIn(0f, 1f)
        }
        when (transition) {
            "fade" -> effects += RgbMatrix { timeUs, _ ->
                val p = progress(timeUs)
                floatArrayOf(p,0f,0f,0f, 0f,p,0f,0f, 0f,0f,p,0f, 0f,0f,0f,1f)
            }
            "zoom" -> effects += MatrixTransformation { timeUs ->
                val z = 1.25f - 0.25f * progress(timeUs)
                Matrix().apply { setScale(z, z) }
            }
            "slide" -> effects += MatrixTransformation { timeUs ->
                Matrix().apply { setTranslate((1f - progress(timeUs)) * .7f, 0f) }
            }
        }
    }

    private fun hasAudioTrack(file: File): Boolean {
        val retriever = MediaMetadataRetriever()
        try {
            retriever.setDataSource(file.absolutePath)
            return retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_HAS_AUDIO) == "yes"
        } catch (_: Exception) {
            // An unreadable metadata probe must not abort the export;
            // Media3 will still report a genuinely undecodable clip.
            return false
        } finally {
            retriever.release()
        }
    }

    @OptIn(UnstableApi::class)
    private fun volumeEffects(volume: Float, speed: Float = 1f): List<AudioProcessor> {
        // All sources must feed the same format into the sequence mixer,
        // including camera mono, surround videos and separate music.
        val mixer = ChannelMixingAudioProcessor()
        for (channels in 1..6) {
            val matrix = ChannelMixingMatrix.createForConstantPower(channels, 2)
            mixer.putChannelMixingMatrix(matrix.scaleBy(volume))
        }
        // Media3 supplies no defaults above 5.1. Mix centre into both
        // channels and preserve the left/right sides of 6.1 and 7.1.
        for (channels in 7..8) {
            val coefficients = FloatArray(channels * 2)
            for (input in 0 until channels) {
                when {
                    input == 3 -> continue // LFE
                    input == 2 || (channels == 7 && input == 6) -> {
                        coefficients[2 * input] = .5f
                        coefficients[2 * input + 1] = .5f
                    }
                    else -> coefficients[2 * input + input % 2] = if (input < 2) 1f else .5f
                }
            }
            mixer.putChannelMixingMatrix(ChannelMixingMatrix(channels, 2, coefficients).scaleBy(volume))
        }
        val resampler = SonicAudioProcessor().apply {
            setOutputSampleRateHz(48_000)
            setSpeed(speed)
        }
        return listOf(mixer, resampler)
    }

    @OptIn(UnstableApi::class)
    private fun addAudioTrackToVideo(
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        if (pendingAudioEditResult != null || pendingVideoEditResult != null) {
            result.error("editor_busy", "A video edit is already running.", null)
            return
        }

        val videoPath = call.argument<String>("videoPath")
        val audioPath = call.argument<String>("audioPath")
        if (videoPath.isNullOrBlank() || audioPath.isNullOrBlank()) {
            result.error("invalid_paths", "Video and audio paths are required.", null)
            return
        }

        val videoFile = File(videoPath)
        val audioFile = File(audioPath)
        if (!videoFile.isFile || !audioFile.isFile) {
            result.error("missing_input", "The video or music file is missing.", null)
            return
        }

        val outputFile = File(cacheDir, "edited_${UUID.randomUUID()}.mp4")
        pendingAudioEditResult = result

        try {
            // Normalize both sources to stereo 48 kHz; merging a 44.1 kHz
            // song with a 48 kHz video otherwise fails in the mixer.
            val videoItem = EditedMediaItem.Builder(
                MediaItem.fromUri(Uri.fromFile(videoFile)),
            ).setEffects(Effects(volumeEffects(1f), emptyList())).build()
            val musicItem = EditedMediaItem.Builder(
                MediaItem.fromUri(Uri.fromFile(audioFile)),
            ).setRemoveVideo(true)
                .setEffects(Effects(volumeEffects(1f), emptyList())).build()
            val videoSequence = EditedMediaItemSequence.withAudioAndVideoFrom(
                listOf(videoItem),
            )
            val musicSequence = EditedMediaItemSequence.withAudioFrom(
                listOf(musicItem),
            ).buildUpon().setIsLooping(true).build()
            val composition = Composition.Builder(
                videoSequence,
                musicSequence,
            ).build()

            activeTransformer = Transformer.Builder(this)
                .setAudioMimeType(MimeTypes.AUDIO_AAC)
                .addListener(object : Transformer.Listener {
                    override fun onCompleted(
                        composition: Composition,
                        exportResult: ExportResult,
                    ) {
                        runOnUiThread {
                            if (pendingAudioEditResult !== result) return@runOnUiThread
                            pendingAudioEditResult = null
                            activeTransformer = null
                            result.success(outputFile.absolutePath)
                        }
                    }

                    override fun onError(
                        composition: Composition,
                        exportResult: ExportResult,
                        exportException: ExportException,
                    ) {
                        runOnUiThread {
                            if (pendingAudioEditResult !== result) return@runOnUiThread
                            pendingAudioEditResult = null
                            activeTransformer = null
                            outputFile.delete()
                            result.error(
                                "video_edit_failed",
                                "Could not add music to the video.",
                                exportException.message,
                            )
                        }
                    }
                })
                .build()
            activeTransformer?.start(composition, outputFile.absolutePath)
        } catch (error: Exception) {
            pendingAudioEditResult = null
            activeTransformer = null
            outputFile.delete()
            result.error(
                "video_edit_failed",
                "Could not start video editing.",
                error.message,
            )
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (savedInstanceState == null) receiveSharedVideo(intent)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                "new_reels",
                "New reels",
                NotificationManager.IMPORTANCE_HIGH,
            ).apply {
                description = "Notifications when someone shares a new reel."
            }
            getSystemService(NotificationManager::class.java)
                ?.createNotificationChannel(channel)
        }
    }

    override fun onDestroy() {
        activeTransformer?.cancel()
        activeTransformer = null
        pendingAudioEditResult = null
        pendingVideoEditResult = null
        pendingAudioPickerResult = null
        super.onDestroy()
    }

    @Deprecated("Deprecated by Android, retained for the document picker callback")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        val result = when (requestCode) {
            PICK_VIDEO_REQUEST -> pendingVideoPickerResult.also {
                pendingVideoPickerResult = null
            }
            PICK_AUDIO_REQUEST -> pendingAudioPickerResult.also {
                pendingAudioPickerResult = null
            }
            else -> return
        } ?: return
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            result.success(null)
            return
        }

        val isAudio = requestCode == PICK_AUDIO_REQUEST
        Thread {
            copyPickedMedia(
                uri = uri,
                result = result,
                prefix = if (isAudio) "picked_audio" else "picked_video",
                fallbackName = if (isAudio) "audio.mp3" else "video.mp4",
            )
        }.start()
    }

    private fun copyPickedMedia(
        uri: Uri,
        result: MethodChannel.Result,
        prefix: String,
        fallbackName: String,
    ) {
        try {
            val displayName = getContentResolver().query(
                uri,
                arrayOf(OpenableColumns.DISPLAY_NAME),
                null,
                null,
                null,
            )?.use { cursor: Cursor ->
                val nameIndex = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (cursor.moveToFirst() && nameIndex >= 0) {
                    cursor.getString(nameIndex)?.takeIf { it.isNotBlank() }
                } else {
                    null
                }
            } ?: fallbackName

            val safeName = displayName.replace(Regex("[^A-Za-z0-9._-]"), "_")
            val target = File(cacheDir, "${prefix}_${UUID.randomUUID()}_$safeName")
            val input = getContentResolver().openInputStream(uri)
                ?: error("The selected video could not be opened.")
            input.use { source ->
                FileOutputStream(target).use { output ->
                    val buffer = ByteArray(64 * 1024)
                    while (true) {
                        val count = source.read(buffer)
                        if (count < 0) break
                        output.write(buffer, 0, count)
                    }
                }
            }
            runOnUiThread { result.success(target.absolutePath) }
        } catch (error: Exception) {
            runOnUiThread {
                result.error(
                    "video_import_failed",
                    "Could not import the selected video.",
                    error.message,
                )
            }
        }
    }

    private companion object {
        const val PICK_VIDEO_REQUEST = 4117
        const val PICK_AUDIO_REQUEST = 4118
        const val DEVICE_INFO_CHANNEL = "linkup/device_info"
        const val VIDEO_PICKER_CHANNEL = "linkup/device_video_picker"
        const val VIDEO_AUDIO_EDITOR_CHANNEL = "linkup/video_audio_editor"
    }
}
