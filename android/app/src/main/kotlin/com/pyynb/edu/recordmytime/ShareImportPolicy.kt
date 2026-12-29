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
        val mime = (reportedMime ?: "").lowercase()
        val ext = fileName.substringAfterLast('.', "").lowercase()
        var kind: String? = when {
            mime.startsWith("image/") -> "image"
            mime == "application/pdf" || ext == "pdf" -> "pdf"
            mime.startsWith("video/") -> "video"
            mime.startsWith("text/") || ext in setOf("md", "markdown", "txt", "csv", "json", "xml") -> "text"
            else -> null
        }
        var detectedMime = if (mime.isEmpty() || mime == "*/*" || mime.endsWith("/*") || mime == "application/octet-stream") {
            mimeFromExt(ext) ?: mime
        } else mime

        val magic = sniffMagic(header)
        if (magic != null && (kind == null || kind == "file" || magic.first != kind || detectedMime.startsWith("application/octet-stream"))) {
            kind = magic.first
            detectedMime = magic.second
        }
        val finalKind = kind ?: "file"
        val finalExt = when {
            ext.isNotEmpty() && ext.length <= 10 && (magic == null || extMatchesKind(ext, finalKind)) -> ".$ext"
            detectedMime in mimeExt -> mimeExt[detectedMime]!!
            finalKind == "image" -> ".jpg"
            finalKind == "pdf" -> ".pdf"
            finalKind == "text" -> ".txt"
            else -> ""
        }
        return Detected(finalKind, detectedMime, finalExt)
    }

    private fun extMatchesKind(ext: String, kind: String): Boolean = when (kind) {
        "image" -> ext in setOf("jpg", "jpeg", "png", "webp", "gif", "bmp", "heic", "heif", "avif")
        "pdf" -> ext == "pdf"
        else -> true
    }

    private fun mimeFromExt(ext: String): String? = when (ext) {
        "jpg", "jpeg" -> "image/jpeg"
        "png" -> "image/png"
        "webp" -> "image/webp"
        "gif" -> "image/gif"
        "heic" -> "image/heic"
        "pdf" -> "application/pdf"
        "txt" -> "text/plain"
        "md" -> "text/markdown"
        else -> null
    }

    private fun extensionForMime(mime: String) = mimeExt[mime.lowercase()] ?: ""

    private fun sniffMagic(h: ByteArray): Pair<String, String>? {
        if (h.size >= 4 && h[0] == 0x25.toByte() && h[1] == 0x50.toByte() && h[2] == 0x44.toByte() && h[3] == 0x46.toByte()) {
            return "pdf" to "application/pdf"
        }
        if (h.size >= 3 && h[0] == 0xFF.toByte() && h[1] == 0xD8.toByte() && h[2] == 0xFF.toByte()) {
            return "image" to "image/jpeg"
        }
        if (h.size >= 8 && h[0] == 0x89.toByte() && h[1] == 0x50.toByte() && h[2] == 0x4E.toByte() && h[3] == 0x47.toByte()) {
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
