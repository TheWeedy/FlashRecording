package com.pyynb.edu.recordmytime

/** Native renderer indices are zero-based. Only Markdown headings are one-based. */
internal data class PdfPages(
    val pageSections: List<String>,
    val plainParts: List<String>,
    val failures: List<String>,
    val mode: String,
) {
    val pageCount get() = pageSections.size
    val hasText get() = plainParts.isNotEmpty()

    companion object {
        fun collect(
            count: Int,
            selectable: List<String>,
            checkCancelled: () -> Unit,
            recognizePage: (Int) -> String,
        ): PdfPages {
            require(count > 0)
            val sections = mutableListOf<String>()
            val parts = mutableListOf<String>()
            val failures = mutableListOf<String>()
            var textPages = 0
            for (index in 0 until count) {
                checkCancelled()
                val number = index + 1
                val layer = selectable.getOrNull(index).orEmpty().trim()
                val body = if (layer.isNotEmpty()) {
                    textPages++
                    parts.add(layer)
                    layer
                } else try {
                    val text = recognizePage(index).trim()
                    if (text.isNotEmpty()) parts.add(text)
                    text.ifEmpty { "No text was recognized on this page." }
                } catch (e: Exception) {
                    failures.add("page $number: ${e.javaClass.simpleName}")
                    "Text recognition failed on this page."
                }
                sections.add("## Page $number\n\n$body")
            }
            val mode = when (textPages) {
                count -> "selectable_text"
                0 -> "page_image_ocr"
                else -> "mixed"
            }
            return PdfPages(sections, parts, failures, mode)
        }
    }
}
