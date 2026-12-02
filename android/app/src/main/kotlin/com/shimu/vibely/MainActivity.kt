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
import androidx.media3.common.util.UnstableApi
import androidx.media3.transformer.Composition
import androidx.media3.transformer.EditedMediaItem
import androidx.media3.transformer.EditedMediaItemSequence
import androidx.media3.transformer.ExportException
import androidx.media3.transformer.ExportResult
import androidx.media3.transformer.Transformer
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
            if (call.method != "addAudioTrackToVideo") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            addAudioTrackToVideo(call, result)
        }
    }

    @OptIn(UnstableApi::class)
    private fun addAudioTrackToVideo(
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        if (pendingAudioEditResult != null) {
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
        super.onDestroy()
    }

    @Deprecated("Deprecated by Android, retained for the document picker callback")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != PICK_VIDEO_REQUEST) return

        val result = pendingVideoPickerResult ?: return
        pendingVideoPickerResult = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            result.success(null)
            return
        }

        Thread { copyPickedVideo(uri, result) }.start()
    }

    private fun copyPickedVideo(uri: Uri, result: MethodChannel.Result) {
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
            } ?: "video.mp4"

            val safeName = displayName.replace(Regex("[^A-Za-z0-9._-]"), "_")
            val target = File(cacheDir, "picked_${UUID.randomUUID()}_$safeName")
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
        const val VIDEO_PICKER_CHANNEL = "linkup/device_video_picker"
        const val VIDEO_AUDIO_EDITOR_CHANNEL = "linkup/video_audio_editor"
    }
}
