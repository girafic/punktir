package de.girafic.punktir

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.ClipData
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
 * Files from the device, a cloud storage or another app. They stay where they are, so saving writes
 * there too.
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

    private var channel: MethodChannel? = null

    /** What other apps have handed over, until the interface is ready for it. */
    private var early: MutableList<String>? = mutableListOf()

    fun attach(channel: MethodChannel) {
        this.channel = channel
        channel.setMethodCallHandler(this)
    }

    /** Someone has opened files with this app elsewhere, or shared them with it. */
    fun receive(intent: Intent) {
        // Apps only reach the files of others through such addresses. And this one shall not open
        // its own data because someone else says so.
        val uris = urisOf(intent)
            .filter { it.scheme == "content" && it.authority?.startsWith(activity.packageName) != true }
        if (uris.isEmpty()) return
        worker.execute {
            val locations = uris.map { keep(it, intent); locationOf(it) }
            activity.runOnUiThread {
                early?.addAll(locations) ?: channel?.invokeMethod("files", locations)
            }
        }
    }

    private fun urisOf(intent: Intent): List<Uri> = when (intent.action) {
        Intent.ACTION_VIEW, Intent.ACTION_EDIT -> listOfNotNull(intent.data)
        Intent.ACTION_SEND, Intent.ACTION_SEND_MULTIPLE ->
            intent.clipData?.let { urisIn(it) } ?: streamsOf(intent)
        else -> emptyList()
    }

    private fun urisIn(clip: ClipData) =
        (0 until clip.itemCount).mapNotNull { clip.getItemAt(it).uri }

    @Suppress("DEPRECATION")
    private fun streamsOf(intent: Intent): List<Uri> = try {
        if (intent.action == Intent.ACTION_SEND) {
            listOfNotNull(intent.getParcelableExtra(Intent.EXTRA_STREAM) as? Uri)
        } else {
            intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM).orEmpty()
        }
    } catch (_: RuntimeException) {
        // Another app can put anything in there.
        emptyList()
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "ready" -> {
                result.success(early.orEmpty())
                early = null
            }
            "pick" -> ask(pickIntent(call.argument<Boolean>("multiple") == true), result) { data ->
                val chosen = data?.clipData?.let { urisIn(it) } ?: listOfNotNull(data?.data)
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
            "lasts" -> {
                val uri = uriOf(call.arguments as String)
                work(result) {
                    resolver.persistedUriPermissions.any { it.uri == uri && it.isReadPermission }
                }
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

    private fun locationOf(uri: Uri) =
        listOfNotNull("$uri#", folderOf(uri), nameOf(uri).replace('/', '-')).joinToString("/")

    private fun nameOf(uri: Uri): String {
        val name = try {
            resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
                ?.use { if (it.moveToFirst()) it.getString(0) else null }
        } catch (_: RuntimeException) {
            // Not every app has an answer. Reading the file shows whether it is there.
            null
        }
        return name ?: uri.lastPathSegment.orEmpty()
    }

    private fun folderOf(uri: Uri): String? {
        val id = try {
            DocumentsContract.getDocumentId(uri)
        } catch (_: IllegalArgumentException) {
            // An attachment, for example.
            return null
        }
        // Mostly like `primary:Download/Home.penpot`, but it may be just a number.
        return id.substringAfter(':').split('/').dropLast(1).lastOrNull { it.isNotEmpty() }
    }
}
