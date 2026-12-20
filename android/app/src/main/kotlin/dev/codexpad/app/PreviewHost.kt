package dev.codexpad.app

import org.json.JSONObject
import java.util.concurrent.FutureTask
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread

/** The preview process is owned by the app, never by a single 45s shell.
 * Its only input from Flutter is the trusted current project. */
internal class PreviewHost(private val startProcess: (String) -> Process) {
    private data class Session(val cwd:String, val url:String, val child:Process)
    @Volatile private var live:Session?=null
    val url:String? get()=live?.takeIf { it.child.isAlive }?.url

    private fun end(child:Process) {
        runCatching { child.outputStream.close() }
        thread(isDaemon=true){
            runCatching {
                if (!child.waitFor(3,TimeUnit.SECONDS)) child.destroy()
                if (!child.waitFor(1,TimeUnit.SECONDS)) child.destroyForcibly()
            }
        }
    }

    @Synchronized fun stop(cwd:String?=null) {
        val old=live ?: return
        if (cwd!=null && cwd!=old.cwd) return
        live=null
        end(old.child)
    }

    @Synchronized fun request(action:String,cwd:String,active:()->Boolean):Map<String,Any> {
        require((cwd=="/workspace" || cwd.startsWith("/workspace/")) &&
           cwd.length<=1024 && cwd.drop(1).split('/').none { it in setOf("",".","..") } &&
           cwd.none { it.code<32 }) { "项目路径无效" }
        if(action=="stop")stop(cwd)
        val old=live
        val running=old!=null && old.cwd==cwd && old.child.isAlive
        if(action=="status" || action=="stop")return mapOf("running" to running)
        require(action=="open") { "预览操作无效" }
        check(active()) { "工作区未连接" }
        // A new listener binds the current public directory and rotates the URL.
        val p=startProcess(cwd)
        var attached=false
        try {
            val read=FutureTask<String?> { p.inputStream.bufferedReader().readLine() }
            thread(isDaemon=true){read.run()}
            val line=try {read.get(8, TimeUnit.SECONDS)} catch (_:Exception) {
                error("本地预览启动超时")
            }
            val info=try { JSONObject(line.orEmpty()) } catch (_:Exception) {
                error("预览服务未能启动，请确认项目路径和 Linux 环境")
            }
            if(info.has("error"))error(info.optString("error").take(240))
            val address=info.getString("url")
            check(Regex("""http://127\.0\.0\.1:[0-9]{1,5}/[a-f0-9]{32}/index\.html""").matches(address)) { "无效的本机预览地址" }
            check(active() && p.isAlive) { "本地预览已中止" }
            live=Session(cwd,address,p)
            attached=true
            old?.let {end(it.child)}
            return mapOf("running" to true,"url" to address)
        } finally {
            if(!attached)end(p)
        }
    }
}

