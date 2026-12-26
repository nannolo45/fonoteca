package io.github.nannolo45.fonoteca

import android.content.ContentResolver
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.ParcelFileDescriptor
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document
import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.FileInputStream
import java.io.FileNotFoundException
import java.io.IOException
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/**
 * Lists and reads folders that other apps share through Android's folder
 * picker, such as a NAS opened in a file manager. They have no file path, only
 * content:// addresses.
 */
class SharedFolders private constructor(private val resolver: ContentResolver) {
    companion object {
        private var instance: SharedFolders? = null

        @Synchronized
        fun attach(messenger: BinaryMessenger, context: Context) {
            val folders = instance ?: SharedFolders(context.contentResolver).also { instance = it }
            MethodChannel(messenger, "fonoteca/shared_folders").setMethodCallHandler { call, result ->
                folders.workers.execute {
                    try {
                        val tree = Uri.parse(call.argument<String>("tree")!!)
                        when (call.method) {
                            "root" -> result.success(folders.root(tree))
                            "list" -> result.success(folders.list(tree, call.argument<String>("id")!!))
                            "read" -> result.success(
                                folders.read(
                                    DocumentsContract.buildDocumentUriUsingTree(tree, call.argument<String>("id")!!),
                                    call.argument<Number>("offset")!!.toLong(),
                                    call.argument<Number>("length")!!.toInt(),
                                ),
                            )
                            else -> result.notImplemented()
                        }
                    } catch (e: SecurityException) {
                        Log.w("SharedFolders", "${call.method} was denied", e)
                        result.error("denied", e.message, null)
                    } catch (e: FileNotFoundException) {
                        Log.w("SharedFolders", "${call.method} found nothing", e)
                        result.error("missing", e.message, null)
                    } catch (e: Exception) {
                        // Other apps can fail in any way they like.
                        Log.w("SharedFolders", "${call.method} failed", e)
                        result.error("failed", "${e.javaClass.simpleName}: ${e.message}", null)
                    }
                }
            }
        }
    }

    private val workers = Executors.newFixedThreadPool(8)
    private val sweeper = Executors.newSingleThreadScheduledExecutor()

    init {
        sweeper.scheduleWithFixedDelay({ closeIdle() }, 30, 30, TimeUnit.SECONDS)
    }

    /** Keeps the permission across restarts and says what was picked. */
    private fun root(tree: Uri): Map<String, Any?> {
        resolver.takePersistableUriPermission(tree, Intent.FLAG_GRANT_READ_URI_PERMISSION)
        val id = DocumentsContract.getTreeDocumentId(tree)
        var name: String? = null
        try {
            resolver.query(
                DocumentsContract.buildDocumentUriUsingTree(tree, id),
                arrayOf(Document.COLUMN_DISPLAY_NAME), null, null, null,
            )?.use { if (it.moveToFirst()) name = it.getString(0) }
        } catch (e: Exception) {
            // Only the name is lost.
        }
        return mapOf("id" to id, "name" to name)
    }

    /** One row per child: id, name, is a folder, size, modified in milliseconds. */
    private fun list(tree: Uri, id: String): List<List<Any?>> {
        val uri = DocumentsContract.buildChildDocumentsUriUsingTree(tree, id)
        val columns = arrayOf(
            Document.COLUMN_DOCUMENT_ID, Document.COLUMN_DISPLAY_NAME, Document.COLUMN_MIME_TYPE,
            Document.COLUMN_SIZE, Document.COLUMN_LAST_MODIFIED,
        )
        val giveUp = System.nanoTime() + TimeUnit.SECONDS.toNanos(40)
        while (true) {
            val cursor = resolver.query(uri, columns, null, null, null) ?: throw IOException("No answer")
            cursor.use {
                val error = it.extras?.getString(DocumentsContract.EXTRA_ERROR)
                if (error != null) throw IOException(error)
                // Network folders may answer at once with a partial list and
                // fill it in while loading.
                if (it.extras?.getBoolean(DocumentsContract.EXTRA_LOADING) != true) {
                    // Apps may leave out columns they do not know.
                    val at = columns.map { c -> it.getColumnIndex(c) }
                    val rows = ArrayList<List<Any?>>(it.count)
                    while (it.moveToNext()) {
                        val child = if (at[0] < 0) null else it.getString(at[0])
                        val name = if (at[1] < 0) null else it.getString(at[1])
                        if (child == null || name == null) continue
                        rows.add(
                            listOf(
                                child,
                                name,
                                at[2] >= 0 && it.getString(at[2]) == Document.MIME_TYPE_DIR,
                                if (at[3] < 0 || it.isNull(at[3])) 0L else it.getLong(at[3]),
                                if (at[4] < 0 || it.isNull(at[4])) 0L else it.getLong(at[4]),
                            ),
                        )
                    }
                    return rows
                }
            }
            if (System.nanoTime() > giveUp) throw IOException("The folder took too long to load")
            Thread.sleep(250)
        }
    }

    // ------------------------------------------------------------ Reading

    private inner class Open(val uri: Uri) {
        private val file: ParcelFileDescriptor =
            resolver.openFileDescriptor(uri, "r") ?: throw FileNotFoundException("No answer for $uri")
        private val input = FileInputStream(file.fileDescriptor)

        /** Some apps can only send a file from start to end. */
        private val seekable = try {
            Os.lseek(file.fileDescriptor, 0, OsConstants.SEEK_CUR)
            true
        } catch (e: ErrnoException) {
            false
        }
        private var position = 0L

        @Volatile var used = System.nanoTime()

        /** False when [offset] was already passed and cannot be reached again. */
        fun reaches(offset: Long) = seekable || offset >= position

        fun read(offset: Long, length: Int): ByteArray {
            val out = ByteArray(length)
            var filled = 0
            if (seekable) {
                while (filled < length) {
                    val n = try {
                        Os.pread(file.fileDescriptor, out, filled, length - filled, offset + filled)
                    } catch (e: ErrnoException) {
                        throw IOException(e.message, e)
                    }
                    if (n <= 0) break
                    filled += n
                }
            } else {
                val scratch = ByteArray(64 * 1024)
                while (position < offset) {
                    val n = input.read(scratch, 0, minOf(scratch.size.toLong(), offset - position).toInt())
                    if (n < 0) return ByteArray(0)
                    position += n
                }
                while (filled < length) {
                    val n = input.read(out, filled, length - filled)
                    if (n < 0) break
                    filled += n
                    position += n
                }
            }
            used = System.nanoTime()
            return if (filled == length) out else out.copyOf(filled)
        }

        fun close() {
            try {
                file.close()
            } catch (e: IOException) {
                // The other app is gone.
            }
        }
    }

    /** Files at rest. One in use is taken out, so each has a single reader. */
    private val idle = ArrayList<Open>()

    private fun read(uri: Uri, offset: Long, length: Int): ByteArray {
        val waiting = synchronized(idle) {
            val i = idle.indexOfFirst { it.uri == uri && it.reaches(offset) }
            if (i < 0) null else idle.removeAt(i)
        }
        val open = waiting ?: Open(uri)
        val bytes = try {
            open.read(offset, length)
        } catch (e: Exception) {
            open.close()
            // Opening a file takes long, so it stays open between reads; the
            // connection behind it may have dropped in the meantime.
            if (waiting == null) throw e
            return read(uri, offset, length)
        }
        val extra = synchronized(idle) {
            idle.add(open)
            if (idle.size > 12) idle.removeAt(0) else null
        }
        extra?.close()
        return bytes
    }

    private fun closeIdle() {
        val before = System.nanoTime() - TimeUnit.SECONDS.toNanos(60)
        val old = synchronized(idle) {
            val found = idle.filter { it.used < before }
            idle.removeAll(found)
            found
        }
        old.forEach { it.close() }
    }
}
