package com.shimu.vibely

import android.app.Activity
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Intent
import android.database.Cursor
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.MediaMetadataRetriever
import androidx.media3.common.C
import androidx.media3.common.audio.AudioProcessor
import androidx.media3.common.audio.ChannelMixingAudioProcessor
import androidx.media3.common.audio.ChannelMixingMatrix
import androidx.media3.common.audio.SpeedProvider
import androidx.media3.effect.AlphaScale
import androidx.media3.effect.RgbMatrix
import androidx.media3.effect.ScaleAndRotateTransformation
import androidx.media3.effect.SpeedChangeEffect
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
import androidx.media3.effect.Crop
import androidx.media3.effect.OverlayEffect
import androidx.media3.effect.Presentation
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

    @OptIn(UnstableApi::class)
    private fun applyVideoEdits(call: MethodCall, result: MethodChannel.Result) {
        if (pendingAudioEditResult != null || pendingVideoEditResult != null) {
            result.error("editor_busy", "A video edit is already running.", null)
            return
        }

        val videoFile = call.argument<String>("videoPath")?.let(::File)
        val startMs = call.argument<Number>("trimStartMs")?.toLong() ?: 0L
        val endMs = call.argument<Number>("trimEndMs")?.toLong() ?: 0L
        val sourceAspect = call.argument<Number>("sourceAspectRatio")?.toFloat() ?: 0f
        val cropAspect = call.argument<Number>("cropAspectRatio")?.toFloat()
        val maxExportHeight = call.argument<Number>("maxExportHeight")?.toInt() ?: 720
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
        val overlayX = (call.argument<Number>("overlayX")?.toFloat() ?: 0.72f)
            .coerceIn(0.05f, 0.95f)
        val overlayY = (call.argument<Number>("overlayY")?.toFloat() ?: 0.72f)
            .coerceIn(0.05f, 0.95f)
        val overlayScale = (call.argument<Number>("overlayScale")?.toFloat() ?: 0.26f)
            .coerceIn(0.12f, 0.5f)

        if (videoFile == null || !videoFile.isFile || endMs <= startMs) {
            result.error("invalid_video_edit", "A valid video trim range is required.", null)
            return
        }
        val overlayFile = overlayPath?.takeIf(String::isNotBlank)?.let(::File)
        if (overlayPath != null && (overlayFile == null || !overlayFile.isFile)) {
            result.error("missing_overlay", "The selected overlay file is missing.", null)
            return
        }
        if (overlayFile != null && overlayType !in setOf("image", "video")) {
            result.error("invalid_overlay", "Choose an image or video overlay.", null)
            return
        }

        // CapCut-style split segments: each range becomes one item in
        // the sequence, exported back-to-back in order. Falls back to
        // the single trim range when no segments are supplied.
        val segmentRanges = (call.argument<List<Map<String, Any>>>("segments")
            ?.mapNotNull { segment ->
                val segmentStart = (segment["startMs"] as? Number)?.toLong()
                    ?: return@mapNotNull null
                val segmentEnd = (segment["endMs"] as? Number)?.toLong()
                    ?: return@mapNotNull null
                val transition = segment["transition"] as? String ?: "none"
                if (segmentEnd > segmentStart) {
                    Triple(segmentStart, segmentEnd, transition)
                } else {
                    null
                }
            }
            ?.takeIf { it.isNotEmpty() }
            ?: listOf(Triple(startMs, endMs, "none")))

        val outputFile = File(cacheDir, "edited_${UUID.randomUUID()}.mp4")
        pendingVideoEditResult = result
        try {

            val videoEffects = mutableListOf<androidx.media3.common.Effect>()
            val audioEffects = volumeEffects(originalVolume).toMutableList()
            if (speed != 1f) {
                val speedProvider = object : SpeedProvider {
                    override fun getSpeed(timeUs: Long): Float = speed
                    override fun getNextSpeedChangeTimeUs(timeUs: Long): Long = C.TIME_UNSET
                }
                val hasAudio = originalVolume > 0f && hasAudioTrack(videoFile)
                if (hasAudio) {
                    val pair = Effects.createExperimentalSpeedChangingEffect(speedProvider)
                    audioEffects += pair.first
                    videoEffects += pair.second
                } else {
                    videoEffects += SpeedChangeEffect(speedProvider)
                }
            }
            val backgroundFile = backgroundPath?.takeIf(String::isNotBlank)?.let(::File)
            val canvasAspect = cropAspect ?: sourceAspect
            val canvasWidth = 720
            val canvasHeight = if (canvasAspect > 0f) {
                ((canvasWidth / canvasAspect).toInt() / 2 * 2).coerceAtLeast(2)
            } else 1280
            if (backgroundFile != null && backgroundFile.isFile && canvasAspect > 0f) {
                // Fit the whole video inside the canvas over the
                // background image/color instead of cropping it.
                videoEffects += Presentation.createForWidthAndHeight(
                    canvasWidth, canvasHeight, Presentation.LAYOUT_SCALE_TO_FIT,
                )
            } else if (cropAspect != null && sourceAspect > 0f && cropAspect > 0f) {
                if (sourceAspect > cropAspect) {
                    val halfWidth = (cropAspect / sourceAspect).coerceIn(0.05f, 1f)
                    videoEffects += Crop(-halfWidth, halfWidth, -1f, 1f)
                } else if (sourceAspect < cropAspect) {
                    val halfHeight = (sourceAspect / cropAspect).coerceIn(0.05f, 1f)
                    videoEffects += Crop(-1f, 1f, -halfHeight, halfHeight)
                }
            }

            if (colorMatrix?.size == 20) {
                val matrix = FloatArray(16) { index ->
                    val col = index / 4
                    val row = index % 4
                    if (col == 3 && row < 3) {
                        colorMatrix[row * 5 + 4].toFloat() / 255f
                    } else {
                        colorMatrix[row * 5 + col].toFloat()
                    }
                }
                videoEffects += RgbMatrix { _, _ -> matrix }
            }

            val overlaySettings = StaticOverlaySettings.Builder()
                .setScale(overlayScale, overlayScale)
                .setOverlayFrameAnchor(0f, 0f)
                .setBackgroundFrameAnchor(overlayX * 2f - 1f, 1f - overlayY * 2f)
                .build()
            if (overlayFile != null && overlayType == "image") {
                val imageOverlay = BitmapOverlay.createStaticBitmapOverlay(
                    applicationContext,
                    Uri.fromFile(overlayFile),
                    overlaySettings,
                )
                videoEffects += OverlayEffect(ImmutableList.of<TextureOverlay>(imageOverlay))
            }

            fun editedItem(
                itemStart: Long,
                itemEnd: Long,
                extraEffects: List<androidx.media3.common.Effect>,
            ): EditedMediaItem {
                val clipping = MediaItem.ClippingConfiguration.Builder()
                    .setStartPositionMs(itemStart)
                    .setEndPositionMs(itemEnd)
                    .build()
                val segmentItem = MediaItem.Builder()
                    .setUri(Uri.fromFile(videoFile))
                    .setClippingConfiguration(clipping)
                    .build()
                return EditedMediaItem.Builder(segmentItem)
                    .setRemoveAudio(originalVolume == 0f)
                    .setEffects(
                        Effects(
                            audioEffects.toList(),
                            videoEffects.toList() + extraEffects,
                        ),
                    )
                    .build()
            }

            // Transitions are rendered as stepped sub-clips over the
            // first 400ms of a clip: fade raises alpha, zoom/slide
            // relaxes scale back to 1. This works with plain Media3
            // effects and keeps audio continuous.
            val sourceEditedItems = segmentRanges.flatMapIndexed { index, segment ->
                val (segmentStart, segmentEnd, transition) = segment
                val durationMs = segmentEnd - segmentStart
                if (index == 0 || transition == "none" || durationMs < 600) {
                    listOf(editedItem(segmentStart, segmentEnd, emptyList()))
                } else {
                    val stepMs = 100L
                    val steps = 4
                    val items = mutableListOf<EditedMediaItem>()
                    for (step in 0 until steps) {
                        val fraction = (step + 1).toFloat() / steps
                        val effect: androidx.media3.common.Effect = when (transition) {
                            "fade" -> AlphaScale(fraction)
                            "zoom" -> ScaleAndRotateTransformation.Builder()
                                .setScale(1.25f - 0.25f * fraction, 1.25f - 0.25f * fraction)
                                .build()
                            else -> ScaleAndRotateTransformation.Builder()
                                .setScale(1.15f - 0.15f * fraction, 1f)
                                .build()
                        }
                        items += editedItem(
                            segmentStart + step * stepMs,
                            segmentStart + (step + 1) * stepMs,
                            listOf(effect),
                        )
                    }
                    items += editedItem(
                        segmentStart + steps * stepMs,
                        segmentEnd,
                        emptyList(),
                    )
                    items
                }
            }
            // A source with no audio track must use a video-only
            // sequence; declaring audio it does not have makes the
            // export fail with a PlatformException at render time.
            val sourceSequence = if (originalVolume == 0f || !hasAudioTrack(videoFile)) {
                EditedMediaItemSequence.withVideoFrom(sourceEditedItems)
            } else {
                EditedMediaItemSequence.withAudioAndVideoFrom(sourceEditedItems)
            }

            val sequences = mutableListOf(sourceSequence)
            if (musicFile != null && musicVolume > 0f) {
                check(musicFile.isFile) { "The selected music file is missing." }
                // Trim audio + delay from the editor main screen: clip
                // the song to the chosen range and start it after a
                // silent gap. The sequence loops, so a short trimmed
                // clip repeats for the rest of the video.
                val musicMediaItem = MediaItem.Builder()
                    .setUri(Uri.fromFile(musicFile))
                    .apply {
                        if (musicTrimStartMs > 0L ||
                            (musicTrimEndMs != null && musicTrimEndMs > musicTrimStartMs)
                        ) {
                            setClippingConfiguration(
                                MediaItem.ClippingConfiguration.Builder()
                                    .setStartPositionMs(musicTrimStartMs)
                                    .apply {
                                        if (musicTrimEndMs != null &&
                                            musicTrimEndMs > musicTrimStartMs
                                        ) {
                                            setEndPositionMs(musicTrimEndMs)
                                        }
                                    }
                                    .build(),
                            )
                        }
                    }
                    .build()
                val musicItem = EditedMediaItem.Builder(musicMediaItem)
                    .setRemoveVideo(true)
                    .setEffects(Effects(volumeEffects(musicVolume), emptyList()))
                    .build()
                val musicSequence = EditedMediaItemSequence.Builder(
                    setOf(C.TRACK_TYPE_AUDIO),
                )
                if (musicDelayMs > 0L) {
                    musicSequence.addGap(musicDelayMs * 1000L)
                }
                sequences += musicSequence
                    .addItem(musicItem)
                    .setIsLooping(true)
                    .build()
            }
            val hasBackground = backgroundFile != null && backgroundFile.isFile
            val hasVideoOverlay = overlayFile != null && overlayType == "video"
            val compositionBuilder = if (hasBackground || hasVideoOverlay) {
                val videoSequences = mutableListOf<EditedMediaItemSequence>()
                if (hasBackground) {
                    val totalMs = segmentRanges.sumOf { it.second - it.first }
                    val backgroundItem = EditedMediaItem.Builder(
                        MediaItem.Builder()
                            .setUri(Uri.fromFile(backgroundFile))
                            .setMimeType(imageMimeType(backgroundFile))
                            .build(),
                    )
                        .setDurationUs((totalMs * 1000 / speed).toLong().coerceAtLeast(1_000_000))
                        .setFrameRate(30)
                        .setEffects(
                            Effects(
                                emptyList(),
                                listOf(
                                    Presentation.createForWidthAndHeight(
                                        canvasWidth, canvasHeight,
                                        Presentation.LAYOUT_SCALE_TO_FIT_WITH_CROP,
                                    ),
                                ),
                            ),
                        )
                        .build()
                    videoSequences += EditedMediaItemSequence.withVideoFrom(
                        listOf(backgroundItem),
                    ).buildUpon().setIsLooping(true).build()
                }
                videoSequences += sourceSequence
                var overlayInputId = -1
                if (hasVideoOverlay) {
                    val overlayItem = EditedMediaItem.Builder(MediaItem.fromUri(Uri.fromFile(overlayFile)))
                        .setRemoveAudio(true).build()
                    overlayInputId = videoSequences.size
                    videoSequences += EditedMediaItemSequence.withVideoFrom(listOf(overlayItem))
                        .buildUpon().setIsLooping(true).build()
                }
                val compositorSettings = object : VideoCompositorSettings {
                    override fun getOutputSize(inputSizes: MutableList<Size>): Size =
                        if (hasBackground) Size(canvasWidth, canvasHeight)
                        else inputSizes.first()

                    override fun getOverlaySettings(
                        inputId: Int,
                        presentationTimeUs: Long,
                    ): OverlaySettings = if (inputId == overlayInputId) {
                        overlaySettings
                    } else {
                        StaticOverlaySettings.Builder().build()
                    }
                }
                Composition.Builder(videoSequences + sequences.drop(1))
                    .setVideoCompositorSettings(compositorSettings)
            } else {
                Composition.Builder(sequences)
            }
            val outputEffects = mutableListOf<androidx.media3.common.Effect>()
            if (stickerPath != null) {
                val bitmap = checkNotNull(BitmapFactory.decodeFile(stickerPath))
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
            val encodedHeight = MediaMetadataRetriever().let { retriever ->
                try {
                    retriever.setDataSource(videoFile.absolutePath)
                    val width = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)
                        ?.toIntOrNull() ?: 0
                    val height = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)
                        ?.toIntOrNull() ?: 0
                    val rotation = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)
                        ?.toIntOrNull() ?: 0
                    val uprightHeight = if (rotation % 180 != 0) width else height
                    if (cropAspect != null && sourceAspect in 0f..cropAspect) {
                        (uprightHeight * sourceAspect / cropAspect).toInt()
                    } else {
                        uprightHeight
                    }
                } finally {
                    retriever.release()
                }
            }
            if (encodedHeight > maxExportHeight) {
                outputEffects += Presentation.createForHeight(maxExportHeight)
            }
            val composition = compositionBuilder.setEffects(Effects(emptyList(), outputEffects)).build()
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
                                "Could not render the video edits.",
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
            result.error("video_edit_failed", "Could not start video editing.", error.message)
        }
    }

    /// Sniffs the real image type from magic bytes; file extensions
    /// lie for gallery/Pixabay downloads (WebP saved as .jpg etc.),
    /// and a wrong declared mime type fails the whole render.
    private fun imageMimeType(file: File): String {
        val header = ByteArray(12)
        val read = try {
            file.inputStream().use { it.read(header) }
        } catch (_: Exception) {
            0
        }
        if (read >= 8 &&
            header[0] == 0x89.toByte() && header[1] == 0x50.toByte() &&
            header[2] == 0x4E.toByte() && header[3] == 0x47.toByte()
        ) return MimeTypes.IMAGE_PNG
        if (read >= 12 &&
            header[0] == 'R'.code.toByte() && header[1] == 'I'.code.toByte() &&
            header[2] == 'F'.code.toByte() && header[3] == 'F'.code.toByte() &&
            header[8] == 'W'.code.toByte() && header[9] == 'E'.code.toByte() &&
            header[10] == 'B'.code.toByte() && header[11] == 'P'.code.toByte()
        ) return MimeTypes.IMAGE_WEBP
        return MimeTypes.IMAGE_JPEG
    }

    private fun hasAudioTrack(file: File): Boolean {
        val retriever = MediaMetadataRetriever()
        try {
            retriever.setDataSource(file.absolutePath)
            return retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_HAS_AUDIO) == "yes"
        } finally {
            retriever.release()
        }
    }

    @OptIn(UnstableApi::class)
    private fun volumeEffects(volume: Float): List<AudioProcessor> {
        if (volume == 1f) return emptyList()
        val processor = ChannelMixingAudioProcessor()
        for (channels in 1..8) {
            val coefficients = FloatArray(channels * channels)
            for (channel in 0 until channels) {
                coefficients[channel * channels + channel] = volume
            }
            processor.putChannelMixingMatrix(ChannelMixingMatrix(channels, channels, coefficients))
        }
        return listOf(processor)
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
            val videoItem = EditedMediaItem.Builder(
                MediaItem.fromUri(Uri.fromFile(videoFile)),
            ).build()
            val musicItem = EditedMediaItem.Builder(
                MediaItem.fromUri(Uri.fromFile(audioFile)),
            ).build()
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
