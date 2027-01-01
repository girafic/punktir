package de.girafic.punktir

import android.annotation.SuppressLint
import android.app.Activity
import android.app.AlertDialog
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.net.Uri
import android.os.Message
import android.view.View
import android.view.ViewGroup
import android.view.inputmethod.InputMethodManager
import android.webkit.JavascriptInterface
import android.webkit.JsPromptResult
import android.webkit.JsResult
import android.webkit.RenderProcessGoneDetail
import android.webkit.URLUtil
import android.webkit.ValueCallback
import android.webkit.WebChromeClient
import android.webkit.WebResourceRequest
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.EditText
import android.widget.FrameLayout
import io.flutter.embedding.android.FlutterActivity
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import org.json.JSONObject

/**
 * Pages in the windows of plugins, counterpart of lib/ui/plugin_web_view.dart.
 *
 * They run in a process of their own and cannot reach anything in the app except the channel for
 * messages.
 */
class PluginPages(private val activity: Activity, private val messenger: BinaryMessenger) :
    PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    companion object {
        const val TYPE = "punktir/plugin_page"
        private const val REQUEST = 4712
    }

    /** Waits for the files that someone chooses for a page. */
    private var waiting: ValueCallback<Array<Uri>>? = null

    override fun create(context: Context, id: Int, args: Any?): PlatformView {
        val channel = MethodChannel(messenger, "$TYPE/$id")
        val options = args as? Map<*, *> ?: emptyMap<Any, Any>()
        return try {
            PluginPage(activity, context, channel, options, ::choose)
        } catch (_: RuntimeException) {
            // The system has no WebView, it is turned off, or it is being updated right now.
            val empty = View(context)
            empty.post { channel.invokeMethod("missing", null) }
            object : PlatformView {
                override fun getView() = empty
                override fun dispose() = Unit
            }
        }
    }

    private fun choose(intent: Intent, answer: ValueCallback<Array<Uri>>) {
        waiting?.onReceiveValue(null)
        waiting = answer
        try {
            @Suppress("DEPRECATION")
            activity.startActivityForResult(intent, REQUEST)
        } catch (_: ActivityNotFoundException) {
            waiting = null
            answer.onReceiveValue(null)
        }
    }

    /** `true` if the result belongs to a page. */
    fun onResult(request: Int, code: Int, data: Intent?): Boolean {
        if (request != REQUEST) return false
        val clip = data?.clipData
        val chosen = if (code == Activity.RESULT_OK && clip != null) {
            Array(clip.itemCount) { clip.getItemAt(it).uri }
        } else {
            WebChromeClient.FileChooserParams.parseResult(code, data)
        }
        waiting?.onReceiveValue(chosen)
        waiting = null
        return true
    }
}

@SuppressLint("SetJavaScriptEnabled", "JavascriptInterface")
private class PluginPage(
    private val activity: Activity,
    context: Context,
    private val channel: MethodChannel,
    options: Map<*, *>,
    private val choose: (Intent, ValueCallback<Array<Uri>>) -> Unit,
) : PlatformView {
    private val page = WebView(context)
    private val cancel = options["cancel"] as? String ?: "Cancel"
    private var isGone = false

    init {
        page.settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = true
            allowFileAccess = false
            allowContentAccess = false
            // Otherwise the page would go there itself.
            setSupportMultipleWindows(true)
        }
        // The color of the window is there before the page.
        page.setBackgroundColor(Color.TRANSPARENT)
        page.webViewClient = Places()
        page.webChromeClient = Questions()
        // `assets/plugins/window.html` talks to it.
        page.addJavascriptInterface(Ear(), "punktir")
        if (options["downloads"] == true) {
            page.setDownloadListener { url, _, disposition, type, _ ->
                if (URLUtil.isNetworkUrl(url)) {
                    val name = URLUtil.guessFileName(url, disposition, type)
                    channel.invokeMethod("download", mapOf("url" to url, "name" to name))
                } else {
                    // Only the page itself can read what it has made.
                    run("download", JSONObject.quote(url))
                }
            }
        }
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                // The names belong to functions in the same file.
                "receive", "tint", "pasted" -> (call.arguments as? String)?.let { run(call.method, it) }
                "keyboard" -> returnKeyboard()
            }
            result.success(null)
        }
        page.loadDataWithBaseURL(
            options["base"] as? String, options["html"] as? String ?: "", "text/html", "utf-8", null,
        )
    }

    override fun getView(): View = page

    override fun dispose() {
        channel.setMethodCallHandler(null)
        if (!isGone) page.destroy()
    }

    /** [text] is JSON and therefore valid JavaScript too. */
    private fun run(function: String, text: String) {
        if (!isGone) page.evaluateJavascript("$function($text); undefined", null)
    }

    private fun returnKeyboard() {
        if (isGone || !page.hasFocus()) return
        page.clearFocus()
        val keyboard = activity.getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager
        keyboard.hideSoftInputFromWindow(page.windowToken, 0)
        // Otherwise shortcuts would go nowhere.
        activity.findViewById<View>(FlutterActivity.FLUTTER_VIEW_ID)?.requestFocus()
    }

    private fun openOutside(url: Uri) {
        if (URLUtil.isNetworkUrl("$url")) channel.invokeMethod("open", "$url")
    }

    private inner class Ear {
        @JavascriptInterface
        fun postMessage(text: String) {
            // This is not the thread of the interface.
            activity.runOnUiThread { channel.invokeMethod("message", text) }
        }
    }

    private inner class Places : WebViewClient() {
        private val schemes = setOf("http", "https", "about", "data", "blob")

        override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
            // Only the frame may go elsewhere, the shell stays.
            if (request.isForMainFrame) openOutside(request.url)
            return request.isForMainFrame || request.url.scheme !in schemes
        }

        /**
         * Android ends the process of a page when it needs the memory. Without an answer, it would
         * end the app too.
         */
        override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
            isGone = true
            (view.parent as? ViewGroup)?.removeView(view)
            view.destroy()
            channel.invokeMethod("gone", null)
            return true
        }
    }

    private inner class Questions : WebChromeClient() {
        override fun onJsAlert(view: WebView, url: String, message: String, result: JsResult): Boolean {
            ask(message, result::confirm)
            return true
        }

        override fun onJsConfirm(view: WebView, url: String, message: String, result: JsResult): Boolean {
            ask(message, result::confirm, result::cancel)
            return true
        }

        override fun onJsPrompt(
            view: WebView, url: String, message: String, proposal: String?, result: JsPromptResult,
        ): Boolean {
            val field = EditText(question().context).apply { setText(proposal); setSingleLine() }
            val side = (20 * activity.resources.displayMetrics.density).toInt()
            val frame = FrameLayout(activity).apply { setPadding(side, 0, side, 0); addView(field) }
            ask(message, { result.confirm("${field.text}") }, result::cancel, frame)
            return true
        }

        private fun question() = AlertDialog.Builder(activity)

        /** Without [no], there is nothing to decide. */
        private fun ask(message: String, yes: () -> Unit, no: (() -> Unit)? = null, field: View? = null) {
            var isAnswered = false
            val dialog = question()
                .setMessage(message)
                .setPositiveButton(android.R.string.ok) { _, _ -> isAnswered = true; yes() }
                // The page waits for an answer in any case.
                .setOnDismissListener { if (!isAnswered) (no ?: yes)() }
            if (no != null) dialog.setNegativeButton(cancel, null)
            if (field != null) dialog.setView(field)
            dialog.show()
        }

        override fun onShowFileChooser(
            view: WebView, answer: ValueCallback<Array<Uri>>, wishes: FileChooserParams,
        ): Boolean {
            val intent = wishes.createIntent()
            if (wishes.mode == FileChooserParams.MODE_OPEN_MULTIPLE) {
                intent.putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
            }
            choose(intent, answer)
            return true
        }

        /** A link for a new window. Android only tells its address to another page. */
        override fun onCreateWindow(
            view: WebView, isDialog: Boolean, isUserGesture: Boolean, result: Message,
        ): Boolean {
            val other = WebView(activity)
            other.webViewClient = object : WebViewClient() {
                override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
                    openOutside(request.url)
                    other.post { other.destroy() }
                    return true
                }
            }
            (result.obj as WebView.WebViewTransport).webView = other
            result.sendToTarget()
            return true
        }
    }
}
