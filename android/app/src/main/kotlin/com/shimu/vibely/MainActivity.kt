package com.shimu.vibely

import android.app.Activity
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Intent
import android.database.Cursor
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
import androidx.media3.effect.StaticOverlaySettings
import androidx.media3.effect.TextureOverlay
import androidx.media3.transformer.Composition
import androidx.media3.transformer.EditedMediaItem
import androidx.media3.transformer.EditedMediaItemSequence
import androidx.media3.transformer.Effects
import androidx.media3.transformer.ExportException
import androidx.media3.transformer.ExportResult
import androidx.media3.transformer.Transformer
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

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            VIDEO_PICKER_CHANNEL,
        ).setMethodCallHandler { call, result ->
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

        val outputFile = File(cacheDir, "edited_${UUID.randomUUID()}.mp4")
        pendingVideoEditResult = result
        try {
            val clipping = MediaItem.ClippingConfiguration.Builder()
                .setStartPositionMs(startMs)
                .setEndPositionMs(endMs)
                .build()
            val sourceItem = MediaItem.Builder()
                .setUri(Uri.fromFile(videoFile))
                .setClippingConfiguration(clipping)
                .build()

            val videoEffects = mutableListOf<androidx.media3.common.Effect>()
            if (cropAspect != null && sourceAspect > 0f && cropAspect > 0f) {
                if (sourceAspect > cropAspect) {
                    val halfWidth = (cropAspect / sourceAspect).coerceIn(0.05f, 1f)
                    videoEffects += Crop(-halfWidth, halfWidth, -1f, 1f)
                } else if (sourceAspect < cropAspect) {
                    val halfHeight = (sourceAspect / cropAspect).coerceIn(0.05f, 1f)
                    videoEffects += Crop(-1f, 1f, -halfHeight, halfHeight)
                }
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

            val sourceEditedItem = EditedMediaItem.Builder(sourceItem)
                .setEffects(Effects(emptyList(), videoEffects))
                .build()
            val sourceSequence = EditedMediaItemSequence.withAudioAndVideoFrom(
                listOf(sourceEditedItem),
            )

            val composition = if (overlayFile != null && overlayType == "video") {
                val overlayItem = EditedMediaItem.Builder(
                    MediaItem.Builder()
                        .setUri(Uri.fromFile(overlayFile))
                        .setClippingConfiguration(
                            MediaItem.ClippingConfiguration.Builder()
                                .setStartPositionMs(0)
                                .setEndPositionMs(endMs - startMs)
                                .build(),
                        )
                        .build(),
                ).setRemoveAudio(true).build()
                val overlaySequence = EditedMediaItemSequence.withVideoFrom(
                    listOf(overlayItem),
                ).buildUpon().setIsLooping(true).build()
                val compositorSettings = object : VideoCompositorSettings {
                    override fun getOutputSize(inputSizes: MutableList<Size>): Size =
                        inputSizes.first()

                    override fun getOverlaySettings(
                        inputId: Int,
                        presentationTimeUs: Long,
                    ): OverlaySettings = if (inputId == 0) {
                        StaticOverlaySettings.Builder().build()
                    } else {
                        StaticOverlaySettings.Builder()
                            .setScale(overlayScale, overlayScale)
                            .setOverlayFrameAnchor(0f, 0f)
                            .setBackgroundFrameAnchor(
                                overlayX * 2f - 1f,
                                1f - overlayY * 2f,
                            )
                            .build()
                    }
                }
                Composition.Builder(sourceSequence, overlaySequence)
                    .setVideoCompositorSettings(compositorSettings)
                    .build()
            } else {
                Composition.Builder(sourceSequence).build()
            }

            activeTransformer = Transformer.Builder(this)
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
                                exportException.message,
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
        const val VIDEO_PICKER_CHANNEL = "linkup/device_video_picker"
        const val VIDEO_AUDIO_EDITOR_CHANNEL = "linkup/video_audio_editor"
    }
}
