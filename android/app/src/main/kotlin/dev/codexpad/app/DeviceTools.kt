@file:Suppress("DEPRECATION")

package dev.codexpad.app

import android.accessibilityservice.AccessibilityService
import android.app.Activity
import android.app.AlertDialog
import android.app.KeyguardManager
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.Rect
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.provider.Settings
import android.text.InputType
import android.view.Display
import android.view.Gravity
import android.view.WindowManager
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityWindowInfo
import android.widget.Button
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject
import java.util.ArrayDeque
import java.util.UUID

private class DeviceFailure(val code: String, val reason: String) : Exception(reason)
private fun deny(code: String, reason: String): Nothing = throw DeviceFailure(code, reason)

internal data class DeviceTarget(val name: String, val pkg: String, val uid: Int, val component: ComponentName)

// A grant is local to one launcher app. System control surfaces are never targets.
private val restrictedApp = Regex(
    """(^android$|^com\.google\.android\.gms$|^com\.android\.shell$|^com\.android\.phone$|^com\.android\.vending$|settings|systemui|packageinstaller|permissioncontroller|documentsui|credential|password|authenticator|keyguard|launcher|lockscreen|securitycenter|safecenter|safebox|paysafe|wallet|banking|alipay|paypal|kernelsu|magisk|superuser|shizuku|\.su$)""",
    RegexOption.IGNORE_CASE
)
private val sensitiveText = Regex(
    """密码|口令|验证码|动态码|助记词|私钥|指纹验证|人脸验证|验证身份|确认支付|立即支付|确认转账|允许访问|权限请求|授权登录|安全验证|解锁设备|支付密码|\b(password|passcode|otp|cvv|cvc|one.time code|verification code|unlock device|confirm payment|security code|recovery phrase|private key|api key)\b""",
    RegexOption.IGNORE_CASE
)

private fun Context.targets(): List<DeviceTarget> {
    val launcher = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
    return packageManager.queryIntentActivities(launcher, 0).mapNotNull { resolve ->
        val info = resolve.activityInfo ?: return@mapNotNull null
        val pkg = info.packageName
        if (!info.exported || !info.enabled || pkg == packageName || restrictedApp.containsMatchIn(pkg)) {
            return@mapNotNull null
        }
        val name = resolve.loadLabel(packageManager).toString().replace(Regex("""[\p{C}]"""), "").take(72)
        DeviceTarget(name, pkg, info.applicationInfo.uid, ComponentName(pkg, info.name))
    }.distinctBy { it.pkg }.sortedBy { it.name.lowercase() }
}

private fun service(): PadAccessibilityService = PadAccessibilityService.connected
    ?: deny("DISABLED", "请先在系统无障碍设置启用 Codex Pad，再返回开始授权。")

class DeviceTools(private val activity: Activity, engine: FlutterEngine) {
    private var promptOpen = false

    init {
        MethodChannel(engine.dartExecutor.binaryMessenger, "pad/device").setMethodCallHandler { call, result ->
            try {
                val answer = when (call.method) {
                    "settings" -> {
                        activity.startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
                        "请启用 Codex Pad 无障碍服务，再返回选择目标应用。"
                    }
                    "status" -> PadAccessibilityService.connected?.status() ?: "无障碍未开启"
                    "start" -> {
                        ask(result)
                        return@setMethodCallHandler
                    }
                    "stop" -> {
                        PadAccessibilityService.connected?.stopControl()
                        "已停止设备控制"
                    }
                    "apps" -> JSONArray().also { list ->
                        activity.targets().forEach { target ->
                            list.put(JSONObject().put("label", target.name).put("package", target.pkg))
                        }
                    }.toString()
                    "launch" -> service().launch(call.argument<String>("package").orEmpty())
                    "observe" -> service().observe()
                    "tap", "type", "back" -> service().perform(call)
                    else -> {
                        result.notImplemented()
                        return@setMethodCallHandler
                    }
                }
                result.success(answer)
            } catch (e: DeviceFailure) {
                result.error(e.code, e.reason, null)
            } catch (e: Exception) {
                result.error("DEVICE_ERROR", "设备操作未能确认，请先核实当前状态。", e.javaClass.simpleName)
            }
        }
    }

    private fun ask(result: MethodChannel.Result) {
        val owner = service()
        if (activity.isFinishing || activity.isDestroyed || !activity.hasWindowFocus() || promptOpen) {
            deny("FOREGROUND", "请在 Codex Pad 前台开始授权。")
        }
        val apps = activity.targets()
        if (apps.isEmpty()) deny("NO_APPS", "未找到可授权的应用。")
        owner.stopControl()
        promptOpen = true
        fun cancel() {
            promptOpen = false
            result.success("已取消授权")
        }
        try {
            AlertDialog.Builder(activity)
                .setTitle("选择允许 Agent 操作的应用")
                .setItems(apps.map { it.name + "\n" + it.pkg }.toTypedArray()) { _, which ->
                    val app = apps[which]
                    try {
                        AlertDialog.Builder(activity)
                            .setTitle("允许控制「" + app.name + "」？")
                            .setMessage(app.pkg + "\n\n未来 10 分钟，Agent 可读取该应用的可见文字并发送给当前模型，也可点击、输入和返回。请勿打开含隐私或支付信息的页面。\n\n可随时点击屏幕上的“停止 Agent”，锁屏后授权也会结束。")
                            .setNegativeButton("取消") { _, _ -> cancel() }
                            .setOnCancelListener { cancel() }
                            .setPositiveButton("允许 10 分钟") { _, _ ->
                                promptOpen = false
                                try {
                                    if (owner !== PadAccessibilityService.connected) deny("DISABLED", "无障碍服务已断开。")
                                    owner.startControl(app)
                                    result.success(owner.status())
                                } catch (e: Exception) {
                                    owner.stopControl()
                                    result.error("START_FAILED", "无法显示停止按钮或设备已锁定，未授权。", null)
                                }
                            }
                            .show()
                    } catch (_: Exception) {
                        cancel()
                    }
                }
                .setNegativeButton("取消") { _, _ -> cancel() }
                .setOnCancelListener { cancel() }
                .show()
        } catch (e: Exception) {
            promptOpen = false
            throw e
        }
    }
}

class PadAccessibilityService : AccessibilityService() {
    companion object {
        internal var connected: PadAccessibilityService? = null
            private set
        private const val GRANT_MS = 600_000L
        private const val FRAME_MS = 30_000L
    }

    private val main = Handler(Looper.getMainLooper())
    private val timeout = Runnable { stopControl() }
    private var target: DeviceTarget? = null
    private var until = 0L
    private var stopButton: Button? = null
    private val lockReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) { stopControl() }
    }

    private data class Item(
        val node: AccessibilityNodeInfo, val rect: Rect, val signature: String,
        val click: Boolean, val edit: Boolean
    )
    private data class Frame(val id: Int, val at: Long, val items: Map<String, Item>, val json: JSONObject)
    private var frame: Frame? = null

    override fun onServiceConnected() {
        super.onServiceConnected()
        if (connected === this) return
        connected?.stopControl()
        connected = this
        val filter = IntentFilter(Intent.ACTION_SCREEN_OFF)
        if (Build.VERSION.SDK_INT >= 33) registerReceiver(lockReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
        else registerReceiver(lockReceiver, filter)
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        val current = target ?: return
        if (event == null || event.packageName?.toString() == current.pkg ||
            event.eventType == AccessibilityEvent.TYPE_WINDOWS_CHANGED ||
            event.eventType == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED) {
            frame = null
        }
    }

    override fun onInterrupt() = stopControl()

    override fun onUnbind(intent: Intent?): Boolean {
        disconnect()
        return super.onUnbind(intent)
    }

    override fun onDestroy() {
        disconnect()
        super.onDestroy()
    }

    private fun disconnect() {
        stopControl()
        if (connected === this) connected = null
        runCatching { unregisterReceiver(lockReceiver) }
    }

    private fun unlocked() = requireNotNull(getSystemService(PowerManager::class.java)).isInteractive &&
        !requireNotNull(getSystemService(KeyguardManager::class.java)).isDeviceLocked &&
        !requireNotNull(getSystemService(KeyguardManager::class.java)).isKeyguardLocked

    internal fun startControl(app: DeviceTarget) {
        stopControl()
        if (!unlocked()) deny("LOCKED", "请先解锁设备。")
        val density = resources.displayMetrics.density
        val button = Button(this).apply {
            text = "■ 停止 Agent"
            isAllCaps = false
            textSize = 13f
            setTextColor(Color.WHITE)
            val side = (14 * density).toInt()
            setPadding(side, 0, side, 0)
            minimumHeight = (48 * density).toInt()
            background = GradientDrawable().apply {
                cornerRadius = 24 * density
                setColor(Color.rgb(162, 39, 40))
            }
            setOnClickListener { stopControl() }
        }
        val params = WindowManager.LayoutParams(
            WindowManager.LayoutParams.WRAP_CONTENT, WindowManager.LayoutParams.WRAP_CONTENT,
            WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL,
            PixelFormat.TRANSLUCENT
        ).apply {
            gravity = Gravity.TOP or Gravity.END
            x = (12 * density).toInt()
            y = (76 * density).toInt()
        }
        requireNotNull(getSystemService(WindowManager::class.java)).addView(button, params)
        stopButton = button
        target = app
        until = SystemClock.elapsedRealtime() + GRANT_MS
        main.postDelayed(timeout, GRANT_MS)
    }

    internal fun stopControl() {
        target = null
        frame = null
        until = 0L
        main.removeCallbacks(timeout)
        val button = stopButton
        stopButton = null
        if (button != null) runCatching { requireNotNull(getSystemService(WindowManager::class.java)).removeViewImmediate(button) }
    }

    internal fun status(): String {
        if (target != null && (!unlocked() || SystemClock.elapsedRealtime() >= until)) stopControl()
        val current = target ?: return "无障碍已连接 · 设备控制已停止"
        return "已授权 " + current.name + " (" + current.pkg + ") · 还剩 " +
            ((until - SystemClock.elapsedRealtime()).coerceAtLeast(0) + 59_999) / 60_000 + " 分钟"
    }

    private fun authorized(): DeviceTarget {
        val app = target ?: deny("NOT_ARMED", "请在 Codex Pad 选择要控制的应用。")
        if (connected !== this || !unlocked() || SystemClock.elapsedRealtime() >= until ||
            stopButton?.isShown != true || packageManager.getPackageUid(app.pkg, 0) != app.uid) {
            stopControl()
            deny("EXPIRED", "授权已失效，请重新开始。")
        }
        return app
    }

    internal fun launch(pkg: String): String {
        val app = authorized()
        if (app.pkg != pkg) deny("NOT_GRANTED", "请先授权目标应用。")
        frame = null
        val intent = Intent.makeMainActivity(app.component).addFlags(
            Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_RESET_TASK_IF_NEEDED
        )
        startActivity(intent)
        return JSONObject().put("accepted", true).put("package", app.pkg)
            .put("verified", false).put("next", "observe").toString()
    }

    private fun activeWindow(app: DeviceTarget): AccessibilityNodeInfo {
        val root = rootInActiveWindow ?: deny("NO_WINDOW", "暂时无法读取前台窗口。")
        val window = root.window ?: deny("NO_WINDOW", "前台窗口暂不可用。")
        if (root.packageName?.toString() != app.pkg || window.type != AccessibilityWindowInfo.TYPE_APPLICATION ||
            !window.isActive || !window.isFocused ||
            (Build.VERSION.SDK_INT >= 30 && window.displayId != Display.DEFAULT_DISPLAY)) {
            deny("FOREGROUND_CHANGED", "当前前台不是已授权应用的主屏窗口。")
        }
        return root
    }

    private fun blockSensitive(node: AccessibilityNodeInfo) {
        val kind = node.inputType and InputType.TYPE_MASK_CLASS
        val variation = node.inputType and InputType.TYPE_MASK_VARIATION
        if (node.isPassword || (Build.VERSION.SDK_INT >= 34 && node.isAccessibilityDataSensitive) ||
            (kind == InputType.TYPE_CLASS_TEXT && variation in listOf(
                InputType.TYPE_TEXT_VARIATION_PASSWORD, InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD,
                InputType.TYPE_TEXT_VARIATION_WEB_PASSWORD)) ||
            (kind == InputType.TYPE_CLASS_NUMBER && variation == InputType.TYPE_NUMBER_VARIATION_PASSWORD) ||
            listOf(node.hintText, node.viewIdResourceName, node.text, node.contentDescription).any {
                it != null && sensitiveText.containsMatchIn(it)
            }) {
            deny("SENSITIVE", "检测到敏感内容，已停止本次操作，请手动处理。")
        }
    }

    private fun describe(node: AccessibilityNodeInfo): Item {
        val rect = Rect()
        node.getBoundsInScreen(rect)
        val signature = listOf(
            node.packageName, node.windowId, node.className, node.viewIdResourceName,
            node.hintText, node.text, node.contentDescription, node.isChecked, node.isSelected,
            node.isFocused, node.isEnabled
        ).joinToString("\u001F")
        val click = node.isEnabled && node.isClickable &&
            node.actionList.any { it.id == AccessibilityNodeInfo.ACTION_CLICK }
        val edit = node.isEnabled && node.isEditable &&
            node.actionList.any { it.id == AccessibilityNodeInfo.ACTION_SET_TEXT }
        return Item(node, rect, signature, click, edit)
    }

    // Actionable references die on a view event, after one use, or after 30 seconds.
    // Never use coordinates or an alternative injection path on a missing receipt.
    private fun capture(app: DeviceTarget): Frame {
        val root = activeWindow(app)
        val win = root.windowId
        val stamp = SystemClock.elapsedRealtime()
        val token = UUID.randomUUID().toString().take(12)
        val queue = ArrayDeque<AccessibilityNodeInfo>()
        queue.add(root)
        val items = linkedMapOf<String, Item>()
        val list = JSONArray()
        var scanned = 0
        var truncated = false
        var chars = 0
        while (queue.isNotEmpty()) {
            val node = queue.removeFirst()
            scanned++
            if (node.windowId != win || node.packageName?.toString() != app.pkg) continue
            if (node.isVisibleToUser) {
                blockSensitive(node)
                val item = describe(node)
                val label = listOf(node.text, node.contentDescription, node.hintText)
                    .firstOrNull { !it.isNullOrBlank() }?.toString().orEmpty()
                val text = if (label.length > 180) {
                    val count = if (label[179].isHighSurrogate()) 179 else 180
                    label.take(count) + "…"
                } else label
                if (item.click || item.edit || text.isNotBlank()) {
                    if (items.size < 120 && chars < 9_000) {
                        val ref = token + "-" + items.size
                        items[ref] = item
                        chars += text.length
                        list.put(JSONObject()
                            .put("ref", ref)
                            .put("role", node.className?.toString()?.substringAfterLast('.')?.take(64) ?: "View")
                            .put("text", text)
                            .put("tap", item.click)
                            .put("type", item.edit)
                            .put("enabled", node.isEnabled)
                            .apply { if (node.isCheckable) put("checked", node.isChecked) })
                    } else truncated = true
                }
            }
            for (i in 0 until node.childCount) {
                if (queue.size + scanned >= 600) {
                    truncated = true
                    break
                }
                node.getChild(i)?.let { queue.addLast(it) }
            }
        }
        if (activeWindow(authorized()).windowId != win) {
            deny("STALE", "读取时窗口已切换，请重新观察。")
        }
        val response = JSONObject().put("package", app.pkg).put("window", win)
            .put("items", list).put("truncated", truncated)
        return Frame(win, stamp, items, response)
    }

    internal fun observe(): String {
        frame = null
        val current = capture(authorized())
        frame = current
        return current.json.toString()
    }

    internal fun perform(call: MethodCall): String {
        val app = authorized()
        val prior = frame ?: deny("STALE", "请先重新观察已授权应用。")
        frame = null
        if (SystemClock.elapsedRealtime() - prior.at > FRAME_MS) deny("STALE", "页面引用已过期。")
        val current = capture(app)
        if (current.id != prior.id) deny("STALE", "窗口已切换，请重新观察。")
        val accepted = if (call.method == "back") {
            performGlobalAction(GLOBAL_ACTION_BACK)
        } else {
            val old = prior.items[call.argument<String>("ref").orEmpty()]
                ?: deny("STALE", "控件引用不存在，请重新观察。")
            val live = current.items.values.singleOrNull {
                it.node == old.node && it.rect == old.rect && it.signature == old.signature &&
                    it.edit == old.edit && it.click == old.click
            } ?: deny("STALE", "控件已经变化，请重新观察。")
            val node = live.node
            if (!node.refresh() || !node.isVisibleToUser || !node.isEnabled ||
                node.windowId != current.id || node.packageName?.toString() != app.pkg) {
                deny("STALE", "控件已失效。")
            }
            blockSensitive(node)
            val checked = describe(node)
            if (checked.signature != old.signature || checked.rect != old.rect ||
                activeWindow(authorized()).windowId != current.id) {
                deny("STALE", "当前窗口或控件已经变化。")
            }
            when (call.method) {
                "tap" -> {
                    if (!checked.click) deny("NOT_CLICKABLE", "该控件不可点击。")
                    node.performAction(AccessibilityNodeInfo.ACTION_CLICK)
                }
                "type" -> {
                    val text = call.argument<String>("text") ?: deny("BAD_INPUT", "缺少输入文本。")
                    if (text.length > 4096) deny("BAD_INPUT", "一次最多输入 4096 个字符。")
                    if (!checked.edit) deny("NOT_EDITABLE", "该控件不允许编辑。")
                    val args = Bundle().apply {
                        putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, text)
                    }
                    node.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args)
                }
                else -> deny("UNKNOWN", "不支持的操作。")
            }
        }
        return JSONObject().put("accepted", accepted).put("verified", false)
            .put("next", "observe").put("retryAutomatically", false).toString()
    }
}
