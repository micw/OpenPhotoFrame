package io.github.micw.openphotoframe

import android.annotation.SuppressLint
import android.app.Activity
import android.content.Context
import android.graphics.Color
import android.os.Build
import android.view.View
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.FrameLayout
import androidx.webkit.JavaScriptReplyProxy
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory

internal class SettingsPageFactory(
    private val activity: Activity,
    private val messenger: BinaryMessenger,
) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView =
        SettingsPageView(activity, messenger, viewId, args as Map<*, *>)
}

/**
 * Shows the bundled settings page. Every request is answered from the files that
 * Dart passed in, so nothing is loaded from the network. Dart decides what each
 * message from the page may do.
 */
internal class SettingsPageView(
    private val activity: Activity,
    messenger: BinaryMessenger,
    viewId: Int,
    args: Map<*, *>,
) : PlatformView, MethodChannel.MethodCallHandler {
    private companion object {
        // Google reserves this domain for content inside apps.
        const val HOST = "appassets.androidplatform.net"
        const val ORIGIN = "https://$HOST"
    }

    private val files = args["files"] as Map<*, *>
    private val policy = args["policy"] as String
    private val container = FrameLayout(activity).apply { setBackgroundColor(Color.rgb(17, 17, 17)) }
    private val channel = MethodChannel(messenger, "openphotoframe/settings_page_$viewId")
    private var browser: WebView? = null
    private var page: JavaScriptReplyProxy? = null

    init {
        channel.setMethodCallHandler(this)
    }

    override fun getView(): View = container

    override fun dispose() {
        channel.setMethodCallHandler(null)
        closeBrowser()
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "start" -> try {
                start()
                result.success(null)
            } catch (error: RuntimeException) { // Includes a missing or disabled WebView.
                closeBrowser()
                result.error("unavailable", error.message, null)
            }
            "send" -> {
                page?.postMessage(call.arguments as String)
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    @SuppressLint("SetJavaScriptEnabled", "RequiresFeature")
    private fun start() {
        val view = WebView(activity)
        browser = view
        // Without this feature the app cannot tell which page sent a message.
        check(WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER)) {
            "This WebView is too old"
        }
        view.setBackgroundColor(Color.TRANSPARENT)
        view.settings.apply {
            javaScriptEnabled = true
            allowFileAccess = false
            allowContentAccess = false
            setGeolocationEnabled(false)
        }
        if (Build.VERSION.SDK_INT >= 26) {
            view.importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
        }
        view.webViewClient = Client()
        WebViewCompat.addWebMessageListener(view, "openPhotoFrame", setOf(ORIGIN)) {
                _, message, origin, isMainFrame, reply ->
            val text = message.data
            if (isMainFrame && origin.toString() == ORIGIN && text != null) {
                page = reply
                receive(text, reply)
            }
        }
        container.addView(view, FrameLayout.LayoutParams(-1, -1))
        view.loadUrl("$ORIGIN/")
    }

    private fun receive(message: String, reply: JavaScriptReplyProxy) {
        channel.invokeMethod("message", message, object : MethodChannel.Result {
            override fun success(result: Any?) {
                // The page can be gone by the time Dart answers.
                if (browser != null && result is String) reply.postMessage(result)
            }

            override fun error(code: String, message: String?, details: Any?) = Unit

            override fun notImplemented() = Unit
        })
    }

    private fun closeBrowser() {
        page = null
        browser?.let {
            container.removeView(it)
            it.destroy()
        }
        browser = null
    }

    private inner class Client : WebViewClient() {
        override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest) = true

        override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse {
            val url = request.url
            val file = if (url.scheme == "https" && url.authority == HOST && request.method == "GET") {
                files[url.path] as? Map<*, *>
            } else {
                null
            }
            val headers = mapOf(
                "Content-Security-Policy" to policy,
                "X-Content-Type-Options" to "nosniff",
                "Cache-Control" to "no-store",
            )
            if (file == null) {
                return WebResourceResponse("text/plain", "utf-8", 404, "Not Found", headers, "".byteInputStream())
            }
            return WebResourceResponse(
                file["type"] as String, "utf-8", 200, "OK", headers, (file["body"] as String).byteInputStream(),
            )
        }

        override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
            closeBrowser()
            channel.invokeMethod("failed", null)
            return true
        }
    }
}
