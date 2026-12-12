package com.kalpkrut.beats

import android.content.ContentUris
import android.content.ContentValues
import android.content.Intent
import android.media.AudioManager
import android.media.MediaScannerConnection
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import java.io.File
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * Hosts the Flutter UI and bridges the device's MediaStore audio library to
 * Dart for the Local Music provider.
 *
 * Extends [AudioServiceActivity] so the background audio service shares the
 * same Flutter engine and can drive playback + media notifications.
 *
 * [singleTask] + [onNewIntent] keeps AdMob / deep-link returns in one task
 * (avoids a blank second "Kalpkrut Beats" window in Recents).
 */
class MainActivity : AudioServiceActivity() {

    private companion object {
        const val CHANNEL = "com.kalpkrut.beats/media"
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "queryAudio" -> {
                        try {
                            result.success(queryAudio())
                        } catch (e: SecurityException) {
                            result.error("PERMISSION", e.message, null)
                        } catch (e: Exception) {
                            result.error("QUERY_FAILED", e.message, null)
                        }
                    }
                    "saveAudioToMusic" -> {
                        val src = call.argument<String>("sourcePath")
                        val name = call.argument<String>("displayName")
                        val mime = call.argument<String>("mimeType") ?: "audio/mpeg"
                        val title = call.argument<String>("title")
                        val artist = call.argument<String>("artist")
                        if (src == null || name == null) {
                            result.error("ARGS", "sourcePath/displayName required", null)
                        } else {
                            Thread {
                                try {
                                    val path = saveAudioToMusic(src, name, mime, title, artist)
                                    runOnUiThread { result.success(path) }
                                } catch (e: Exception) {
                                    runOnUiThread { result.error("SAVE_FAILED", e.message, null) }
                                }
                            }.start()
                        }
                    }
                    "audioMode" -> {
                        try {
                            val am = getSystemService(AUDIO_SERVICE) as AudioManager
                            result.success(am.mode)
                        } catch (e: Exception) {
                            result.success(0)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    /**
     * Copies a downloaded file into the public Music/Kalpkrut Beats folder via
     * MediaStore so it shows up in the Files app and every music player.
     * Returns the absolute path of the saved file.
     */
    private fun saveAudioToMusic(
        sourcePath: String,
        displayName: String,
        mimeType: String,
        title: String?,
        artist: String?,
    ): String? {
        val src = File(sourcePath)
        if (!src.exists()) return null
        val folder = "Kalpkrut Beats"

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val values = ContentValues().apply {
                put(MediaStore.Audio.Media.DISPLAY_NAME, displayName)
                put(MediaStore.Audio.Media.MIME_TYPE, mimeType)
                put(MediaStore.Audio.Media.RELATIVE_PATH, "${Environment.DIRECTORY_MUSIC}/$folder")
                put(MediaStore.Audio.Media.IS_MUSIC, 1)
                put(MediaStore.Audio.Media.IS_PENDING, 1)
                if (!title.isNullOrBlank()) put(MediaStore.Audio.Media.TITLE, title)
                if (!artist.isNullOrBlank()) put(MediaStore.Audio.Media.ARTIST, artist)
            }
            val collection = MediaStore.Audio.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
            val uri = contentResolver.insert(collection, values) ?: return null
            try {
                contentResolver.openOutputStream(uri)?.use { out ->
                    src.inputStream().use { it.copyTo(out) }
                } ?: run {
                    contentResolver.delete(uri, null, null)
                    return null
                }
                val done = ContentValues().apply { put(MediaStore.Audio.Media.IS_PENDING, 0) }
                contentResolver.update(uri, done, null, null)
            } catch (e: Exception) {
                contentResolver.delete(uri, null, null)
                throw e
            }
            contentResolver.query(
                uri, arrayOf(MediaStore.Audio.Media.DATA), null, null, null
            )?.use { c ->
                if (c.moveToFirst()) {
                    val p = c.getString(0)
                    if (!p.isNullOrBlank()) return p
                }
            }
            return "/storage/emulated/0/${Environment.DIRECTORY_MUSIC}/$folder/$displayName"
        }

        // Android 9 and below: plain file copy + media scan.
        val dir = File(
            Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_MUSIC),
            folder
        )
        if (!dir.exists()) dir.mkdirs()
        var dest = File(dir, displayName)
        var n = 1
        while (dest.exists()) {
            val dot = displayName.lastIndexOf('.')
            val base = if (dot > 0) displayName.substring(0, dot) else displayName
            val ext = if (dot > 0) displayName.substring(dot) else ""
            dest = File(dir, "$base ($n)$ext")
            n++
        }
        src.inputStream().use { input ->
            dest.outputStream().use { input.copyTo(it) }
        }
        MediaScannerConnection.scanFile(
            this, arrayOf(dest.absolutePath), arrayOf(mimeType), null
        )
        return dest.absolutePath
    }

    /** Reads the user's own audio files from MediaStore. Nothing is uploaded. */
    private fun queryAudio(): List<Map<String, Any?>> {
        val out = ArrayList<Map<String, Any?>>()
        val collection = MediaStore.Audio.Media.EXTERNAL_CONTENT_URI
        val projection = arrayOf(
            MediaStore.Audio.Media._ID,
            MediaStore.Audio.Media.TITLE,
            MediaStore.Audio.Media.ARTIST,
            MediaStore.Audio.Media.ALBUM,
            MediaStore.Audio.Media.ALBUM_ID,
            MediaStore.Audio.Media.DURATION,
            MediaStore.Audio.Media.IS_MUSIC,
            MediaStore.Audio.Media.DATA,
        )
        val selection = "${MediaStore.Audio.Media.IS_MUSIC} != 0"
        val sortOrder = "${MediaStore.Audio.Media.TITLE} ASC"

        contentResolver.query(collection, projection, selection, null, sortOrder)?.use { cursor ->
            val idCol = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media._ID)
            val titleCol = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.TITLE)
            val artistCol = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.ARTIST)
            val albumCol = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.ALBUM)
            val albumIdCol = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.ALBUM_ID)
            val durCol = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.DURATION)
            val dataCol = cursor.getColumnIndex(MediaStore.Audio.Media.DATA)

            while (cursor.moveToNext()) {
                val id = cursor.getLong(idCol)
                val contentUri = ContentUris.withAppendedId(collection, id)
                val albumId = cursor.getLong(albumIdCol)
                val artUri = ContentUris.withAppendedId(
                    android.net.Uri.parse("content://media/external/audio/albumart"),
                    albumId
                )
                val map = HashMap<String, Any?>()
                map["id"] = id.toString()
                map["title"] = cursor.getString(titleCol)
                map["artist"] = cursor.getString(artistCol)
                map["album"] = cursor.getString(albumCol)
                map["albumId"] = albumId.toString()
                map["duration"] = cursor.getLong(durCol)
                map["uri"] = contentUri.toString()
                map["albumArtUri"] = artUri.toString()
                if (dataCol >= 0) {
                    map["path"] = cursor.getString(dataCol)
                }
                out.add(map)
            }
        }
        return out
    }
}
