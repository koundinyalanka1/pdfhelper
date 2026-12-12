package com.yourmateapps.pdfhelper

import android.content.Intent
import android.Manifest
import android.annotation.TargetApi
import android.app.ActivityManager
import android.app.ApplicationExitInfo
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.storage.StorageManager
import android.provider.Settings
import android.provider.OpenableColumns
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {

    private val pdfIo = Executors.newSingleThreadExecutor()

    private val CHANNEL = "com.yourmateapps.pdfhelper/pdf"

    override fun onNewIntent(intent: Intent) {
        // Plugins can notify Dart synchronously from super.onNewIntent.
        setIntent(intent)
        super.onNewIntent(intent)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.yourmateapps.pdfhelper/diagnostics")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "recentExits" -> result.success(
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) recentMemoryExits() else emptyList()
                    )
                    else -> result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.yourmateapps.pdfhelper/storage")
            .setMethodCallHandler { call, result ->
                try {
                    when (call.method) {
                        "getStorageInfo" -> result.success(storageInfo())
                        "openStorageSettings" -> {
                            openStorageSettings()
                            result.success(null)
                        }
                        "savePublicPdf" -> {
                            val source = call.argument<String>("sourcePath")
                            val name = call.argument<String>("displayName")
                            val location = call.argument<String>("location")
                            // Any kind of document; PDF unless the caller says otherwise.
                            val mimeType = call.argument<String>("mimeType") ?: "application/pdf"
                            // A folder below DocHelper, such as an extracted archive's.
                            val subfolder = call.argument<String>("subfolder")
                            require(source != null && name != null && location != null) { "Missing save details" }
                            pdfIo.execute {
                                try {
                                    val saved = PublicPdfExporter(applicationContext)
                                        .save(source, name, location, mimeType, subfolder)
                                    runOnUiThread { result.success(saved) }
                                } catch (e: Exception) {
                                    runOnUiThread { result.error("PUBLIC_SAVE_FAILED", e.message, null) }
                                }
                            }
                        }
                        "updatePublicFile" -> {
                            val source = call.argument<String>("sourcePath")
                            val path = call.argument<String>("publicPath")
                            val uri = call.argument<String>("uri")
                            require(source != null && !path.isNullOrBlank()) { "Missing save details" }
                            pdfIo.execute {
                                try {
                                    val saved = PublicPdfExporter(applicationContext).update(uri, path, source)
                                    runOnUiThread { result.success(saved) }
                                } catch (e: Exception) {
                                    runOnUiThread { result.error("PUBLIC_SAVE_FAILED", e.message, null) }
                                }
                            }
                        }
                        "deletePublicPdf", "renamePublicPdf" -> {
                            val path = call.argument<String>("publicPath")
                            val uri = call.argument<String>("uri")
                            val name = call.argument<String>("displayName")
                            require(!path.isNullOrBlank()) { "Missing public PDF location" }
                            if (call.method == "renamePublicPdf") require(!name.isNullOrBlank()) { "Missing PDF name" }
                            pdfIo.execute {
                                try {
                                    val exporter = PublicPdfExporter(applicationContext)
                                    val changed: Any = if (call.method == "deletePublicPdf")
                                        exporter.delete(uri, path) else exporter.rename(uri, path, name!!)
                                    runOnUiThread { result.success(changed) }
                                } catch (e: Exception) {
                                    runOnUiThread { result.error("PUBLIC_MUTATION_FAILED", e.message, null) }
                                }
                            }
                        }
                        else -> result.notImplemented()
                    }
                } catch (e: Exception) {
                    result.error("STORAGE_ERROR", e.message, null)
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "resolvePdfUri" -> {
                    val uriString = call.argument<String>("uri")
                    if (uriString.isNullOrEmpty()) {
                        result.error("INVALID", "URI is null or empty", null)
                        return@setMethodCallHandler
                    }
                    resolvePdfAsync(uriString, result, false)
                }
                "getPdfIntentData" -> {
                    val pending = PendingPdfIntent.take()
                    val incoming = intent
                    val uriString = pending?.first ?: incoming?.takeIf {
                        it.action == Intent.ACTION_VIEW ||
                            it.hasExtra(PdfIntentTrampolineActivity.EXTRA_PDF_ACTION)
                    }?.data?.toString()
                    // Consume this delivery before starting I/O: startup and the
                    // resumed-intent listener may both ask for it.
                    incoming?.data = null
                    incoming?.removeExtra(PdfIntentTrampolineActivity.EXTRA_PDF_ACTION)
                    if (uriString == null) result.success(null)
                    else resolvePdfAsync(uriString, result, true)
                }
                "getPdfIntentAction" -> {
                    val fromExtra = intent?.getStringExtra(PdfIntentTrampolineActivity.EXTRA_PDF_ACTION)
                    if (fromExtra != null) {
                        result.success(fromExtra)
                        return@setMethodCallHandler
                    }
                    result.success("view")
                }
                else -> result.notImplemented()
            }
        }
    }

    @Suppress("DEPRECATION")
    private fun storageInfo(): Map<String, Any> {
        val hasFullAccess = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            Environment.isExternalStorageManager()
        } else {
            val legacy = Build.VERSION.SDK_INT < Build.VERSION_CODES.Q ||
                Environment.isExternalStorageLegacy()
            legacy && checkSelfPermission(Manifest.permission.READ_EXTERNAL_STORAGE) ==
                PackageManager.PERMISSION_GRANTED
        }
        val roots = linkedSetOf<String>()
        fun addRoot(directory: File?) {
            if (directory == null) return
            roots.add(try { directory.canonicalPath } catch (_: Exception) { directory.absolutePath })
        }
        // The OS supplies the current user's primary storage path. Hardcoding
        // /storage/emulated/0 misses secondary users and work profiles.
        addRoot(Environment.getExternalStorageDirectory())
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val manager = getSystemService(StorageManager::class.java)
            for (volume in manager?.storageVolumes.orEmpty()) addRoot(volume.directory)
        }
        // Also discovers removable volumes on Android 10 and earlier.
        for (directory in getExternalFilesDirs(null)) {
            val path = directory?.absolutePath ?: continue
            val marker = path.indexOf("/Android/data/")
            if (marker > 0) addRoot(File(path.substring(0, marker)))
        }
        return mapOf(
            "sdkInt" to Build.VERSION.SDK_INT,
            "hasFullAccess" to hasFullAccess,
            "roots" to roots.toList(),
        )
    }

    private fun openStorageSettings() {
        val appUri = Uri.parse("package:$packageName")
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            try {
                startActivity(Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION, appUri))
            } catch (_: android.content.ActivityNotFoundException) {
                startActivity(Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION))
            }
        } else {
            startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, appUri))
        }
    }

    private fun resolvePdfAsync(uriString: String, result: MethodChannel.Result, asIntent: Boolean) {
        pdfIo.execute {
            try {
                val path = resolveUriToPath(uriString)
                    ?: throw IllegalArgumentException("Only local documents can be opened")
                runOnUiThread {
                    result.success(if (asIntent) mapOf("path" to path, "action" to "view") else path)
                }
            } catch (e: Exception) {
                runOnUiThread {
                    result.error("RESOLVE_ERROR", "This document could not be opened. Choose the file again from its source app.", null)
                }
            }
        }
    }

    /** The extension DocHelper opens a document as, from its name or, when
     * the name has none it knows, its MIME type. Null for kinds it does not
     * open (yet). Keep in step with the intent filters in the manifest. */
    private fun documentExtension(name: String?, mimeType: String?): String? {
        val fromName = name?.substringAfterLast('.', "")?.lowercase()
        if (fromName != null && fromName in OPENABLE_EXTENSIONS) return fromName
        val type = mimeType?.lowercase()?.substringBefore(';')?.trim() ?: return null
        return MIME_EXTENSIONS[type] ?: if (type.startsWith("text/")) "txt" else null
    }

    /** PDFs must look like PDFs, Office packages like ZIP/OLE2 (encrypted
     * OOXML or legacy Office) or Office HTML/XML, archives like ZIP/gzip/TAR,
     * and flat OpenDocument files like their XML. Text, CSV and legacy `.xls`/
     * `.doc` exports have no single magic header; their engines read them. */
    private fun requireDocumentContent(extension: String, header: ByteArray) {
        if (extension == "pdf") requirePdfHeader(header)
        if (extension in ZIP_EXTENSIONS) {
            val isOfficeMarkup = extension in OFFICE_MARKUP_FALLBACK_EXTENSIONS && looksLikeMarkup(header)
            require(isZip(header) || isCfb(header) || isOfficeMarkup) {
                "The selected document is not an Office document"
            }
        }
        when (extension) {
            "epub", "hwpx", "sxw", "pages", "numbers", "key", "odg", "vsdx",
            "otg", "sxd", "sti", "std", "vsdm", "vstx", "vstm",
            "sxi", "sxc", "xps", "oxps", "xlsb" -> require(isZip(header)) { "The selected document is not a valid package" }
            "zip" -> require(isZip(header)) { "The selected file is not a ZIP archive" }
            "gz", "tgz" -> require(isGzip(header)) { "The selected file is not a gzip archive" }
            "tar" -> require(isTar(header)) { "The selected file is not a TAR archive" }
        }
        FLAT_ODF_TYPES[extension]?.let { type ->
            require(isFlatOpenDocument(header, type)) { "The selected document is not an OpenDocument file" }
        }
    }

    /** The extension [header] reveals when the provider supplied neither a
     * known file name nor a usable MIME type (e.g. `application/octet-stream`). */
    private fun sniffDocument(header: ByteArray): String? {
        if (isGzip(header)) return "gz"
        if (isTar(header)) return "tar"
        if (header.size >= 16 && header[0] == 0xFF.toByte() &&
            String(header, 1, 3, Charsets.US_ASCII) == "WPC" && header[8].toInt() == 1 &&
            header[9].toInt() in setOf(10, 44)) return "wpd"
        if (header.size >= 18 && header[0].toInt() in 0x31..0x32 &&
            header[1] == 0xBE.toByte() && header[4].toInt() == 0 &&
            header[5] == 0xAB.toByte()) return "wri"
        if (isZip(header)) {
            val text = String(header, 0, minOf(header.size, 8192), Charsets.ISO_8859_1)
            return when {
                text.contains("mimetypeapplication/epub+zip") -> "epub"
                text.contains("mimetypeapplication/hwp+zip") -> "hwpx"
                text.contains("Index/Document.iwa") ||
                    (text.contains("index.xml") && text.contains("QuickLook/")) -> "pages"
                text.contains("mimetypeapplication/vnd.sun.xml.writer") -> "sxw"
                text.contains("mimetypeapplication/vnd.sun.xml.calc") -> "sxc"
                text.contains("xl/workbook.bin") -> "xlsb"
                text.contains("application/vnd.oasis.opendocument.text") -> "odt"
                text.contains("application/vnd.oasis.opendocument.spreadsheet") -> "ods"
                text.contains("application/vnd.oasis.opendocument.presentation") -> "odp"
                text.contains("application/vnd.oasis.opendocument.graphics-template") -> "otg"
                text.contains("application/vnd.oasis.opendocument.graphics") -> "odg"
                text.contains("mimetypeapplication/vnd.sun.xml.impress.template") -> "sti"
                text.contains("mimetypeapplication/vnd.sun.xml.impress") -> "sxi"
                text.contains("mimetypeapplication/vnd.sun.xml.draw.template") -> "std"
                text.contains("mimetypeapplication/vnd.sun.xml.draw") -> "sxd"
                text.contains("visio/document.xml") || text.contains("visio/pages/") -> "vsdx"
                text.contains(".fdseq") || text.contains(".fdoc") -> "xps"
                text.contains("word/document.xml") || text.contains("word/") -> "docx"
                text.contains("xl/workbook.xml") || text.contains("xl/") -> "xlsx"
                text.contains("ppt/presentation.xml") || text.contains("ppt/") -> "pptx"
                else -> "zip"
            }
        }
        if (isCfb(header)) {
            var hasHeader = false
            var hasInfo = false
            var hasContents = false
            for (at in 512..(header.size - 128) step 128) {
                val length = header[at + 64].toInt() and 255
                if (header[at + 66].toInt() != 2 || header[at + 65].toInt() != 0 ||
                    length !in 4..64 || length % 2 != 0) continue
                when (String(header, at, length, Charsets.UTF_16LE)) {
                    "WordDocument\u0000" -> return "doc"
                    "MN0\u0000" -> return "wps"
                    "FileHeader\u0000" -> hasHeader = true
                    "DocInfo\u0000" -> hasInfo = true
                    "CONTENTS\u0000" -> hasContents = true
                    "Book\u0000", "Workbook\u0000" -> return "xls"
                    "PowerPoint Document\u0000" -> return "ppt"
                }
            }
            if (hasInfo && hasHeader) return "hwp"
            if (hasContents) {
                val ascii = String(header, Charsets.ISO_8859_1)
                if (ascii.contains("CHNKINK ") || ascii.contains("CHNKWKS ")) return "wps"
            }
        }
        if (String(header, 0, minOf(header.size, 1024), Charsets.ISO_8859_1).contains("%PDF-")) {
            return "pdf"
        }
        if (startsWithRtf(header)) return "rtf"
        sniffFlatOpenDocument(header)?.let { return it }
        sniffOfficeOrHtml(header)?.let { return it }
        sniffImage(header)?.let { return it }
        return null
    }

    /** A local file header ("PK\3\4"), or the end record of an empty ZIP. */
    private fun isZip(header: ByteArray): Boolean =
        header.size >= 4 && header[0] == 'P'.code.toByte() && header[1] == 'K'.code.toByte() &&
            ((header[2] == 3.toByte() && header[3] == 4.toByte()) ||
                (header[2] == 5.toByte() && header[3] == 6.toByte()))

    /** OLE2 compound file header (legacy Office / WPS and encrypted OOXML). */
    private fun isCfb(header: ByteArray): Boolean =
        header.size >= 8 &&
            header[0] == 0xD0.toByte() && header[1] == 0xCF.toByte() &&
            header[2] == 0x11.toByte() && header[3] == 0xE0.toByte() &&
            header[4] == 0xA1.toByte() && header[5] == 0xB1.toByte() &&
            header[6] == 0x1A.toByte() && header[7] == 0xE1.toByte()

    private fun isGzip(header: ByteArray): Boolean =
        header.size >= 2 && header[0] == 0x1F.toByte() && header[1] == 0x8B.toByte()

    /** POSIX and GNU TAR headers say "ustar" at offset 257. */
    private fun isTar(header: ByteArray): Boolean =
        header.size >= 262 && String(header, 257, 5, Charsets.ISO_8859_1) == "ustar"

    private fun startsWithRtf(header: ByteArray): Boolean {
        var i = if (header.size >= 3 && header[0] == 0xEF.toByte() && header[1] == 0xBB.toByte() && header[2] == 0xBF.toByte()) 3 else 0
        while (i < header.size && (header[i] == 0x20.toByte() || header[i] == 0x09.toByte() || header[i] == 0x0A.toByte() || header[i] == 0x0D.toByte())) {
            i++
        }
        return i + 5 <= header.size && String(header, i, 5, Charsets.ISO_8859_1) == "{\\rtf"
    }

    private fun decodeHeaderText(header: ByteArray): String {
        if (header.size >= 2 && header[0] == 0xFF.toByte() && header[1] == 0xFE.toByte()) {
            return String(header, 2, header.size - 2, Charsets.UTF_16LE)
        }
        if (header.size >= 2 && header[0] == 0xFE.toByte() && header[1] == 0xFF.toByte()) {
            return String(header, 2, header.size - 2, Charsets.UTF_16BE)
        }
        val offset = if (header.size >= 3 && header[0] == 0xEF.toByte() && header[1] == 0xBB.toByte() && header[2] == 0xBF.toByte()) 3 else 0
        return String(header, offset, header.size - offset, Charsets.ISO_8859_1)
    }

    private fun looksLikeMarkup(header: ByteArray): Boolean {
        val text = decodeHeaderText(header).trimStart().lowercase()
        return text.startsWith("<") ||
            text.startsWith("mime-version:") ||
            text.startsWith("from:") ||
            text.startsWith("content-type:")
    }

    private fun sniffOfficeOrHtml(header: ByteArray): String? {
        val text = decodeHeaderText(header).trimStart().lowercase()
        if (text.contains("urn:schemas-microsoft-com:office:excel") ||
            text.contains("urn:schemas-microsoft-com:office:spreadsheet") ||
            text.contains("progid=\"excel.sheet\"") ||
            text.contains("progid='excel.sheet'") ||
            text.contains("progid=excel.sheet") ||
            text.contains("<x:excelworkbook")
        ) {
            return "xls"
        }
        if (text.contains("urn:schemas-microsoft-com:office:word") ||
            text.contains("schemas.microsoft.com/office/word/2003/wordml") ||
            text.contains("progid=\"word.document\"") ||
            text.contains("progid='word.document'") ||
            text.contains("progid=word.document") ||
            text.contains("<w:worddocument")
        ) {
            return "doc"
        }
        if (text.startsWith("<!doctype html") || text.startsWith("<html")) {
            return "html"
        }
        return null
    }

    private fun sniffImage(header: ByteArray): String? {
        if (header.size >= 3 && header[0] == 0xFF.toByte() && header[1] == 0xD8.toByte() && header[2] == 0xFF.toByte()) return "jpg"
        if (header.size >= 4 && header[0] == 0x89.toByte() && header[1] == 'P'.code.toByte() && header[2] == 'N'.code.toByte() && header[3] == 'G'.code.toByte()) return "png"
        if (header.size >= 4 && String(header, 0, 4, Charsets.ISO_8859_1) == "GIF8") return "gif"
        if (header.size >= 12 && String(header, 0, 4, Charsets.ISO_8859_1) == "RIFF" && String(header, 8, 4, Charsets.ISO_8859_1) == "WEBP") return "webp"
        if (header.size >= 12 && String(header, 4, 4, Charsets.ISO_8859_1) == "ftyp") {
            val brand = String(header, 8, 4, Charsets.ISO_8859_1)
            if (brand == "avif" || brand == "avis") return "avif"
            if (brand in setOf("heic", "heix", "hevc", "hevx", "mif1", "msf1")) return "heic"
        }
        return null
    }

    private fun sniffFlatOpenDocument(header: ByteArray): String? {
        val text = decodeHeaderText(header)
        if (!Regex("<office:document[\\s>]").containsMatchIn(text)) return null
        val declared = Regex("office:mimetype\\s*=\\s*[\"']application/vnd\\.oasis\\.opendocument\\.([a-z-]+)[\"']")
            .find(text)?.groupValues?.get(1) ?: return null
        return when {
            declared.startsWith("text") -> "fodt"
            declared.startsWith("spreadsheet") -> "fods"
            declared.startsWith("presentation") -> "fodp"
            declared.startsWith("graphics") -> "fodg"
            else -> null
        }
    }

    /** A flat OpenDocument file is one XML document: its root element is
     * office:document, whose office:mimetype names the kind (or its
     * template). [kind] is "text", "spreadsheet" or "presentation". */
    private fun isFlatOpenDocument(header: ByteArray, kind: String): Boolean {
        val text = decodeHeaderText(header)
        if (!Regex("<office:document[\\s>]").containsMatchIn(text)) return false
        val declared = Regex("office:mimetype\\s*=\\s*[\"']application/vnd\\.oasis\\.opendocument\\.([a-z-]+)[\"']")
            .find(text)?.groupValues?.get(1)
        return declared == kind || declared == "$kind-template"
    }

    private fun resolveUriToPath(uriString: String): String? {
        val uri = Uri.parse(uriString)
        return when (uri.scheme) {
            "file" -> {
                val file = File(uri.path ?: return null).canonicalFile
                // An exported intent must never grant access to private app data.
                val privateRoot = File(applicationInfo.dataDir).canonicalPath
                require(!file.path.startsWith("$privateRoot/"))
                require(file.isFile && file.canRead())
                val extension = documentExtension(file.name, intent?.type)
                    ?: throw IllegalArgumentException("DocHelper cannot open this kind of file")
                require(file.extension.isEmpty() || file.extension.lowercase() == extension) {
                    "The file name does not match its type"
                }
                file.inputStream().use { input -> requireDocumentContent(extension, readHeader(input)) }
                file.path
            }
            "content" -> copyContentToTemp(uri)
            else -> null
        }
    }

    /** The first [HEADER_BYTES] of a document: enough for a flat
     * OpenDocument file's root element and its many namespaces. */
    private fun readHeader(input: java.io.InputStream): ByteArray {
        val bytes = ByteArray(HEADER_BYTES)
        var count = 0
        while (count < bytes.size) {
            val read = input.read(bytes, count, bytes.size - count)
            if (read < 0) break
            count += read
        }
        return bytes.copyOf(count)
    }

    private fun requirePdfHeader(header: ByteArray) {
        // The header may follow up to 1 KB of junk, as viewers allow.
        require(String(header, 0, minOf(header.size, 1024), Charsets.ISO_8859_1).contains("%PDF-")) {
            "The selected document is not a PDF"
        }
    }

    private fun copyContentToTemp(uri: Uri): String {
        var fileName: String? = null
        try {
            contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val nameIndex = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (nameIndex >= 0) cursor.getString(nameIndex)?.let { fileName = it }
                }
            }
        } catch (_: Exception) {
            // Providers are allowed to omit display names.
        }
        val mimeType = try { contentResolver.getType(uri) } catch (_: Exception) { null }
        val declared = documentExtension(fileName, mimeType ?: intent?.type)
        val input = contentResolver.openInputStream(uri)
            ?: throw IllegalArgumentException("The document provider returned no data")
        return input.use {
            val header = readHeader(it)
            // Providers often send documents as application/octet-stream with
            // no usable name; their content still says what they are.
            val extension = declared ?: sniffDocument(header)
                ?: throw IllegalArgumentException("DocHelper cannot open this kind of file")
            requireDocumentContent(extension, header)
            // Display names are untrusted provider input, never path components.
            var safeName = (fileName ?: "opened.$extension")
                .replace(Regex("[\\\\/\\p{Cntrl}]"), "_").take(60)
            if (!safeName.endsWith(".$extension", ignoreCase = true)) safeName += ".$extension"
            val directory = File(cacheDir, "opened_documents").apply { mkdirs() }
            val tempFile = File.createTempFile("intent_", "_$safeName", directory)
            try {
                FileOutputStream(tempFile).use { output ->
                    output.write(header)
                    val buffer = ByteArray(64 * 1024)
                    var total = header.size.toLong()
                    while (true) {
                        val count = it.read(buffer)
                        if (count < 0) break
                        total += count
                        require(total <= 512L * 1024 * 1024) { "The document exceeds the 512 MB import limit" }
                        output.write(buffer, 0, count)
                    }
                }
                tempFile.absolutePath
            } catch (e: Exception) {
                tempFile.delete()
                throw e
            }
        }
    }

    companion object {
        /** How much of a document is read to check what it is. */
        private const val HEADER_BYTES = 16 * 1024

        /** Extensions DocHelper opens from other apps. */
        private val OPENABLE_EXTENSIONS = setOf(
            "pdf",
            "txt", "text", "log", "md", "markdown", "json", "xml", "html", "htm",
            "xhtml", "mht", "mhtml", "css", "js", "ts", "ini", "cfg", "conf",
            "yaml", "yml", "toml", "properties", "srt", "vtt", "sh", "bat",
            "py", "dart", "java", "kt", "c", "h", "cpp", "cs", "go", "rs",
            "swift", "sql", "tex", "nfo", "vcf", "ics",
            "dbf", "wk1", "wks", "slk", "sylk", "dif",
            "xlsx", "xlsm", "xltx", "xltm", "ods", "ots", "fods", "csv", "tsv",
            "tab", "xls", "xlt", "et", "ett",
            "epub", "fb2", "abw", "sxw", "wri",
            "wp", "wp5", "wp6", "wpd", "hwp", "hwpx",
            "docx", "docm", "dotx", "dotm", "odt", "ott", "fodt", "rtf",
            "doc", "dot", "wps", "wpt",
            "pptx", "pptm", "ppsx", "ppsm", "potx", "potm", "odp", "otp", "fodp",
            "ppt", "pps", "pot", "dps", "dpt",
            "jpg", "jpeg", "jpe", "jfif", "png", "webp", "gif", "bmp", "dib",
            "heic", "heif", "avif", "tif", "tiff", "ico",
            "otg", "fodg", "sxd", "sti", "std", "vsdm", "vstx", "vstm",
            "pages", "numbers", "key", "odg", "vsdx", "sxi", "sxc", "xps", "oxps", "xlsb",
            "zip", "tar", "gz", "tgz",
        )

        /** Flat OpenDocument extensions, and the kind their XML declares. */
        private val FLAT_ODF_TYPES = mapOf(
            "fodt" to "text",
            "fods" to "spreadsheet",
            "fodp" to "presentation",
            "fodg" to "graphics",
        )

        /** Formats that are normally ZIP packages (or OLE2 when encrypted). */
        private val ZIP_EXTENSIONS = setOf(
            "xlsx", "xlsm", "xltx", "xltm", "ods", "ots",
            "docx", "docm", "dotx", "dotm", "odt", "ott",
            "pptx", "pptm", "ppsx", "ppsm", "potx", "potm", "odp", "otp",
        )

        /** OOXML extensions that web portals also misuse for HTML/XML exports. */
        private val OFFICE_MARKUP_FALLBACK_EXTENSIONS = setOf(
            "xlsx", "xlsm", "xltx", "xltm",
            "docx", "docm", "dotx", "dotm",
        )

        private val MIME_EXTENSIONS = mapOf(
            "application/pdf" to "pdf",
            "text/plain" to "txt",
            "text/markdown" to "md",
            "text/x-markdown" to "md",
            "application/json" to "json",
            "text/xml" to "xml",
            "application/xml" to "xml",
            "text/html" to "html",
            "application/xhtml+xml" to "xhtml",
            "multipart/related" to "mht",
            "application/x-mimearchive" to "mht",
            "application/epub+zip" to "epub",
            "application/x-fictionbook+xml" to "fb2",
            "application/x-abiword" to "abw",
            "application/vnd.sun.xml.writer" to "sxw",
            "application/x-mswrite" to "wri",
            "application/vnd.wordperfect" to "wpd",
            "application/wordperfect" to "wpd",
            "application/x-wordperfect" to "wpd",
            "application/x-hwp" to "hwp",
            "application/haansofthwp" to "hwp",
            "application/vnd.hancom.hwp" to "hwp",
            "application/hwp+zip" to "hwpx",
            "application/vnd.hancom.hwpx" to "hwpx",
            "application/x-dbf" to "dbf",
            "application/x-123" to "wk1",
            "application/vnd.lotus-1-2-3" to "wks",
            "application/x-sylk" to "slk",
            "application/x-dif" to "dif",
            "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet" to "xlsx",
            "application/vnd.openxmlformats-officedocument.spreadsheetml.template" to "xltx",
            "application/vnd.ms-excel.sheet.macroenabled.12" to "xlsm",
            "application/vnd.ms-excel.template.macroenabled.12" to "xltm",
            "application/vnd.oasis.opendocument.spreadsheet" to "ods",
            "application/vnd.oasis.opendocument.spreadsheet-template" to "ots",
            "application/vnd.ms-excel" to "xls",
            "application/excel" to "xls",
            "application/x-excel" to "xls",
            "application/x-msexcel" to "xls",
            "application/msexcel" to "xls",
            "application/wps-office.et" to "et",
            "application/wps-office.ett" to "ett",
            "application/wps-office.xls" to "xls",
            "application/wps-office.xlsx" to "xlsx",
            "application/vnd.openxmlformats-officedocument.wordprocessingml.document" to "docx",
            "application/vnd.openxmlformats-officedocument.wordprocessingml.template" to "dotx",
            "application/vnd.ms-word.document.macroenabled.12" to "docm",
            "application/vnd.ms-word.template.macroenabled.12" to "dotm",
            "application/vnd.oasis.opendocument.text" to "odt",
            "application/vnd.oasis.opendocument.text-template" to "ott",
            "application/vnd.openxmlformats-officedocument.presentationml.presentation" to "pptx",
            "application/vnd.openxmlformats-officedocument.presentationml.slideshow" to "ppsx",
            "application/vnd.openxmlformats-officedocument.presentationml.template" to "potx",
            "application/vnd.ms-powerpoint.presentation.macroenabled.12" to "pptm",
            "application/vnd.ms-powerpoint.slideshow.macroenabled.12" to "ppsm",
            "application/vnd.ms-powerpoint.template.macroenabled.12" to "potm",
            "application/vnd.oasis.opendocument.presentation" to "odp",
            "application/vnd.oasis.opendocument.presentation-template" to "otp",
            "application/vnd.ms-powerpoint" to "ppt",
            "application/wps-office.dps" to "dps",
            "application/wps-office.dpt" to "dpt",
            "application/wps-office.ppt" to "ppt",
            "application/wps-office.pptx" to "pptx",
            "application/rtf" to "rtf",
            "text/rtf" to "rtf",
            "application/msword" to "doc",
            "application/vnd.ms-works" to "wps",
            "application/wps-office.wps" to "wps",
            "application/wps-office.wpt" to "wpt",
            "application/wps-office.doc" to "doc",
            "application/wps-office.docx" to "docx",
            "text/csv" to "csv",
            "text/comma-separated-values" to "csv",
            "application/csv" to "csv",
            "text/tab-separated-values" to "tsv",
            "application/vnd.oasis.opendocument.text-flat-xml" to "fodt",
            "application/vnd.oasis.opendocument.spreadsheet-flat-xml" to "fods",
            "application/vnd.oasis.opendocument.presentation-flat-xml" to "fodp",
            "application/vnd.apple.pages" to "pages",
            "application/vnd.apple.numbers" to "numbers",
            "application/vnd.apple.keynote" to "key",
            "application/vnd.oasis.opendocument.graphics" to "odg",
            "application/vnd.oasis.opendocument.graphics-template" to "otg",
            "application/vnd.oasis.opendocument.graphics-flat-xml" to "fodg",
            "application/vnd.sun.xml.draw" to "sxd",
            "application/vnd.sun.xml.impress.template" to "sti",
            "application/vnd.sun.xml.draw.template" to "std",
            "application/vnd.ms-visio.drawing.macroenabled.12" to "vsdm",
            "application/vnd.ms-visio.template" to "vstx",
            "application/vnd.ms-visio.template.macroenabled.12" to "vstm",
            "application/vnd.ms-visio.drawing" to "vsdx",
            "application/vnd.sun.xml.impress" to "sxi",
            "application/vnd.sun.xml.calc" to "sxc",
            "application/vnd.ms-xpsdocument" to "xps",
            "application/oxps" to "oxps",
            "application/vnd.ms-excel.sheet.binary.macroenabled.12" to "xlsb",
            "application/zip" to "zip",
            "application/x-zip-compressed" to "zip",
            "application/gzip" to "gz",
            "application/x-gzip" to "gz",
            "application/x-tar" to "tar",
            "application/x-compressed-tar" to "tgz",
            "application/x-tgz" to "tgz",
            "application/tar+gzip" to "tgz",
        )
    }

    /**
     * Times Android stopped the app for memory since the last call, newest
     * first. An editor holding a large workbook can be killed without a
     * crash report; these let Crashlytics count them. The first call after
     * install only records where to start.
     */
    @TargetApi(Build.VERSION_CODES.R)
    private fun recentMemoryExits(): List<Map<String, Any?>> {
        val prefs = getSharedPreferences("dochelper_diagnostics", MODE_PRIVATE)
        val since = prefs.getLong("lastExitReported", 0L)
        val manager = getSystemService(ActivityManager::class.java) ?: return emptyList()
        val exits = try {
            manager.getHistoricalProcessExitReasons(packageName, 0, 16)
        } catch (e: Exception) {
            return emptyList()
        }
        val newest = exits.maxOfOrNull { it.timestamp } ?: since
        prefs.edit().putLong("lastExitReported", maxOf(since, newest)).apply()
        if (since == 0L) return emptyList()
        return exits
            .filter { it.timestamp > since }
            .mapNotNull { exit ->
                val reason = when (exit.reason) {
                    ApplicationExitInfo.REASON_LOW_MEMORY -> "low_memory"
                    ApplicationExitInfo.REASON_EXCESSIVE_RESOURCE_USAGE -> "excessive_resource_usage"
                    else -> return@mapNotNull null
                }
                mapOf(
                    "reason" to reason,
                    "timestamp" to exit.timestamp,
                    "pssKb" to exit.pss,
                    "rssKb" to exit.rss,
                    "foreground" to (exit.importance <= ActivityManager.RunningAppProcessInfo.IMPORTANCE_FOREGROUND),
                    "description" to exit.description,
                )
            }
    }

    override fun onDestroy() {
        pdfIo.shutdown()
        super.onDestroy()
    }
}
