package dev.codexpad.app

import android.annotation.SuppressLint
import android.app.Activity
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Rect
import android.net.Uri
import android.os.*
import android.view.*
import android.webkit.*
import android.widget.FrameLayout
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.*
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID

/** Native tabs outlive panel layout changes, but browser grants never do. */
class Browser(private val activity: Activity, engine: FlutterEngine, private val previewUrl: () -> String?) {
    private class Tab(val id: Int, val web: WebView,val preview:String?=null) {
        var address = ""
        var title = ""
        var error = ""
        var scriptError = ""
        var finished = false
        var progress = 100
        var allowed = false
    }
    private val channel = MethodChannel(engine.dartExecutor.binaryMessenger, "pad/browser")
    private val ui = Handler(Looper.getMainLooper())
    private val pages = mutableListOf<Tab>()
    private var selected = 0
    private var next = 0
    private var dock: Dock? = null
    private var evaluating = false
    private var disposed = false
    private var generation = 0L
    private var snapshotKey: String? = null
    private val current: Tab get() = pages.first { it.id == selected }

    init {
        engine.platformViewsController.registry.registerViewFactory("pad/browser/view",
            object : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
                override fun create(context: Context, viewId: Int, args: Any?): PlatformView = Dock(context)
            })
        channel.setMethodCallHandler { call, result ->
            try { handle(call, result) }
            catch (e: Exception) { result.error("BROWSER", e.message ?: "网页操作失败", null) }
        }
        engine.addEngineLifecycleListener(object : FlutterEngine.EngineLifecycleListener {
            override fun onPreEngineRestart() { revoke() }
            override fun onEngineWillDestroy() {
                disposed = true
                channel.setMethodCallHandler(null)
                pages.toList().forEach { destroy(it) }
                pages.clear()
            }
        })
    }

    private inner class Dock(context: Context) : PlatformView {
        val frame = object : FrameLayout(context) {
            override fun onWindowFocusChanged(hasFocus: Boolean) {
                super.onWindowFocusChanged(hasFocus)
                if (!hasFocus && dock === this@Dock) revoke()
            }
            override fun onWindowVisibilityChanged(visibility: Int) {
                super.onWindowVisibilityChanged(visibility)
                if (visibility != VISIBLE && dock === this@Dock) revoke()
            }
        }
        init {
            dock = this
            if (pages.isEmpty()) createPage() else mount()
            publish()
        }
        override fun getView(): View = frame
        override fun dispose() {
            frame.removeAllViews()
            if (dock === this) {
                dock = null
                revoke()
                pages.forEach { it.web.onPause() }
            }
        }
    }

    private fun invalidateSnapshot() { generation++; snapshotKey = null }
    private fun revoke() {
        invalidateSnapshot()
        if (pages.any { it.allowed }) {
            pages.forEach { it.allowed = false }
            publish()
        }
    }
    private fun visible(): Boolean {
        val frame = dock?.frame ?: return false
        val r = Rect()
        return frame.isShown && frame.hasWindowFocus() && frame.getGlobalVisibleRect(r) &&
            r.width() > 4 && r.height() > 4 && !activity.isFinishing && !activity.isDestroyed
    }

    private fun mount() {
        invalidateSnapshot()
        val frame = dock?.frame ?: return
        frame.removeAllViews()
        pages.filter { it.id != selected }.forEach { it.web.onPause() }
        val web = current.web
        (web.parent as? ViewGroup)?.removeView(web)
        frame.addView(web, -1, -1)
        web.onResume()
    }
    private fun destroy(page: Tab) {
        (page.web.parent as? ViewGroup)?.removeView(page.web)
        page.web.destroy()
    }
    private fun close(id: Int) {
        val i = pages.indexOfFirst { it.id == id }
        if (i < 0) return
        revoke()
        destroy(pages.removeAt(i))
        if (pages.isEmpty()) createPage()
        else if (selected == id) {
            selected = pages[minOf(i, pages.lastIndex)].id
            mount()
        }
        publish()
    }

    private fun validUrl(value: String): Boolean {
        if (value.length !in 1..8192 || value.any { it <= ' ' || it == '\\' }) return false
        val uri = Uri.parse(value)
        val h = uri.host?.lowercase() ?: return false
        if (uri.userInfo != null || h.isBlank() || uri.port > 65535) return false
        if (uri.scheme == "https") return true
        if (uri.scheme != "http") return false
        if (h in setOf("localhost", "[::1]", "::1")) return true
        val ip = h.split('.').map { it.toIntOrNull() ?: return false }
        return ip.size == 4 && ip.all { it in 0..255 } && (ip[0] == 127 || ip[0] == 10 ||
            (ip[0] == 192 && ip[1] == 168) || (ip[0] == 172 && ip[1] in 16..31))
    }

    @SuppressLint("SetJavaScriptEnabled", "ClickableViewAccessibility")
    private fun createPage(grant: Boolean = false,preview:String?=null): Tab {
        require(pages.size < 8) { "最多同时打开 8 个标签页" }
        val web = WebView(activity)
        val tab = Tab(++next, web,preview)
        tab.allowed = grant
        web.settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = preview==null
            if(preview!=null)cacheMode=WebSettings.LOAD_NO_CACHE
            allowFileAccess = false
            allowContentAccess = false
            javaScriptCanOpenWindowsAutomatically = false
            setSupportMultipleWindows(false)
            setSupportZoom(true)
            builtInZoomControls = true
            displayZoomControls = false
            mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
            mediaPlaybackRequiresUserGesture = true
            useWideViewPort = true
            loadWithOverviewMode = true
            if (Build.VERSION.SDK_INT >= 26) safeBrowsingEnabled = true
        }
        if (preview != null) {
            val origin = Uri.parse(preview).let { "${it.scheme}://${it.host}:${it.port}" }
            if (WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT)) {
                WebViewCompat.addDocumentStartJavaScript(web, previewErrorScript, setOf(origin))
            }
        }
        CookieManager.getInstance().setAcceptThirdPartyCookies(web, false)
        web.setOnTouchListener { _, e ->
            if (e.actionMasked == MotionEvent.ACTION_DOWN) revoke()
            false
        }
        web.setOnKeyListener { _, _, _ -> revoke(); false }
        web.webChromeClient = object : WebChromeClient() {
            override fun onReceivedTitle(view: WebView, title: String?) {
                tab.title = title.orEmpty().take(120)
                publish()
            }
            override fun onProgressChanged(view: WebView, newProgress: Int) {
                tab.progress = newProgress
                if (selected == tab.id) publish()
            }
            override fun onConsoleMessage(message: ConsoleMessage): Boolean {
                if (tab.preview != null && message.messageLevel() == ConsoleMessage.MessageLevel.ERROR) {
                    val text = message.message().trim().take(320)
                    if (text.isNotEmpty()) {
                        val normalized = text.removePrefix("预览脚本异常：").trim()
                        val exists = tab.scriptError.lineSequence()
                            .any { it.removePrefix("预览脚本异常：").trim() == normalized }
                        if (!exists) {
                            tab.scriptError = (if (tab.scriptError.isEmpty()) text else tab.scriptError + "\n" + text).take(900)
                            publish()
                        }
                    }
                }
                return true
            }
        }
        web.webViewClient = object : WebViewClient() {
            private fun local(url:String):Boolean {
                val entry=tab.preview ?: return true
                return entry==previewUrl() && url.startsWith(entry.substringBeforeLast('/')+"/")
            }
            override fun shouldInterceptRequest(view:WebView,request:WebResourceRequest):WebResourceResponse? {
                if(tab.preview!=null && !local(request.url.toString()))
                    return WebResourceResponse("text/plain","utf-8",403,"Blocked",emptyMap(),java.io.ByteArrayInputStream(byteArrayOf()))
                return null
            }
            override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
                if(!local(request.url.toString()))return true
                if (!request.isForMainFrame || validUrl(request.url.toString())) return false
                tab.error = "已阻止非 HTTPS 或不受支持的链接"
                publish()
                return true
            }
            override fun onPageStarted(view: WebView, url: String?, icon: Bitmap?) {
                if (selected == tab.id) invalidateSnapshot()
                if (!validUrl(url.orEmpty()) || !local(url.orEmpty())) {
                    view.stopLoading()
                    tab.error = "此地址无法在浏览器中打开"
                    publish()
                    return
                }
                tab.finished=false
                tab.address = url.orEmpty()
                tab.error = ""
                tab.scriptError = ""
                publish()
            }
            override fun doUpdateVisitedHistory(view: WebView, url: String?, isReload: Boolean) {
                if (selected == tab.id) invalidateSnapshot()
                if (validUrl(url.orEmpty())) tab.address = url.orEmpty()
                publish()
            }
            override fun onPageFinished(view: WebView, url: String?) {
                tab.finished=url==tab.address && tab.error.isEmpty()
                tab.progress = 100
                publish()
            }
            override fun onReceivedHttpError(view: WebView, request: WebResourceRequest, response: WebResourceResponse) {
                if(request.isForMainFrame && tab.preview!=null) {
                    tab.error="本地预览 HTTP "+response.statusCode
                    publish()
                }
            }
            override fun onReceivedError(view: WebView, req: WebResourceRequest, error: WebResourceError) {
                if (!req.isForMainFrame) return
                tab.error = error.description.toString().take(160)
                tab.progress = 100
                publish()
            }
            override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
                if (!disposed) close(tab.id)
                return true
            }
        }
        pages.add(tab)
        selected = tab.id
        mount()
        return tab
    }

    private fun state(): Map<String, Any> {
        val t = current
        return mapOf(
            "tabs" to pages.map { mapOf("id" to it.id, "title" to it.title, "url" to it.address) },
            "id" to selected, "url" to t.address, "error" to t.error, "progress" to t.progress,
            "canBack" to t.web.canGoBack(), "canForward" to t.web.canGoForward(),
            "finished" to t.finished, "preview" to (t.preview!=null), "allowed" to t.allowed, "pending" to evaluating,
            "scriptError" to t.scriptError
        )
    }

    private fun publish() {
        if (!disposed && pages.isNotEmpty()) channel.invokeMethod("changed", state())
    }

    private fun Tab.summary() = JSONObject().put("id", id).put("title", title)
        .put("url", address.substringBefore('#').substringBefore('?')).put("active", selected == id)
        .put("loading", progress < 100).put("error", error)

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        val args = call.arguments as? Map<*, *> ?: emptyMap<String, Any>()
        val agent = call.method == "tool"
        val action = if (agent) args["action"]?.toString().orEmpty() else call.method
        if (action == "pause" && !agent) {
            revoke()
            result.success(null)
            return
        }
        if (pages.isEmpty()) createPage()
        val tab = current
        if (call.method == "previewCheck") {
            require(tab.preview != null && previewUrl() != null && tab.preview == previewUrl()) { "当前标签页不是项目预览" }
            require(visible() && tab.finished && tab.progress == 100 && tab.error.isEmpty()) { "请先打开并等待当前项目预览加载完成" }
            checkPreview(tab, result)
            return
        }
        if (agent) {
            require(action in setOf("open", "snapshot", "click", "type", "scroll", "tabs", "select", "back")) { "不支持该操作" }
            require(visible() && tab.allowed) { "请打开浏览器并由用户点击「允许 Agent」" }
            require(!evaluating) { "页面有未完成的操作，等待结果后重新观察" }
        } else if (action != "state") revoke()
        when (action) {
            "preview" -> {
                val url=previewUrl() ?: error("本地预览已停止")
                require(args["url"]==url && validUrl(url)) { "当前预览地址已失效" }
                val existing=pages.firstOrNull { it.preview!=null }
                if(existing!=null)close(existing.id)
                val dest = if(pages.size==1 && current.address.isBlank() && current.preview==null) {
                    val blank=pages.removeAt(0)
                    destroy(blank)
                    createPage(preview=url)
                } else createPage(preview=url)
                dest.address=url
                dest.progress=1
                dest.web.loadUrl(url)
            }
            "dismissPreview" -> {
                pages.firstOrNull { it.preview==args["url"] && it.preview!=null }?.let{close(it.id)}
            }
            "state" -> Unit
            "allow" -> {
                require(visible() && !evaluating) { "请等待浏览器就绪" }
                tab.allowed = true
            }
            "open" -> {
                val url = args["url"]?.toString()?.trim().orEmpty()
                require(validUrl(url)) { "使用 HTTPS 或本机、局域网 HTTP 地址" }
                val dest = if (args["newTab"] == true || tab.preview!=null) createPage(agent) else tab
                invalidateSnapshot()
                dest.address = url
                dest.error = ""
                dest.title = ""
                dest.progress = 1
                dest.web.loadUrl(url)
            }
            "new" -> createPage()
            "close" -> close((args["id"] as Number).toInt())
            "select" -> {
                val id = args["id"]?.toString()?.toIntOrNull()
                require(pages.any { it.id == id && (!agent || it.allowed) }) { "标签页不存在或未授权" }
                selected = id!!
                mount()
            }
            "tabs" -> {
                result.success(JSONArray(pages.filter { it.allowed }.map { it.summary() }).toString())
                return
            }
            "back" -> {
                require(tab.web.canGoBack()) { "没有上一页" }
                invalidateSnapshot()
                tab.web.goBack()
            }
            "forward" -> if (tab.web.canGoForward()) tab.web.goForward()
            "reload" -> if (tab.progress < 100) tab.web.stopLoading() else tab.web.reload()
            "snapshot", "type", "scroll", "click", "quote" -> {
                require(validUrl(tab.web.url.orEmpty()) && tab.error.isEmpty()) { "请先打开可访问的网页" }
                require(tab.progress == 100) { "网页还在加载，请稍后观察" }
                val js = when (action) {
                    "quote" -> """(function(){return {text:String(window.getSelection()||document.body?.innerText||'').slice(0,6000)}})()"""
                    "snapshot" -> {
                        val key = UUID.randomUUID().toString()
                        snapshotKey = key
                        "($observe)(" + JSONObject.quote(key) + ")"
                    }
                    "scroll" -> {
                        val dy = (args["dy"] as? Number)?.toInt()?.coerceIn(-5000, 5000) ?: 550
                        invalidateSnapshot()
                        "(()=>{window.scrollBy(0,$dy);return {y:scrollY}})()"
                    }
                    else -> {
                        val key = requireNotNull(snapshotKey) { "请先执行 snapshot" }
                        val ref = args["ref"]?.toString().orEmpty()
                        val text = args["text"]?.toString().orEmpty()
                        require(ref.length in 1..90 && text.length <= 4000 && (action != "type" || args["text"] != null)) { "参数不正确" }
                        snapshotKey = null
                        val input = JSONObject().put("key", key).put("action", action).put("ref", ref).put("text", text)
                        "($interact)($input)"
                    }
                }
                evaluate(tab, js, !agent, result)
                return
            }
            else -> { result.notImplemented(); return }
        }
        publish()
        if (agent) result.success(current.summary().put("status", "requested").toString()) else result.success(state())
    }

    /**
     * Runs the page-owned preview acceptance hook. The page may return a plain
     * object or a Promise; only the preview tab and its current local URL are
     * eligible. The result is deliberately bounded and never grants DOM tools.
     */
    private fun checkPreview(t: Tab, result: MethodChannel.Result) {
        require(!evaluating) { "页面有未完成的操作，等待结果后重新观察" }
        val epoch = generation
        val started = SystemClock.uptimeMillis()
        var finished = false
        evaluating = true
        publish()
        fun finish(raw: String?) {
            if (finished) return
            finished = true
            evaluating = false
            publish()
            if (disposed) return
            if (epoch != generation || raw == null || raw == "null" || raw.length > 24000) {
                result.error("UNCERTAIN", "预览验收未完成或页面已变化，请重新打开预览后再试", null)
                return
            }
            val value = runCatching { JSONObject(raw) }.getOrNull()
            if (value == null) {
                result.error("PREVIEW_CHECK", "预览验收返回了无效结果", null)
                return
            }
            value.put("scriptError", t.scriptError.take(900))
            result.success(value.toString())
        }
        fun poll() {
            if (finished) return
            if (epoch != generation || t.preview == null || t.preview != previewUrl() ||
                !t.finished || t.error.isNotEmpty() || !visible()) {
                finish(null)
                return
            }
            if (SystemClock.uptimeMillis() - started > 8000) {
                finish(JSONObject().put("supported", true).put("error", "验收脚本超时").toString())
                return
            }
            runCatching {
                t.web.evaluateJavascript(
                    "(function(){var v=window.__codexPadPreviewResult;return v===null?null:v})()"
                ) { raw ->
                    if (finished) return@evaluateJavascript
                    if (raw.isNullOrEmpty() || raw == "null") {
                        ui.postDelayed({ poll() }, 120)
                    } else finish(raw)
                }
            }.onFailure { finish(null) }
        }
        val script = """
        (function(){
          window.__codexPadPreviewResult=null;
          function done(value){window.__codexPadPreviewResult=value===undefined?null:value}
          try{
            var test=window.__codexPadPreviewTest;
            if(typeof test!=='function'){done({supported:false});return}
            var value=test();
            if(value&&typeof value.then==='function'){
              value.then(function(v){done({supported:true,result:v===undefined?null:v})},
                function(e){done({supported:true,error:String(e&&e.message||e)})});
            }else done({supported:true,result:value===undefined?null:value});
          }catch(e){done({supported:true,error:String(e&&e.message||e)})}
        })()
        """.trimIndent()
        ui.postDelayed({
            if (finished) return@postDelayed
            runCatching { t.web.evaluateJavascript(script) { ui.postDelayed({ poll() }, 80) } }
                .onFailure { finish(null) }
        }, 60)
    }

    private fun evaluate(t: Tab, script: String, quote: Boolean, result: MethodChannel.Result) {
        require(!evaluating) { "等待当前操作结束" }
        val epoch = generation
        var finished = false
        evaluating = true
        publish()
        fun finish(value: String?) {
            if (finished) return
            finished = true
            evaluating = false
            publish()
            if (disposed) return
            if (epoch != generation || value == null || value == "null" || value.length > 96000) {
                result.error("UNCERTAIN", "页面已变化或无回执，请重新观察，勿自动重放", null)
            } else if (quote) {
                val text = runCatching { JSONObject(value).optString("text") }.getOrDefault("")
                result.success(t.summary().put("text", text.take(6000)).toString())
            } else result.success(value)
        }
        val timeout = Runnable { finish(null) }
        ui.postDelayed(timeout, 5000)
        try {
            t.web.evaluateJavascript(script) { response ->
                ui.removeCallbacks(timeout)
                finish(response)
            }
        } catch (_: Exception) {
            ui.removeCallbacks(timeout)
            finish(null)
        }
    }

    companion object {
        private val previewErrorScript = """
        (function(){
          function report(value){
            try{console.error('预览脚本异常：'+String(value).slice(0,300))}catch(_){}
          }
          window.addEventListener('error',function(event){
            report(event&&(event.message||(event.error&&event.error.message)||'unknown error'));
          });
          window.addEventListener('unhandledrejection',function(event){
            report(event&&event.reason&&event.reason.message?event.reason.message:(event&&event.reason||'unhandled rejection'));
          });
        })();
        """.trimIndent()
        private val observe = """
        function(key){
          const nodes = new Map(), items = [];
          const label = e => (e.getAttribute('aria-label')||e.innerText||e.placeholder||e.title||e.name||'').trim().slice(0,130);
          const sensitive = e => e.matches('input[type=password],input[type=file],input[type=hidden]') ||
            /pass(word)?|one.time.code|cc-|credit.card|otp|验证码|密码/i.test([e.type,e.name,e.autocomplete,e.id,label(e)].join(' '));
          const target = e => [e.tagName,e.type,e.href,e.name,label(e)].join('|');
          const url = location.href;
          for (const e of document.querySelectorAll('a[href],button,input,textarea,[role=button],[role=link]')){
            if(items.length>=100)break;
            if(e.disabled || sensitive(e) || !e.getClientRects().length || getComputedStyle(e).visibility!=='visible')continue;
            const ref = key.slice(0,10)+'-'+items.length;
            nodes.set(ref,[e,target(e)]);
            items.push({ref,kind:e.getAttribute('role')||e.tagName.toLowerCase(),label:label(e)});
          }
          Object.defineProperty(window,'__padPage',{configurable:true,value:{key,url,nodes,target,sensitive}});
          return {title:document.title.slice(0,160),url:location.origin+location.pathname,
            text:(document.body?.innerText||'').slice(0,8000),items};
        }
        """.trimIndent()
        private val interact = """
        function(input){
          const p=window.__padPage;
          if(!p || input.key!==p.key || p.url!==location.href)return {error:'stale_snapshot'};
          const item=p.nodes.get(input.ref);
          if(!item)return {error:'unknown_reference'};
          const e=item[0];
          if(!e.isConnected || e.disabled || p.sensitive(e) || p.target(e)!==item[1])return {error:'stale_element'};
          e.scrollIntoView({block:'center',behavior:'instant'});
          const r=e.getBoundingClientRect(), hit=document.elementFromPoint(r.x+r.width/2,r.y+r.height/2);
          if(!hit || !(hit===e || e.contains(hit)))return {error:'not_visible'};
          if(input.action==='click'){e.click();return {status:'click_dispatched'};}
          if(!e.matches('textarea,input:not([type]),input[type=text],input[type=email],input[type=search],input[type=url],input[type=tel]'))
            return {error:'text_input_required'};
          e.focus();
          const proto=e.tagName==='TEXTAREA'?HTMLTextAreaElement.prototype:HTMLInputElement.prototype;
          Object.getOwnPropertyDescriptor(proto,'value').set.call(e,input.text);
          e.dispatchEvent(new Event('input',{bubbles:true}));
          e.dispatchEvent(new Event('change',{bubbles:true}));
          return {status:'input_dispatched'};
        }
        """.trimIndent()
    }
}

