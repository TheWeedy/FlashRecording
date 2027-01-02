package com.pyynb.edu.recordmytime

import java.io.File

/** Path and reference policy for ShareActivity's pre-transaction copies. */
object ShareImportCleanup {
    enum class ReferenceState { REFERENCED, UNREFERENCED, UNKNOWN }

    fun storedPath(filesDir: File, path: String): String {
        if (path.isBlank()) return ""
        return try {
            val base = filesDir.canonicalFile
            val target = File(path).canonicalFile
            val relative = target.relativeTo(base)
            if (relative.path.isEmpty() || relative.path.startsWith("..")) {
                path.replace('\\', '/')
            } else {
                relative.path.replace(File.separatorChar, '/')
            }
        } catch (_: Exception) {
            path.replace('\\', '/')
        }
    }

    fun isOwnedKnowledgeFile(filesDir: File, path: String): Boolean {
        if (path.isBlank()) return false
        return try {
            val base = filesDir.canonicalFile
            val knowledge = File(base, "knowledge")
            val root = knowledge.canonicalFile
            if (root != knowledge || root == base) return false
            val file = File(path)
            if (!file.isAbsolute) return false
            val target = file.canonicalFile
            target != root && target.path.startsWith(root.path + File.separator)
        } catch (_: Exception) {
            false
        }
    }

    /** Matches current stored paths, absolute paths and legacy container paths. */
    fun referencesPath(value: String, targetStored: String): Boolean {
        val target = _managedKey(targetStored)
        return target.isNotEmpty() && _managedKey(value) == target
    }

    private fun _managedKey(value: String): String {
        val normalized = value.trim().replace('\\', '/')
        val marker = "/knowledge/"
        val index = normalized.lastIndexOf(marker)
        return if (index >= 0) "knowledge/" + normalized.substring(index + marker.length) else normalized
    }

    /**
     * @return paths that were preserved because reference state was unknown or
     * deletion failed. Unknown state is never treated as unreferenced.
     */
    fun cleanupOwnedFiles(
        filesDir: File,
        paths: Collection<String>,
        referenceState: (absolutePath: String, storedPath: String) -> ReferenceState,
        onDeleteError: (File, Exception) -> Unit = { _, _ -> },
    ): List<String> {
        val remaining = mutableListOf<String>()
        for (path in paths.filter { it.isNotBlank() }.distinct()) {
            if (!isOwnedKnowledgeFile(filesDir, path)) continue
            val stored = storedPath(filesDir, path)
            val state = try {
                referenceState(path, stored)
            } catch (_: Exception) {
                ReferenceState.UNKNOWN
            }
            if (state == ReferenceState.REFERENCED) continue
            if (state == ReferenceState.UNKNOWN) {
                remaining.add(path)
                continue
            }
            val file = File(path)
            if (!file.exists()) continue
            try {
                if (!file.delete()) remaining.add(path)
            } catch (error: Exception) {
                onDeleteError(file, error)
                remaining.add(path)
            }
        }
        return remaining
    }
}
