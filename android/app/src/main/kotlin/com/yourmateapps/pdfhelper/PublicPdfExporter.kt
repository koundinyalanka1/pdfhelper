package com.yourmateapps.pdfhelper

import android.Manifest
import android.content.ContentValues
import android.content.Context
import android.content.ContentUris
import android.content.pm.PackageManager
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.ParcelFileDescriptor
import android.provider.MediaStore
import java.io.File
import java.io.FileOutputStream
import java.io.IOException

/** Writes durable user documents, never app-specific external storage. */
internal class PublicPdfExporter(private val context: Context) {
    /** Mutate our MediaStore row even when broad storage access is disabled. */
    fun delete(uriString: String?, publicPath: String): Boolean {
        val uri = resolveOwnedUri(uriString, publicPath)
        if (uri != null) {
            val deleted = context.contentResolver.delete(uri, null, null)
            // A stable row URI that has already gone is safe to retry. Never
            // fall back to its old path, which another document may now use.
            if (deleted !in 0..1) {
                throw IOException("The public PDF could not be deleted")
            }
            forgetRow(uri)
            return true
        }
        val file = File(publicPath)
        requireFilesystemAccess()
        if (file.exists() && !file.delete()) throw IOException("The public PDF could not be deleted")
        MediaScannerConnection.scanFile(context, arrayOf(publicPath), null, null)
        return true
    }

    fun rename(uriString: String?, publicPath: String, displayName: String): Map<String, String> {
        require(displayName.isNotBlank() && displayName != "." && displayName != ".." &&
            !displayName.contains('/') && !displayName.contains('\\')) { "Invalid file name" }
        val uri = resolveOwnedUri(uriString, publicPath)
        if (uri != null) {
            val values = ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, displayName)
            }
            if (context.contentResolver.update(uri, values, null, null) != 1) {
                throw IOException("The public PDF could not be renamed")
            }
            return metadata(uri)
        }
        requireFilesystemAccess()
        val file = File(publicPath)
        require(file.isFile) { "The public PDF is missing" }
        val target = File(file.parentFile, displayName)
        if (target != file) {
            require(!target.exists()) { "A file with that name already exists" }
            if (!file.renameTo(target)) throw IOException("The public PDF could not be renamed")
            MediaScannerConnection.scanFile(context, arrayOf(file.path, target.path), null, null)
        }
        return mapOf("uri" to target.toURI().toString(), "name" to target.name, "publicPath" to target.path)
    }

    /** Replace the content of a public copy this app saved earlier, so that
     * saving an edited document again updates its copy instead of adding
     * "name (2)", "name (3)" and so on.
     *
     * The old copy is never truncated and rewritten: the new content is
     * written in full beside it first, and only then takes its place, so
     * a full disk or a killed app leaves the old copy as it was. */
    fun update(uriString: String?, publicPath: String, sourcePath: String): Map<String, String> {
        val source = File(sourcePath)
        require(source.isFile) { "The document to save is missing" }
        val uri = resolveOwnedUri(uriString, publicPath)
        if (uri != null) return replaceRow(uriString?.let(Uri::parse), uri, source)
        requireFilesystemAccess()
        val file = File(publicPath)
        require(file.isFile) { "The saved copy is missing" }
        val expected = exportSize(source, file.name)
        // Write beside it, then swap, so a failure never leaves half a file.
        val staging = File(file.parentFile, ".${file.name}.saving")
        try {
            FileOutputStream(staging).use { copyInFull(source, it, expected) }
            if (!staging.renameTo(file)) throw IOException("The saved copy could not be replaced")
        } finally {
            staging.delete()
        }
        MediaScannerConnection.scanFile(context, arrayOf(file.path), null, null)
        return mapOf("uri" to file.toURI().toString(), "name" to file.name, "publicPath" to file.path)
    }

    /** Replace the MediaStore row [old] with a new row holding [source].
     *
     * The new row is created hidden (IS_PENDING), written and checked. The
     * old copy then steps aside under a "(previous version)" name, the new
     * row is published under the old name and in the old folder, and the
     * old row is deleted. Whenever the app stops, a whole copy, old or new,
     * is there to open: at worst the old one under its "previous version"
     * name.
     *
     * [supplied] is the URI the app holds for this copy; it keeps working
     * for later updates, renames and deletes (see [replacements]). */
    @Suppress("DEPRECATION")
    private fun replaceRow(supplied: Uri?, old: Uri, source: File): Map<String, String> {
        val resolver = context.contentResolver
        val (name, relativePath, mimeType) = resolver.query(old, arrayOf(
            MediaStore.MediaColumns.DISPLAY_NAME,
            MediaStore.MediaColumns.RELATIVE_PATH,
            MediaStore.MediaColumns.MIME_TYPE,
        ), null, null, null)?.use { row ->
            if (!row.moveToFirst()) null
            else Triple(row.getString(0), row.getString(1), row.getString(2))
        } ?: throw IOException("The saved copy is missing")
        if (name.isNullOrBlank() || relativePath.isNullOrBlank()) {
            throw IOException("Could not read the saved copy's location")
        }
        val expected = exportSize(source, name, mimeType)
        // The collection the old row is in (Downloads or Files): its URI
        // without the row's id.
        val collection = Uri.Builder().scheme(old.scheme).authority(old.authority).apply {
            old.pathSegments.dropLast(1).forEach { appendPath(it) }
        }.build()
        val replacement = resolver.insert(collection, ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, name)
            put(MediaStore.MediaColumns.MIME_TYPE, mimeType ?: "application/octet-stream")
            put(MediaStore.MediaColumns.RELATIVE_PATH, relativePath)
            put(MediaStore.MediaColumns.IS_PENDING, 1)
        }) ?: throw IOException("Could not create the new copy")
        var steppedAside = false
        val result = try {
            writeInFull(replacement, source, expected)
            // The old copy moves out of the name's way instead of going, so
            // it is still there if anything below fails.
            val aside = ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, previousVersionName(name))
            }
            if (resolver.update(old, aside, null, null) != 1) {
                throw IOException("The saved copy could not be replaced")
            }
            steppedAside = true
            val published = resolver.update(replacement, ContentValues().apply {
                put(MediaStore.MediaColumns.IS_PENDING, 0)
                put(MediaStore.MediaColumns.DISPLAY_NAME, name)
            }, null, null)
            if (published != 1) throw IOException("Could not publish the saved copy")
            val saved = metadata(replacement)
            rememberReplacement(supplied, old, replacement)
            saved
        } catch (error: Exception) {
            // Back to how it was: the new row goes, the old copy gets its
            // name back.
            try { resolver.delete(replacement, null, null) } catch (_: Exception) { }
            if (steppedAside) {
                try {
                    resolver.update(old, ContentValues().apply {
                        put(MediaStore.MediaColumns.DISPLAY_NAME, name)
                    }, null, null)
                } catch (_: Exception) { }
            }
            throw error
        }
        // The new copy is in place. Should the old one refuse to go, it stays
        // as the previous version, which harms nothing.
        try { resolver.delete(old, null, null) } catch (_: Exception) { }
        return result
    }

    // An empty note or archive entry can be intentional. An empty PDF is
    // never usable. On updates the public row identifies the document type,
    // even when the working file has a temporary name.
    private fun exportSize(source: File, name: String, mimeType: String? = null): Long {
        val size = source.length()
        val pdf = name.endsWith(".pdf", ignoreCase = true) ||
            mimeType?.substringBefore(';')?.trim().equals("application/pdf", ignoreCase = true)
        require(!pdf || size > 0) { "The PDF to save is empty" }
        return size
    }

    private fun copyInFull(source: File, target: FileOutputStream, expected: Long) {
        val copied = source.inputStream().use { it.copyTo(target) }
        if (copied != expected || source.length() != expected) {
            throw IOException("The document changed while it was being saved")
        }
        target.flush()
        target.fd.sync()
    }

    /** Copy [source] into the new row [uri], make sure it has reached the
     * disk, and check that all of it arrived. */
    private fun writeInFull(uri: Uri, source: File, expected: Long) {
        val resolver = context.contentResolver
        val descriptor = resolver.openFileDescriptor(uri, "w")
            ?: throw IOException("The new copy could not be opened for writing")
        ParcelFileDescriptor.AutoCloseOutputStream(descriptor).use { target ->
            copyInFull(source, target, expected)
        }
        val written = resolver.openFileDescriptor(uri, "r")?.use { it.statSize } ?: -1L
        if (written != expected) throw IOException("The new copy was not written in full")
    }

    /** "Report (previous version).pdf" for "Report.pdf": the name an old
     * copy has while its replacement takes its place.
     *
     * A file name holds at most 255 bytes, and a long Hindi or Telugu name
     * is close to that already, so the end of the name before its
     * extension is shortened to make room; a name that cannot be renamed
     * could never be updated. */
    private fun previousVersionName(name: String): String {
        val dot = name.lastIndexOf('.')
        val extension = if (dot <= 0) "" else name.substring(dot)
        var base = if (dot <= 0) name else name.substring(0, dot)
        val suffix = " (previous version)"
        // Room for the " (2)" the provider adds should the name be taken.
        val limit = 255 - 8
        while (base.isNotEmpty() && (base + suffix + extension).toByteArray().size > limit) {
            // Whole characters only: never half of a surrogate pair.
            base = base.substring(0, base.offsetByCodePoints(base.length, -1))
        }
        return base + suffix + extension
    }

    /** Rows [update] has replaced: each URI the app holds for a copy,
     * mapped to the row holding that copy now.
     *
     * The app keeps the URI a copy was first saved with, so an update,
     * rename or delete sent to it is passed on to the current row. Only
     * replacements made here are recorded, never paths, so a stale URI can
     * never reach a different document that has since taken its old place. */
    private val replacements =
        context.getSharedPreferences("public_copy_replacements", Context.MODE_PRIVATE)

    /** The row now holding the copy the app knows as [uri]. */
    private fun currentRow(uri: Uri): Uri =
        replacements.getString(uri.toString(), null)?.let(Uri::parse) ?: uri

    /** Record that [new] replaced [old], which the app knows as [supplied]
     * (or by its path when [supplied] is null). Every entry stays one step
     * from the current row. */
    private fun rememberReplacement(supplied: Uri?, old: Uri, new: Uri) {
        val editor = replacements.edit()
        for ((key, value) in replacements.all) {
            if (value == old.toString()) editor.putString(key, new.toString())
        }
        if (supplied?.scheme == "content") editor.putString(supplied.toString(), new.toString())
        if (!editor.commit()) throw IOException("Could not record the new copy")
    }

    /** Forget the replacements leading to [row], which has been deleted. */
    private fun forgetRow(row: Uri) {
        val editor = replacements.edit()
        for ((key, value) in replacements.all) {
            if (key == row.toString() || value == row.toString()) editor.remove(key)
        }
        editor.commit()
    }

    @Suppress("DEPRECATION")
    private fun requireFilesystemAccess() {
        val allowed = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            Environment.isExternalStorageManager()
        } else {
            (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q || Environment.isExternalStorageLegacy()) &&
                context.checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) == PackageManager.PERMISSION_GRANTED
        }
        if (!allowed) throw SecurityException(
            "The public copy is unavailable. Allow storage access or restore it to its original folder"
        )
    }

    /** The row holding the copy at [uriString], after any replacements by
     * [update]. Legacy records only stored paths. Recover their app-owned
     * row first. An empty scoped query is not proof of deletion: the row
     * may be hidden. */
    @Suppress("DEPRECATION")
    private fun resolveOwnedUri(uriString: String?, publicPath: String): Uri? {
        val supplied = uriString?.let(Uri::parse)
        if (supplied?.scheme == "content") {
            require(supplied.authority == MediaStore.AUTHORITY) { "Unknown PDF storage provider" }
            require(supplied.lastPathSegment?.toLongOrNull() != null) { "Invalid PDF storage URI" }
            return currentRow(supplied)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val collection = MediaStore.Files.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
            context.contentResolver.query(collection, arrayOf(MediaStore.MediaColumns._ID),
                "${MediaStore.MediaColumns.DATA} = ?", arrayOf(publicPath), null)?.use {
                if (it.moveToFirst()) return ContentUris.withAppendedId(collection, it.getLong(0))
            }
        }
        return null
    }

    @Suppress("DEPRECATION")
    private fun metadata(uri: Uri): Map<String, String> {
        return context.contentResolver.query(uri, arrayOf(
            MediaStore.MediaColumns.DISPLAY_NAME,
            MediaStore.MediaColumns.RELATIVE_PATH,
        ), null, null, null)?.use { row ->
            if (!row.moveToFirst()) throw IOException("Could not find the public PDF after renaming")
            val name = row.getString(0)
            val relative = row.getString(1)
            if (name.isNullOrBlank() || relative.isNullOrBlank()) throw IOException("Could not read the public PDF location")
            mapOf("uri" to uri.toString(), "name" to name,
                "publicPath" to File(Environment.getExternalStorageDirectory(), File(relative, name).path).absolutePath)
        } ?: throw IOException("Could not read the public PDF location")
    }

    /** A folder below DocHelper must be a plain relative path, as the Dart
     * side checks too: names separated by '/', none empty, "." or "..",
     * longer than 100 characters or holding a backslash or control
     * character, and at most 16 of them. */
    private fun requireValidSubfolder(subfolder: String) {
        val names = subfolder.split('/')
        require(subfolder.isNotEmpty() && !subfolder.startsWith('/') && names.size <= 16 &&
            names.all { name ->
                name.isNotEmpty() && name != "." && name != ".." && name.length <= 100 &&
                    name.none { it == '\\' || Character.isISOControl(it) }
            }) { "Invalid folder name" }
    }

    @Suppress("DEPRECATION")
    fun save(
        sourcePath: String,
        displayName: String,
        location: String,
        mimeType: String = "application/pdf",
        subfolder: String? = null,
    ): Map<String, String> {
        require(location == "Downloads" || location == "Documents") { "Unknown save location" }
        require(displayName.isNotBlank() && displayName != "." && displayName != ".." &&
            !displayName.contains('/') && !displayName.contains('\\')) { "Invalid file name" }
        if (subfolder != null) requireValidSubfolder(subfolder)
        val source = File(sourcePath)
        require(source.isFile) { "The document to save is missing" }
        val expected = exportSize(source, displayName, mimeType)
        val directory = if (location == "Documents") Environment.DIRECTORY_DOCUMENTS
            else Environment.DIRECTORY_DOWNLOADS
        val folderPath = if (subfolder == null) "DocHelper" else "DocHelper/$subfolder"
        val relativePath = "$directory/$folderPath/"
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val resolver = context.contentResolver
            // Downloads only accepts Download/. Generic Files also accepts Documents/.
            val collection = if (location == "Documents")
                MediaStore.Files.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
            else MediaStore.Downloads.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
            val values = ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, displayName)
                put(MediaStore.MediaColumns.MIME_TYPE, mimeType)
                put(MediaStore.MediaColumns.RELATIVE_PATH, relativePath)
                put(MediaStore.MediaColumns.IS_PENDING, 1)
            }
            // The provider creates a unique name if a document already exists.
            val uri = resolver.insert(collection, values)
                ?: throw IOException("Could not create the PDF in $location")
            try {
                writeInFull(uri, source, expected)
                val published = resolver.update(uri, ContentValues().apply {
                    put(MediaStore.MediaColumns.IS_PENDING, 0)
                }, null, null)
                if (published != 1) throw IOException("Could not publish the saved PDF")
                // Publishing may resolve a filename collision. Pending metadata
                // can still contain the requested name, so read the final row.
                val savedLocation = resolver.query(uri, arrayOf(
                    MediaStore.MediaColumns.DISPLAY_NAME,
                    MediaStore.MediaColumns.RELATIVE_PATH,
                ), null, null, null)?.use { row ->
                    if (!row.moveToFirst()) throw IOException("Could not find the saved PDF")
                    val name = row.getString(0)
                    val path = row.getString(1)
                    if (name.isNullOrBlank() || path.isNullOrBlank()) {
                        throw IOException("Could not read the saved PDF location")
                    }
                    name to path
                } ?: throw IOException("Could not read the saved PDF location")
                val (actualName, actualRelativePath) = savedLocation
                return mapOf(
                    "uri" to uri.toString(),
                    "name" to actualName,
                    "publicPath" to File(Environment.getExternalStorageDirectory(),
                        File(actualRelativePath, actualName).path).absolutePath,
                )
            } catch (error: Exception) {
                try { resolver.delete(uri, null, null) } catch (_: Exception) { }
                throw error
            }
        }

        // Android 9 and earlier require the legacy write grant; the Dart
        // caller requests it only on these OS versions.
        if (context.checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) !=
            PackageManager.PERMISSION_GRANTED) {
            throw SecurityException("Storage permission is needed to save to $location")
        }
        val folder = File(Environment.getExternalStoragePublicDirectory(directory), folderPath)
        if (!folder.isDirectory && !folder.mkdirs()) throw IOException("Could not create $location/$folderPath")
        val base = displayName.substringBeforeLast('.', displayName)
        val extension = displayName.substringAfterLast('.', "")
        var file = File(folder, displayName)
        var suffix = 2
        // Reserve the destination atomically so no existing document is replaced.
        while (!file.createNewFile()) {
            file = File(folder, "$base (${suffix++})" + if (extension.isEmpty()) "" else ".$extension")
        }
        try {
            file.outputStream().use { copyInFull(source, it, expected) }
            MediaScannerConnection.scanFile(context, arrayOf(file.absolutePath), arrayOf(mimeType), null)
            return mapOf("uri" to file.toURI().toString(), "name" to file.name, "publicPath" to file.absolutePath)
        } catch (error: Exception) {
            file.delete()
            throw error
        }
    }
}
