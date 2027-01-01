package de.girafic.punktir

import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.database.Cursor
import android.database.MatrixCursor
import android.net.Uri
import android.os.ParcelFileDescriptor
import android.provider.OpenableColumns
import java.io.File
import java.io.FileNotFoundException

/** Hands the image copied last to the program it is pasted into. */
class ClipImages : FolderProvider("image/png") {
    companion object {
        fun folder(context: Context) = File(context.cacheDir, "clipboard")
    }

    override fun folder(): File = folder(context!!)
}

/** Hands a new version to the system, which installs it. */
class UpdateFiles : FolderProvider(TYPE) {
    companion object {
        const val TYPE = "application/vnd.android.package-archive"
    }

    /** As in lib/platform/file_updater.dart. */
    override fun folder() = File(context!!.cacheDir, "updates")
}

/** Lets other programs read files of this app, if it gives them the address. */
abstract class FolderProvider(private val type: String) : ContentProvider() {
    abstract fun folder(): File

    private fun fileFor(uri: Uri): File {
        // Only names from the folder itself, no paths leading out.
        return folder().listFiles()?.firstOrNull { it.name == uri.lastPathSegment }
            ?: throw FileNotFoundException("$uri")
    }

    override fun onCreate() = true

    override fun getType(uri: Uri) = type

    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor =
        ParcelFileDescriptor.open(fileFor(uri), ParcelFileDescriptor.MODE_READ_ONLY)

    override fun query(
        uri: Uri,
        projection: Array<out String>?,
        selection: String?,
        selectionArgs: Array<out String>?,
        sortOrder: String?,
    ): Cursor {
        val file = fileFor(uri)
        return MatrixCursor(arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE)).apply {
            addRow(arrayOf<Any>(file.name, file.length()))
        }
    }

    override fun insert(uri: Uri, values: ContentValues?): Uri? = null

    override fun update(
        uri: Uri,
        values: ContentValues?,
        selection: String?,
        selectionArgs: Array<out String>?,
    ) = 0

    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?) = 0
}
