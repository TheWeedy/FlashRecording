package com.pyynb.edu.recordmytime

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.provider.OpenableColumns
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts.PickMultipleVisualMedia
import androidx.activity.result.contract.ActivityResultContracts.PickVisualMedia
import io.flutter.plugin.common.MethodChannel
import java.io.File
import kotlin.concurrent.thread

/** The AndroidX contract falls back to the system document picker on older devices. */
class NotePhotos(private val host: Activity) {
    companion object {
        const val REQUEST = 0x524d
        private const val LIMIT = 8 * 1024 * 1024
        private const val COUNT = 20
    }
    private val picker = PickMultipleVisualMedia(COUNT)
    private var pending: MethodChannel.Result? = null

    fun pick(reply: MethodChannel.Result) {
        if (pending != null) return reply.error("busy", "正在选择图片", null)
        pending = reply
        try {
            val request = PickVisualMediaRequest.Builder()
                .setMediaType(PickVisualMedia.ImageOnly).build()
            host.startActivityForResult(picker.createIntent(host, request), REQUEST)
        } catch (e: Exception) {
            pending = null
            reply.error("picker", e.message, null)
        }
    }

    fun complete(code: Int, data: Intent?) {
        val reply = pending ?: return
        pending = null
        val uris = picker.parseResult(code, data)
        if (uris.isEmpty()) return reply.success(emptyList<String>())
        if (uris.size > COUNT) return reply.error("limit", "一次最多选择 20 张图片", null)
        thread(name = "note-photos") {
            val temporary = mutableListOf<File>()
            val result = runCatching { uris.map { copy(it, temporary) } }
            host.runOnUiThread {
                if (host.isDestroyed || result.isFailure) temporary.forEach { it.delete() }
                if (!host.isDestroyed) result.fold(
                    { reply.success(it) }, { reply.error("read", it.message, null) }
                )
            }
        }
    }

    private fun copy(uri: Uri, temporary: MutableList<File>): Map<String, Any> {
        require(uri.scheme == "content")
        val resolver = host.contentResolver
        val name = resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
            ?.use { if (it.moveToFirst()) it.getString(0) else null } ?: "图片"
        // Never use provider-supplied names as file paths.
        val file = File.createTempFile("note-photo-", ".tmp", host.cacheDir)
        temporary.add(file)
        var size = 0
        requireNotNull(resolver.openInputStream(uri)).use { input ->
            file.outputStream().use { output ->
                val buffer = ByteArray(65536)
                while (true) {
                    val n = input.read(buffer)
                    if (n < 0) break
                    size += n
                    if (size > LIMIT) break
                    output.write(buffer, 0, n)
                }
            }
        }
        require(size > 0) { "图片为空" }
        return mapOf("path" to file.absolutePath, "name" to name, "size" to size)
    }
}
