package com.pyynb.edu.recordmytime

object ShareImportPolicy {
    data class Detected(val kind: String, val mime: String, val extension: String)

    private val mimeExt = mapOf(
        "image/jpeg" to ".jpg",
        "image/jpg" to ".jpg",
        "image/png" to ".png",
        "image/webp" to ".webp",
        "image/heic" to ".heic",
        "image/heif" to ".heif",
        "image/gif" to ".gif",
        "image/bmp" to ".bmp",
        "image/avif" to ".avif",
        "application/pdf" to ".pdf",
        "text/plain" to ".txt",
        "text/markdown" to ".md",
    )

    fun cleanName(raw: String?, fallbackMime: String): String {
        val base = (raw ?: "").substringAfterLast('/').substringAfterLast('\\').trim()
            .replace(Regex("[\\\\/:*?\"<>|#\\[\\]^]"), "_")
            .take(180)
        if (base.isNotEmpty() && base != "." && base != "..") return base
        return "shared${extensionForMime(fallbackMime)}"
    }

    fun detect(reportedMime: String?, fileName: String, header: ByteArray): Detected {
        val mime = reportedMime.orEmpty().substringBefore(';').trim().lowercase()
        val ext = fileName.substringAfterLast('.', "").lowercase()
        val magic = sniffMagic(header)
        // Even the image subtype can be incorrect (e.g. JPEG sent as image/png).
        if (magic != null) {
            val suffix = if (mimeFromExt(ext) == magic.second) ".$ext" else extensionForMime(magic.second)
            return Detected(magic.first, magic.second, suffix)
        }
        val detected = when {
            mime == "application/pdf" || ext == "pdf" -> "application/pdf"
            mime.isEmpty() || mime.endsWith("/*") || mime == "application/octet-stream" ->
                mimeFromExt(ext) ?: mime
            else -> mime
        }
        val kind = when {
            detected == "application/pdf" -> "pdf"
            detected.startsWith("image/") -> "image"
            detected.startsWith("video/") -> "video"
            detected.startsWith("text/") || ext in setOf("md", "markdown", "txt", "csv", "json", "xml") -> "text"
            else -> "file"
        }
        val suffix = when {
            kind == "pdf" -> ".pdf"
            ext.isNotEmpty() && ext.length <= 10 -> ".$ext"
            else -> extensionForMime(detected)
        }
        return Detected(kind, detected, suffix)
    }

    data class Link(val url: String, val title: String)

    private val webUrl = Regex("""(?:https?://|www\.)[^\s<>"，。！？、]+""", RegexOption.IGNORE_CASE)

    fun link(text: String, subject: String? = null): Link? {
        for (match in webUrl.findAll(text)) {
            val token = match.value.trimEnd { it in ".,!?;；]}>》」』" }
            val clean = if (token.endsWith(')') && token.count { it == ')' } > token.count { it == '(' })
                token.dropLast(1) else token
            val url = if (clean.startsWith("www.", true)) "https://$clean" else clean
            val uri = runCatching { java.net.URI(url) }.getOrNull() ?: continue
            val host = uri.host ?: continue
            if (host.isBlank() || uri.userInfo != null) continue
            val title = subject?.trim().orEmpty().ifBlank {
                val before = text.substring(0, match.range.first).trim()
                val after = text.substring(match.range.last + 1).trimStart { it in "，。！？；、》」』" || it.isWhitespace() }
                "$before $after".replace(Regex("""\s+"""), " ").trim()
            }.ifBlank { host }
            return Link(url, title.take(180))
        }
        return null
    }

    // Android browsers can attach a PNG thumbnail in ClipData to a text share.
    // An explicit image stream with a caption, or a multi-file share, is not a preview.
    fun preferLink(
        mime: String?, multiple: Boolean, explicitStream: Boolean, kinds: List<String>,
        fileName: String? = null, subject: String? = null, urlOnly: Boolean = false,
    ): Boolean {
        if (kinds.isEmpty()) return true
        if (multiple || kinds.singleOrNull() != "image") return false
        val thumbnail = fileName.orEmpty().lowercase().substringBeforeLast('.') in
            setOf("preview", "thumbnail", "thumb", "webpage")
        val png = fileName.orEmpty().endsWith(".png", ignoreCase = true)
        return !explicitStream || mime.orEmpty().startsWith("text/", true) ||
            thumbnail || (png && (urlOnly || !subject.isNullOrBlank()))
    }

    private fun mimeFromExt(ext: String): String? = when (ext) {
        "jpg", "jpeg" -> "image/jpeg"
        "png" -> "image/png"
        "webp" -> "image/webp"
        "gif" -> "image/gif"
        "heic" -> "image/heic"
        "heif" -> "image/heif"
        "avif" -> "image/avif"
        "bmp" -> "image/bmp"
        "pdf" -> "application/pdf"
        "txt" -> "text/plain"
        "md" -> "text/markdown"
        else -> null
    }

    private fun extensionForMime(mime: String) = mimeExt[mime.lowercase()] ?: ""

    private fun sniffMagic(h: ByteArray): Pair<String, String>? {
        val prefix = String(h, Charsets.ISO_8859_1).trimStart { it <= ' ' }
        if (prefix.startsWith("%PDF-")) return "pdf" to "application/pdf"
        if (h.size >= 3 && h[0] == 0xFF.toByte() && h[1] == 0xD8.toByte() && h[2] == 0xFF.toByte()) {
            return "image" to "image/jpeg"
        }
        if (h.size >= 8 && h.copyOfRange(0, 8).contentEquals(byteArrayOf(-119, 80, 78, 71, 13, 10, 26, 10))) {
            return "image" to "image/png"
        }
        if (h.size >= 12 && String(h, 0, 4) == "RIFF" && String(h, 8, 4) == "WEBP") {
            return "image" to "image/webp"
        }
        if (h.size >= 4 && String(h, 0, 4) in listOf("GIF8")) return "image" to "image/gif"
        if (h.size >= 12 && String(h, 4, 4) == "ftyp") {
            val brand = String(h, 8, 4)
            if (brand.startsWith("heic") || brand.startsWith("heix") || brand.startsWith("mif1")) {
                return "image" to "image/heic"
            }
            if (brand.startsWith("avif")) return "image" to "image/avif"
        }
        return null
    }

    fun titleFromText(text: String): String {
        val first = text.lineSequence().map { it.trim() }.firstOrNull { it.isNotEmpty() }.orEmpty()
        return if (first.length <= 60) first.ifEmpty { "Shared text" } else first.take(60)
    }

    fun isoFromEpoch(epochMs: Long, offsetSeconds: Long? = null): String {
        val zone = offsetSeconds?.let { java.time.ZoneOffset.ofTotalSeconds(it.toInt()) } ?: java.time.ZoneId.systemDefault()
        return java.time.Instant.ofEpochMilli(epochMs).atZone(zone)
            .format(java.time.format.DateTimeFormatter.ofPattern("yyyy-MM-dd'T'HH:mm:ss.SSS"))
    }
}
