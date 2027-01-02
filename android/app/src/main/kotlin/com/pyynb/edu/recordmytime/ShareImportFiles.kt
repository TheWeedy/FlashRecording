package com.pyynb.edu.recordmytime

import java.io.File
import java.io.IOException

/** Atomic placement for newly copied share payloads; never replaces an existing file. */
object ShareImportFiles {
    fun placeNewFile(initialFile: File, target: File) {
        // createNewFile is atomic O_EXCL: an existing target is never replaced.
        if (!target.createNewFile()) throw IOException("Target already exists")
        // Same-directory rename atomically replaces our empty reservation with
        // the already-complete temp file; a crash cannot leave partial payload.
        if (!initialFile.renameTo(target)) {
            target.delete()
            throw IOException("Could not place target")
        }
    }
}
