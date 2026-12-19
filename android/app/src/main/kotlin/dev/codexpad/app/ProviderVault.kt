package dev.codexpad.app

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import org.json.JSONObject
import java.net.URI
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** The key itself is never returned to Flutter. It may only be reused for one exact URL. */
internal class ProviderVault(context:Context) {
    private val storage=context.getSharedPreferences("provider-v1",Context.MODE_PRIVATE)
    private val alias="codexpad.provider.v1"
    private val base get()=storage.getString("base","").orEmpty()
    private val active get()=storage.getBoolean("enabled",false)
    private val cipher get()=storage.getString("sealed","").orEmpty()
    private val prot get()=storage.getString("mode","chat").orEmpty()
    private val model get()=storage.getString("model","").orEmpty()

    private fun secretKey():SecretKey{
        val store=KeyStore.getInstance("AndroidKeyStore").apply{load(null)}
        (store.getKey(alias,null) as? SecretKey)?.let{return it}
        val generator=KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES,"AndroidKeyStore")
        generator.init(KeyGenParameterSpec.Builder(alias,KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM).setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256).build())
        return generator.generateKey()
    }
    private fun seal(url:String,key:String):String{
        if(key.isEmpty())return ""
        val c=Cipher.getInstance("AES/GCM/NoPadding")
        c.init(Cipher.ENCRYPT_MODE,secretKey())
        c.updateAAD(url.toByteArray())
        check(c.iv.size==12)
        return Base64.encodeToString(c.iv+c.doFinal(key.toByteArray()),Base64.NO_WRAP)
    }
    private fun open():String{
        val text=cipher
        if(text.isEmpty())return ""
        return try {
            val raw=Base64.decode(text,Base64.NO_WRAP)
            val c=Cipher.getInstance("AES/GCM/NoPadding")
            c.init(Cipher.DECRYPT_MODE,secretKey(),GCMParameterSpec(128,raw,0,12))
            c.updateAAD(base.toByteArray())
            String(c.doFinal(raw,12,raw.size-12),Charsets.UTF_8)
        } catch(_:Exception){error("无法解锁原有密钥，请重新输入。")}
    }
    private fun validate(url:String){
        val u=try { URI(url) } catch(_:Exception){error("基础地址格式错误")}
        val local=u.host in setOf("localhost","127.0.0.1","[::1]")
        require(url.length<=1024 && !u.host.isNullOrBlank() && (u.scheme=="https" || local && u.scheme=="http")
                && u.userInfo==null && u.rawQuery==null && u.rawFragment==null &&
                (u.port==-1||u.port in 1..65535) && !url.contains('\\')){"请使用 HTTPS 基础地址，勿在网址中携带凭据或参数。"}
    }
    fun info()=mapOf("enabled" to active,"base" to base,"mode" to prot,
            "model" to model,"hasKey" to cipher.isNotEmpty())
    private fun make(mode:String,url:String,name:String,key:String):JSONObject {
        require(mode=="chat"||mode=="responses"){"协议无效"}
        validate(url)
        require(key.length<=4096 && key.all { it.code in 33..126 }){"密钥中含空格或无效字符"}
        return JSONObject().put("mode",mode).put("base",url).put("model",name).put("key",key)
    }
    fun launchProfile()=if(active)make(prot,base,model,open()) else null
    fun draft(values:Map<*,*>):JSONObject {
        val url=(values["base"] as? String).orEmpty()
        val key=if(values["reuse"]==true){
            check(url==base && cipher.isNotEmpty()){"地址已变，请重新输入密钥"}
            open()
        }else (values["key"] as? String).orEmpty().trim()
        return make((values["mode"] as? String).orEmpty(),url,(values["model"] as? String).orEmpty(),key)
    }
    fun save(values:Map<*,*>):Map<String,Any>{
        val edit=storage.edit()
        if(values["forget"]==true)edit.clear()
        else if(values["enabled"]!=true)edit.putBoolean("enabled",false)
        else {
            val p=draft(values)
            val name=p.getString("model")
            require(Regex("[a-zA-Z0-9_./@+:\\-]{1,190}").matches(name)){"模型名无效，请使用服务提供的模型 ID"}
            val url=p.getString("base")
            edit.putBoolean("enabled",true).putString("model",name).putString("base",url)
                .putString("mode",p.getString("mode")).putString("sealed",seal(url,p.getString("key")))
        }
        check(edit.commit()){"未能保存配置"}
        return info()
    }
}

