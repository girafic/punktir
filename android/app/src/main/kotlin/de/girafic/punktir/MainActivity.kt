package de.girafic.punktir

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException

class MainActivity : FlutterActivity() {
    private val documents = DocumentBridge(this)
    private var pages: PluginPages? = null

    private val clipboard
        get() = getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Counterpart of lib/platform/image_clipboard.dart and text_clipboard.dart.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "punktir/clipboard")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "write" -> result.success(writeImage(call.argument<ByteArray>("png")))
                    "read" -> result.success(readImage())
                    "writeText" ->
                        result.success(writeText(call.argument("text"), call.argument("html")))
                    "readText" -> result.success(readText())
                    else -> result.notImplemented()
                }
            }
        documents.attach(MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "punktir/documents"))
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "punktir/update")
            .setMethodCallHandler(UpdateBridge(this))
        pages = PluginPages(this, flutterEngine.dartExecutor.binaryMessenger).also {
            flutterEngine.platformViewsController.registry.registerViewFactory(PluginPages.TYPE, it)
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Whoever comes back from the list of recent apps does not want the file from back then.
        val isBack = savedInstanceState != null ||
            intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0
        if (!isBack) documents.receive(intent)
    }

    /** The app is running already, there is only one of it. */
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        documents.receive(intent)
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        val isTaken = documents.onResult(requestCode, resultCode, data) ||
            pages?.onResult(requestCode, resultCode, data) == true
        if (!isTaken) {
            @Suppress("DEPRECATION")
            super.onActivityResult(requestCode, resultCode, data)
        }
    }

    override fun onDestroy() {
        documents.close()
        super.onDestroy()
    }

    private fun writeText(text: String?, html: String?): Boolean {
        if (text == null || html == null) return false
        return try {
            clipboard.setPrimaryClip(ClipData.newHtmlText("Text", text, html))
            true
        } catch (_: RuntimeException) {
            // More than about one megabyte does not fit. Then the words alone have to do.
            false
        }
    }

    /** Nothing if it is not text. Flutter knows what else there can be. */
    private fun readText(): Map<String, String>? {
        val clip = clipboard.primaryClip?.takeIf { it.itemCount > 0 } ?: return null
        val item = clip.getItemAt(0)
        val text = item.text ?: return null
        return mapOf("text" to text.toString(), "html" to item.htmlText.orEmpty())
    }

    /** Android's clipboard only takes references. Other programs get the image from [ClipImages]. */
    private fun writeImage(png: ByteArray?): Boolean {
        if (png == null) return false
        return try {
            val folder = ClipImages.folder(this)
            folder.deleteRecursively()
            folder.mkdirs()
            val name = "${System.currentTimeMillis()}.png"
            File(folder, name).writeBytes(png)
            val uri = Uri.parse("content://$packageName.images/$name")
            clipboard.setPrimaryClip(ClipData.newUri(contentResolver, "Image", uri))
            true
        } catch (_: IOException) {
            false
        }
    }

    private fun readImage(): ByteArray? {
        val clip = clipboard.primaryClip ?: return null
        val uri = (0 until clip.itemCount)
            .mapNotNull { clip.getItemAt(it).uri }
            .firstOrNull { contentResolver.getType(it)?.startsWith("image/") == true }
            ?: return null
        return try {
            contentResolver.openInputStream(uri)?.use { it.readBytes() }
        } catch (_: IOException) {
            null
        } catch (_: SecurityException) {
            null
        }
    }
}
