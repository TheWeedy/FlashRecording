package com.pyynb.edu.recordmytime

import java.io.File
import java.io.IOException
import java.nio.file.Files

// Standalone JVM checks; temporary directories only, no Android device or network.
fun main() {
    val root = Files.createTempDirectory("share-cleanup-check").toFile()
    try {
        val knowledge = File(root, "knowledge/files").apply { mkdirs() }
        val owned = File(knowledge, "owned.bin").apply { writeText("owned") }
        val referenced = File(knowledge, "shared.bin").apply { writeText("shared") }
        val unknown = File(knowledge, "unknown.bin").apply { writeText("unknown") }
        val outside = File(root, "outside.txt").apply { writeText("keep") }
        val outsideLink = File(knowledge, "link.txt")
        Files.createSymbolicLink(outsideLink.toPath(), outside.toPath())
        val errorFile = File(knowledge, "error.bin").apply { writeText("error") }
        val remaining = ShareImportCleanup.cleanupOwnedFiles(
            filesDir = root,
            paths = listOf(owned.path, referenced.path, unknown.path, outside.path, errorFile.path, outsideLink.path),
            referenceState = { absolute, _ ->
                when (absolute) {
                    referenced.path -> ShareImportCleanup.ReferenceState.REFERENCED
                    unknown.path -> ShareImportCleanup.ReferenceState.UNKNOWN
                    errorFile.path -> throw IllegalStateException("reference lookup failed")
                    else -> ShareImportCleanup.ReferenceState.UNREFERENCED
                }
            },
        )
        check(!owned.exists()) { "owned unreferenced file should be deleted" }
        check(referenced.exists()) { "referenced file must be preserved" }
        check(unknown.exists()) { "unknown reference state must preserve file" }
        check(outside.exists()) { "file outside knowledge must be preserved" }
        check(errorFile.exists()) { "reference lookup failure must preserve file" }
        check(remaining.contains(unknown.path)) { "unknown state should be reported remaining" }
        check(remaining.contains(errorFile.path)) { "failed lookup should be reported remaining" }
        check(outside.exists()) { "symlink target outside knowledge must be preserved" }
        check(outsideLink.exists()) { "symlink entry itself must be preserved" }
        check(!ShareImportCleanup.isOwnedKnowledgeFile(root, outsideLink.path)) {
            "symlink escaping knowledge must not be owned"
        }
        check(ShareImportCleanup.storedPath(root, File(knowledge, "kept.bin").apply { writeText("k") }.path) == "knowledge/files/kept.bin")
        check(ShareImportCleanup.referencesPath("/legacy/container/knowledge/files/shared.bin", "knowledge/files/shared.bin"))
        check(ShareImportCleanup.referencesPath("knowledge/files/shared.bin", "knowledge/files/shared.bin"))
        check(!ShareImportCleanup.referencesPath("knowledge/files/other.bin", "knowledge/files/shared.bin"))
        check(!ShareImportCleanup.isOwnedKnowledgeFile(root, outside.path))

        val oldTarget = File(knowledge, "existing.bin").apply { writeText("old") }
        val incoming = File(knowledge, "incoming.bin").apply { writeText("new") }
        val rejected = try {
            ShareImportFiles.placeNewFile(incoming, oldTarget)
            false
        } catch (_: IOException) {
            true
        }
        check(rejected) { "placeNewFile must reject an existing target" }
        check(oldTarget.readText() == "old") { "existing target must not be overwritten or deleted" }
        check(incoming.exists()) { "failed placement must leave cleanup to caller" }

        val fresh = File(knowledge, "fresh.bin")
        ShareImportFiles.placeNewFile(incoming, fresh)
        check(fresh.readText() == "new" && !incoming.exists()) { "new target should receive copied payload" }

        val linkedRoot = Files.createTempDirectory("share-root-link").toFile()
        try {
            val other = File(linkedRoot, "other").apply { mkdirs() }
            val nested = File(other, "owned.bin").apply { writeText("x") }
            val rootLink = File(linkedRoot, "knowledge")
            Files.createSymbolicLink(rootLink.toPath(), other.toPath())
            check(!ShareImportCleanup.isOwnedKnowledgeFile(linkedRoot, nested.path)) {
                "knowledge symlink to another filesDir child must not be owned"
            }
        } finally {
            linkedRoot.deleteRecursively()
        }
        println("ShareImportCleanup ownership/reference/failure checks PASS")
    } finally {
        root.deleteRecursively()
    }
}
