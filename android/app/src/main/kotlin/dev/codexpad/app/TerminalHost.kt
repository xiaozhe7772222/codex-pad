package dev.codexpad.app

import android.os.Handler
import android.os.Looper
import android.util.Base64
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.IOException
import java.lang.Process
import java.util.concurrent.*
import kotlin.concurrent.thread

/** A separate stream and a bounded output window for every live PTY. */
internal class TerminalHost(
    messenger:BinaryMessenger,
    private val launch:(String,Int,Int)->Process
) {
    private val channel=MethodChannel(messenger,"pad/pty")
    private val ui=Handler(Looper.getMainLooper())
    private val tabs=ConcurrentHashMap<Int,Tab>()
    private val queue=Executors.newSingleThreadExecutor()
    @Volatile private var closed=false

    private inner class Tab(val id:Int,val proc:Process) {
        val permits=Semaphore(6)
        @Volatile var stopped=false
        fun shutdown(){
            if(stopped) return
            stopped=true
            tabs.remove(id,this)
            runCatching { proc.outputStream.close() }
            thread(isDaemon=true) {
                if(!proc.waitFor(2,TimeUnit.SECONDS)) proc.destroy()
            }
        }
        fun write(record:String) {
            check(!stopped && proc.isAlive){"终端已退出"}
            proc.outputStream.apply { write((record+"\n").toByteArray());flush() }
        }
        fun listen(){
            thread(isDaemon=true) {
                try {
                    val buf=ByteArray(32768)
                    proc.inputStream.use { input ->
                        while(!stopped && !closed){
                            val n=input.read(buf)
                            if(n<0)break
                            val part=buf.copyOf(n)
                            while(!permits.tryAcquire(1,TimeUnit.SECONDS)){
                                if(stopped || closed)return@thread
                            }
                            ui.post {
                                if(closed || stopped) { permits.release();return@post }
                                channel.invokeMethod("data",mapOf("id" to id,"data" to part),object:MethodChannel.Result {
                                    override fun success(result:Any?){permits.release()}
                                    override fun error(code:String,message:String?,details:Any?){permits.release()}
                                    override fun notImplemented(){permits.release()}
                                })
                            }
                        }
                    }
                } catch(_:IOException) {} finally {
                    ui.post {
                        if(!closed && !stopped)channel.invokeMethod("exit",id)
                        if(!queue.isShutdown)runCatching { queue.execute { shutdown() } }
                    }
                }
            }
        }
    }
    init {
        channel.setMethodCallHandler { c,r ->
            val id=c.argument<Int>("id")
            if(closed || id==null){r.error("pty","终端不可用",null);return@setMethodCallHandler}
            val cols=(c.argument<Int>("cols")?:80).coerceIn(2,512)
            val rows=(c.argument<Int>("rows")?:24).coerceIn(2,256)
            queue.execute {
                try {
                    val tab=tabs[id]
                    when(c.method){
                        "open"->{
                            check(!closed && tab==null && tabs.size<8) {"最多同时运行 8 个终端"}
                            val cwd=c.argument<String>("cwd").orEmpty()
                            require(cwd.length in 1..1024)
                            val t=Tab(id,launch(cwd,cols,rows))
                            tabs[id]=t
                            if(closed)t.shutdown() else t.listen()
                        }
                        "input"->{
                            val data=c.argument<String>("data").orEmpty().toByteArray()
                            require(data.size<=98304) {"粘贴的内容过长"}
                            checkNotNull(tab){"终端已关闭"}.write("D "+Base64.encodeToString(data,Base64.NO_WRAP))
                        }
                        "resize"->tab?.write("R "+cols+" "+rows)
                        "close"->tab?.shutdown()
                        "clear"->tabs.values.toList().forEach {it.shutdown()}
                        else->error("未知终端操作")
                    }
                    ui.post {if(!closed)r.success(true)}
                }catch(e:Exception){
                    ui.post {if(!closed)r.error("pty",e.message?:"终端连接中断",null)}
                }
            }
        }
    }
    fun dispose(){
        closed=true
        channel.setMethodCallHandler(null)
        queue.execute { tabs.values.toList().forEach{it.shutdown()} }
        queue.shutdown()
    }
}

