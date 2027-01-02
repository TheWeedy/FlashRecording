package com.pyynb.edu.recordmytime

// Standalone JVM checks, like BedtimeRulesAndShareCheck. No Android device or network.
fun main() {
    val policy = ShareImportPolicy
    val png = byteArrayOf(-119,80,78,71,13,10,26,10)
    val jpg = byteArrayOf(-1,-40,-1,-32)
    val pdf = "%PDF-1.7\n".toByteArray()
    fun verify(mime: String, name: String, bytes: ByteArray, kind: String, expected: String, ext: String) {
        val actual = policy.detect(mime, name, bytes)
        check(actual == ShareImportPolicy.Detected(kind, expected, ext)) { "$name => $actual" }
    }
    verify("image/png","thumb.png",pdf,"pdf","application/pdf",".pdf")
    verify("image/png","thumb.png","\r\n%PDF-1.7".toByteArray(),"pdf","application/pdf",".pdf")
    verify("application/octet-stream","no-name",pdf,"pdf","application/pdf",".pdf")
    verify("application/pdf; version=1.7","paper.bin",byteArrayOf(),"pdf","application/pdf",".pdf")
    verify("image/png","image.png",jpg,"image","image/jpeg",".jpg")
    verify("image/jpeg","image.jpeg",jpg,"image","image/jpeg",".jpeg")
    verify("application/pdf","paper.pdf",png,"image","image/png",".png")
    verify("*/*","cover.png","RIFFabcdWEBP".toByteArray(),"image","image/webp",".webp")
    verify("text/plain","note.txt","hello".toByteArray(),"text","text/plain",".txt")
    println("Type/MIME/extension: conflicting PDF, JPEG, WebP and PNG, generic MIME and plain text PASS")

    val link = policy.link("文章标题\nhttps://example.org/path?q=7&lang=zh。")
    check(link == ShareImportPolicy.Link("https://example.org/path?q=7&lang=zh", "文章标题"))
    check(policy.link("www.example.org/abc", "Title") == ShareImportPolicy.Link("https://www.example.org/abc", "Title"))
    check(policy.link("https://example.org/wiki/Topic_(test)")?.url == "https://example.org/wiki/Topic_(test)")
    check(policy.link("some plain words") == null)
    check(policy.link("file:///data/any") == null)
    check(policy.preferLink("text/plain", false, false, emptyList()))
    check(policy.preferLink("text/plain", false, true, listOf("image")))
    check(policy.preferLink("image/png", false, false, listOf("image")))
    check(policy.preferLink("image/png", false, true, listOf("image"), "thumbnail.png"))
    check(policy.preferLink("image/png", false, true, listOf("image"), "123456.png", urlOnly = true))
    check(!policy.preferLink("image/jpeg", false, true, listOf("image"), "photo.jpg", urlOnly = true))
    check(!policy.preferLink("image/png", false, true, listOf("image"), "holiday.png"))
    check(!policy.preferLink("text/plain", false, true, listOf("pdf")))
    check(!policy.preferLink("image/*", true, true, listOf("image", "image")))
    println("URL/title, preview vs attachment, real PDF and multi-share routing PASS")

    val calls = mutableListOf<Int>()
    fun extract(count: Int, pages: List<String>): PdfPages {
        calls.clear()
        return PdfPages.collect(count, pages, {}) { index ->
            check(index in 0 until count)
            calls.add(index)
            "OCR $index"
        }
    }
    val one = extract(1, emptyList())
    check(calls == listOf(0) && one.pageSections.single() == "## Page 1\n\nOCR 0")
    val mixed = extract(4, listOf("First", "", "Third", ""))
    check(calls == listOf(1,3) && mixed.plainParts == listOf("First","OCR 1","Third","OCR 3"))
    check(mixed.mode == "mixed" && mixed.pageSections.last().startsWith("## Page 4\n"))
    check(extract(2, listOf("A","B")).mode == "selectable_text" && calls.isEmpty())
    check(extract(62, emptyList()).pageCount == 62 && calls == (0..61).toList())
    val partial = PdfPages.collect(3, listOf(), {}) { if (it == 1) error("bad page") else "text: $it" }
    check(partial.failures.size == 1 && partial.pageSections.last().contains("text: 2"))
    println("Single-page, mixed PDF, selectable-only, 62 pages, per-page error isolation PASS")
}
