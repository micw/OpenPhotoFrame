package io.github.micw.openphotoframe

import android.app.Activity
import android.app.Dialog
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.view.View
import android.view.WindowManager
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebResourceRequest
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.Button
import android.widget.LinearLayout
import android.widget.Toast
import io.flutter.FlutterInjector

/** Disposable fixture editor. No network, storage, settings API or JavaScript bridge. */
internal class AlbumPreviewDialog(private val activity: Activity) {
    fun show() {
        val dialog = Dialog(activity, android.R.style.Theme_Material_NoActionBar)
        val layout = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
        val handler = Handler(Looper.getMainLooper())
        val fail = Runnable {
            if (dialog.isShowing) {
                dialog.dismiss()
                Toast.makeText(activity, "Album preview unavailable. Native settings are still available.", Toast.LENGTH_LONG).show()
            }
        }
        var browser: WebView? = null
        dialog.setOnDismissListener {
            handler.removeCallbacks(fail)
            browser?.let { layout.removeView(it); it.destroy() }
            browser = null
        }
        layout.addView(Button(activity).apply {
            text = "Back to settings"
            setOnClickListener { dialog.dismiss() }
        })
        dialog.setContentView(layout)
        dialog.window?.setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE)
        dialog.show()
        try {
            val asset = FlutterInjector.instance().flutterLoader()
                .getLookupKeyForAsset("assets/settings/album_preview.html")
            val html = activity.assets.open(asset).bufferedReader().use { it.readText() }
            val view = WebView(activity)
            browser = view
            view.settings.apply {
                javaScriptEnabled = true
                blockNetworkLoads = true
                allowFileAccess = false
                allowContentAccess = false
                domStorageEnabled = false
                saveFormData = false
            }
            if (Build.VERSION.SDK_INT >= 26) view.importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
            view.webViewClient = object : WebViewClient() {
                override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest) = true
                override fun onPageFinished(view: WebView, url: String) {
                    if (browser !== view) return
                    view.evaluateJavascript("window.albumPreviewReady === true") { ready ->
                        if (browser === view && ready == "true") handler.removeCallbacks(fail)
                    }
                }
                override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
                    fail.run()
                    return true
                }
            }
            layout.addView(view, LinearLayout.LayoutParams(-1, 0, 1f))
            handler.postDelayed(fail, 5000)
            view.loadDataWithBaseURL(null, html, "text/html", "UTF-8", null)
        } catch (_: RuntimeException) {
            fail.run() // Includes missing or disabled WebView provider.
        } catch (_: java.io.IOException) {
            fail.run()
        }
    }
}
