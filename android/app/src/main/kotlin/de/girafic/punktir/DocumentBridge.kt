package de.girafic.punktir

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import android.webkit.MimeTypeMap
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.FileNotFoundException
import java.util.concurrent.Executors

/**
 * Files from the device or a cloud storage. They stay where they are, so saving writes there too.
 *
 * The counterpart is lib/platform/documents.dart. A location is the address of the file, followed
 * by its folder and name, which the address does not always tell:
 * `content://…/document/33#/Download/Home.penpot`.
 */
class DocumentBridge(private val activity: Activity) : MethodChannel.MethodCallHandler {
    private companion object {
        const val REQUEST = 4711
        const val ACCESS =
            Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
    }

    private val resolver
        get() = activity.contentResolver

    // One after the other, and never on the thread that draws.
    private val worker = Executors.newSingleThreadExecutor()

    /** Waits for what is chosen in the dialog of the system, `null` when canceled. */
    private var waiting: ((Intent?) -> Unit)? = null

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "pick" -> ask(pickIntent(call.argument<Boolean>("multiple") == true), result) { data ->
                val clip = data?.clipData
                val chosen = if (clip != null) {
                    (0 until clip.itemCount).map { clip.getItemAt(it).uri }
                } else {
                    listOfNotNull(data?.data)
                }
                work(result) { chosen.map { keep(it, data); locationOf(it) } }
            }
            "save" -> {
                val name = call.argument<String>("name")!!
                val bytes = call.argument<ByteArray>("bytes")!!
                ask(saveIntent(name), result) { data ->
                    val uri = data?.data
                    work(result) {
                        if (uri == null) return@work null
                        keep(uri, data)
                        write(uri, bytes)
                        locationOf(uri)
                    }
                }
            }
            "read" -> {
                val uri = uriOf(call.arguments as String)
                work(result) { open(resolver.openInputStream(uri)).use { it.readBytes() } }
            }
            "write" -> {
                val uri = uriOf(call.argument<String>("path")!!)
                val bytes = call.argument<ByteArray>("bytes")!!
                work(result) { write(uri, bytes) }
            }
            else -> result.notImplemented()
        }
    }

    /** `true` if the result belongs to a dialog from here. */
    fun onResult(request: Int, code: Int, data: Intent?): Boolean {
        if (request != REQUEST) return false
        val next = waiting
        waiting = null
        next?.invoke(if (code == Activity.RESULT_OK) data else null)
        return true
    }

    fun close() = worker.shutdown()

    private fun pickIntent(multiple: Boolean) = Intent(Intent.ACTION_OPEN_DOCUMENT)
        .addCategory(Intent.CATEGORY_OPENABLE)
        // Android does not know the type of .penpot files. The reader checks the content anyway.
        .setType("*/*")
        .putExtra(Intent.EXTRA_ALLOW_MULTIPLE, multiple)

    private fun saveIntent(name: String): Intent {
        val ending = name.substringAfterLast('.', "").lowercase()
        // With a type that does not match the ending, Android would add another one.
        val type = MimeTypeMap.getSingleton().getMimeTypeFromExtension(ending)
        return Intent(Intent.ACTION_CREATE_DOCUMENT)
            .addCategory(Intent.CATEGORY_OPENABLE)
            .setType(type ?: "application/octet-stream")
            .putExtra(Intent.EXTRA_TITLE, name)
    }

    private fun ask(intent: Intent, result: MethodChannel.Result, then: (Intent?) -> Unit) {
        waiting?.invoke(null)
        waiting = then
        try {
            @Suppress("DEPRECATION")
            activity.startActivityForResult(intent.addFlags(ACCESS), REQUEST)
        } catch (error: ActivityNotFoundException) {
            waiting = null
            result.error("failed", error.message, null)
        }
    }

    private fun work(result: MethodChannel.Result, action: () -> Any?) = worker.execute {
        val answer: () -> Unit = try {
            val value = action().takeUnless { it == Unit }
            ({ result.success(value) })
        } catch (error: FileNotFoundException) {
            ({ result.error("gone", error.message, null) })
        } catch (error: Exception) {
            // Whatever the app behind the location throws.
            ({ result.error("failed", error.message, null) })
        }
        activity.runOnUiThread(answer)
    }

    /** Keeps the access after a restart too. Not every app that has files allows it. */
    private fun keep(uri: Uri, data: Intent?) {
        try {
            resolver.takePersistableUriPermission(uri, (data?.flags ?: 0) and ACCESS)
        } catch (_: SecurityException) {
        } catch (_: IllegalArgumentException) {
        }
    }

    private fun write(uri: Uri, bytes: ByteArray) {
        // Without the t, the end of a longer file would stay.
        open(resolver.openOutputStream(uri, "wt")).use { it.write(bytes) }
    }

    private fun <T : Any> open(stream: T?): T = stream ?: throw FileNotFoundException()

    private fun uriOf(location: String) = Uri.parse(location.substringBefore("#/"))

    private fun locationOf(uri: Uri): String {
        val name = resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
            ?.use { if (it.moveToFirst()) it.getString(0) else null }
            ?: uri.lastPathSegment.orEmpty()
        // Mostly like `primary:Download/Home.penpot`, but it may be just a number.
        val folder = DocumentsContract.getDocumentId(uri)
            .substringAfter(':')
            .split('/')
            .dropLast(1)
            .lastOrNull { it.isNotEmpty() }
        return listOfNotNull("$uri#", folder, name.replace('/', '-')).joinToString("/")
    }
}
