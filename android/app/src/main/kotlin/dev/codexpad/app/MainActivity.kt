package dev.codexpad.app

import java.lang.Process
import android.app.*
import android.content.Intent
import android.net.Uri
import android.os.*
import android.util.Base64
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.*
import java.util.concurrent.*
import kotlin.concurrent.thread

class SessionService: Service() {
    override fun onBind(intent:Intent?) = null
    override fun onStartCommand(intent:Intent?,flags:Int,id:Int):Int {
        val n=getSystemService(NotificationManager::class.java)
        n.createNotificationChannel(NotificationChannel("local","本地会话",NotificationManager.IMPORTANCE_LOW))
        val pi=PendingIntent.getActivity(this,1,Intent(this,MainActivity::class.java),PendingIntent.FLAG_IMMUTABLE)
        startForeground(77,Notification.Builder(this,"local").setSmallIcon(R.drawable.pad_icon)
            .setContentTitle("Codex Pad").setContentText("本地会话运行中 · 点按返回工作区").setContentIntent(pi).build())
        return START_NOT_STICKY
    }
}

class MainActivity : FlutterActivity() {
    private lateinit var bus:MethodChannel
    private val main=Handler(Looper.getMainLooper())
    private val control=Executors.newSingleThreadExecutor()
    private val commands=Executors.newFixedThreadPool(2)
    private val writes=Executors.newSingleThreadExecutor()
    @Volatile private var server:Process?=null
    @Volatile private var diagnostic:Process?=null
    @Volatile private var closed=false
    private val root="/data/local/dev.codexpad.app/v1"
    private val bb="/data/adb/ksu/bin/busybox"
    private val prefs by lazy { getSharedPreferences("pad", MODE_PRIVATE) }
    private fun stage(s:String) { main.post { if (!closed) bus.invokeMethod("stage",s) } }
    private fun quote(s:String)="'"+s.replace("'","'\\''")+"'"
    private fun b64(s:String)=Base64.encodeToString(s.toByteArray(),Base64.NO_WRAP)
    private fun asset(n:String)=assets.open(n).bufferedReader().use{it.readText()}
    private fun shell(c:String, combine:Boolean=false)=ProcessBuilder("su","-c",c).redirectErrorStream(combine).start()
    private fun runtime(args:String, merge:Boolean=false):Process =
        shell("exec $bb unshare "+(if(args.substringBefore(" ") in setOf("agent","check","calc")) "-mpnf" else "-m")+" --propagation private /system/bin/sh -c "+quote(asset("run-linux.sh"))+" pad "+args,merge)
    private fun result(p:Process, seconds:Long):String {
        val data=ByteArrayOutputStream()
        val read=thread(isDaemon=true) {
            try { p.inputStream.use { stream ->
                val block=ByteArray(16384)
                while(true) { val n=stream.read(block); if(n<0)break; if(data.size()<524288)data.write(block,0,n) }
            }} catch(_:IOException) {}
        }
        if (!p.waitFor(seconds,TimeUnit.SECONDS)) { p.destroyForcibly(); error("命令等待超时，请先核对当前状态") }
        read.join(1200)
        return data.toString("UTF-8").trimEnd()+(if(data.size()>=524288)"\n[输出已截断]" else "")+
            (if (p.exitValue()!=0)"\n[退出状态 "+p.exitValue()+"]" else "")
    }
    private fun prepare():String {
        stage("正在检查 KernelSU 授权")
        val probe=try { result(shell("test -x $bb && test \"$(id -u)\" = 0 && { if test -f $root/.pad-ready; then echo FOUND; else echo INSTALL; fi; }",true),15) }
        catch(_:Exception) { error("请在 KernelSU 中给 Codex Pad 授权。如果已授权，请完全退出应用后重新打开。") }
        if(probe!="FOUND" && probe!="INSTALL") error("尚未获得 Root。请在 KernelSU 中授权 Codex Pad，然后重新连接。")
        if(probe=="INSTALL") {
            stage("正在验证并安装 Ubuntu 26.04 · 首次约需 1 GB")
            val sha=asset("base.sha").trim()
            require(sha.matches(Regex("[a-f0-9]{64}")))
            val install=shell("exec /system/bin/sh -c "+quote(asset("install-linux.sh"))+" pad "+sha,true)
            try {
                install.outputStream.use { out->assets.open("base.tgz").use{it.copyTo(out,256*1024)} }
                val msg=result(install,150)
                check(msg.endsWith("READY")) { "安装未完成 "+msg.takeLast(250) }
            } finally { if(install.isAlive) install.destroy() }
        }
        stage("正在检查独立工作区")
        val health=result(runtime("test",true),25)
        check(health.contains("codex-cli") && health.contains("Python")) { "启动检查失败 "+health.takeLast(380) }
        return health
    }
    private fun detach() {
        val p=server
        server=null
        if(p!=null) { runCatching {p.outputStream.close()}; if(p.isAlive) p.destroy() }
        main.post { if(server==null)stopService(Intent(this, SessionService::class.java)) }
    }
    private fun start():String {
        detach()
        val health=prepare()
        check(!closed)
        stage("正在连接 Codex App Server")
        val p=runtime("server")
        server=p
        main.post { if(!closed && server===p)runCatching {startForegroundService(Intent(this, SessionService::class.java))} }
        listen(p,bus,false)
        return health
    }
    private fun closeDiagnostic() {
        val p=diagnostic ?: return
        diagnostic=null
        runCatching {p.outputStream.close()}
        // Let the child see EOF first, so its isolated namespace can exit cleanly.
        thread(isDaemon=true) { if (!p.waitFor(3,TimeUnit.SECONDS)) p.destroy() }
    }
    private fun listen(p:Process, channel:MethodChannel, checkMode:Boolean) {
        fun current() = !closed && (if(checkMode) diagnostic else server)===p
        thread(isDaemon=true) {
            runCatching {p.errorStream.bufferedReader().useLines { it.forEach { _ -> Unit } }}
        }
        thread(isDaemon=true) {
            try {
                p.inputStream.bufferedReader().useLines { lines ->
                    lines.forEach { line ->
                        if(line.startsWith("{")) main.post { if(current())channel.invokeMethod("line",line) }
                    }
                }
            } catch(_:IOException) {} finally {
                main.post {
                    if(current()) {
                        if(checkMode) closeDiagnostic() else detach()
                        channel.invokeMethod("lost",null)
                    }
                }
            }
        }
    }
    private fun sendTo(p:Process?, text:String, checkMode:Boolean, r:MethodChannel.Result) {
        call(writes,r) {
            check(p!=null && (if(checkMode) diagnostic else server)===p && p.isAlive) { "连接已断开" }
            require(!text.contains('\n'))
            p.outputStream.apply { write((text+"\n").toByteArray()); flush() }
            true
        }
    }
    private fun registerCheck(engine:FlutterEngine) {
        val channel=MethodChannel(engine.dartExecutor.binaryMessenger,"pad/check")
        channel.setMethodCallHandler { c,r ->
            when(c.method) {
                "start" -> call(control,r) {
                    check(server?.isAlive==true && !closed) { "请先连接独立 Ubuntu" }
                    closeDiagnostic()
                    val p=runtime("check "+b64(asset("loopback_test.py")))
                    diagnostic=p
                    if(closed) closeDiagnostic() else listen(p,channel,true)
                    true
                }
                "send" -> sendTo(diagnostic,c.arguments as String,true,r)
                "run" -> call(commands,r) {
                    check(diagnostic?.isAlive==true && !closed) { "离线自检已结束" }
                    result(runtime("calc",true),10)
                }
                "close" -> call(control,r) { closeDiagnostic();true }
                else -> r.notImplemented()
            }
        }
    }
    private fun call(pool:ExecutorService,r:MethodChannel.Result,fn:()->Any?) {
        pool.execute {
            try { val value=fn();main.post { if(!closed)r.success(value) } }
            catch(e:Exception) { main.post { if(!closed)r.error("runtime",e.message?:"本地服务不可用",null) } }
        }
    }
    override fun configureFlutterEngine(engine:FlutterEngine) {
        super.configureFlutterEngine(engine)
        registerCheck(engine)
        Browser(this,engine)
        DeviceTools(this,engine)
        bus=MethodChannel(engine.dartExecutor.binaryMessenger,"pad/runtime")
        bus.setMethodCallHandler { c,r ->
            when(c.method) {
                "start" -> call(control,r) { start() }
                "close" -> call(control,r) { detach();true }
                "send" -> sendTo(server,c.arguments as String,false,r)
                "run", "agentRun" -> {
                    val verb=if(c.method=="agentRun")"agent" else "run"
                    val cwd=c.argument<String>("cwd")?:"/workspace"
                    val cmd=c.argument<String>("command").orEmpty()
                    call(commands,r) {
                        check(server?.isAlive==true) { "请先连接本地运行环境" }
                        require(cmd.toByteArray().size in 1..68000 && cwd.length<1024) { "命令过长或为空" }
                        result(runtime(verb+" "+b64(cwd)+" "+b64(cmd),true),55)
                    }
                }
                "load" -> r.success(prefs.getString("ui","{}"))
                "save" -> { prefs.edit().putString("ui",c.arguments as String).apply();r.success(true) }
                "url" -> try {
                    val uri=Uri.parse(c.arguments as String)
                    require(uri.scheme=="https" && uri.host in listOf("auth.openai.com","openai.com","chatgpt.com"))
                    startActivity(Intent(Intent.ACTION_VIEW,uri));r.success(true)
                } catch(e:Exception){r.error("link","无法打开登录页，请手动访问",null)}
                else -> r.notImplemented()
            }
        }
    }
    override fun onDestroy() {
        closed=true
        closeDiagnostic()
        detach()
        control.shutdownNow();writes.shutdownNow();commands.shutdownNow()
        super.onDestroy()
    }
}
