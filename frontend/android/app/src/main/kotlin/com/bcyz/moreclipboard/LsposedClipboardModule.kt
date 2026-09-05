package com.bcyz.moreclipboard

import android.app.AppOpsManager
import android.content.SharedPreferences
import android.content.pm.PackageManager
import android.util.Log
import io.github.libxposed.api.XposedInterface
import io.github.libxposed.api.XposedModule
import io.github.libxposed.api.XposedModuleInterface.PackageLoadedParam
import io.github.libxposed.api.XposedModuleInterface.SystemServerStartingParam
import java.lang.reflect.Field
import java.lang.reflect.Method
import java.util.concurrent.atomic.AtomicBoolean

class LsposedClipboardModule : XposedModule() {
    @Volatile
    private var preferences: SharedPreferences? = null

    override fun onSystemServerStarting(param: SystemServerStartingParam) {
        runCatching {
            preferences = getRemotePreferences(PREFS_GROUP)
            val serviceClass = Class.forName(CLIPBOARD_SERVICE, false, param.classLoader)
            val method = serviceClass.declaredMethods.singleOrNull(::isClipboardAccessMethod)
                ?: error("clipboardAccessAllowed/8 was not found")
            method.isAccessible = true
            hook(method)
                .setId(HOOK_ID)
                .setExceptionMode(XposedInterface.ExceptionMode.PROTECTIVE)
                .intercept(ClipboardAccessHooker(this))
            log(Log.INFO, TAG, "Installed $CLIPBOARD_SERVICE#clipboardAccessAllowed/8")
        }.onFailure { log(Log.ERROR, TAG, "Clipboard hook installation failed", it) }
    }

    override fun onPackageLoaded(param: PackageLoadedParam) {
        if (param.packageName != SYSTEM_UI_PACKAGE && param.packageName != MIUI_SYSTEM_UI_PLUGIN_PACKAGE) {
            return
        }
        if (!installFocusAuthHook(param.defaultClassLoader)) {
            installFocusClassLoaderHook()
        }
    }

    private fun installFocusAuthHook(classLoader: ClassLoader): Boolean {
        val callbackClass = runCatching {
            Class.forName(FOCUS_CALLBACK_CLASS, false, classLoader)
        }.getOrElse {
            return false
        }
        return installFocusAuthHook(callbackClass)
    }

    private fun installFocusAuthHook(callbackClass: Class<*>): Boolean {
        if (focusAuthHookInstalled.get()) return true
        val method = findMethod(
            callbackClass,
            "onAuthFailed",
            String::class.java,
            String::class.java,
        )
        hook(method)
            .setId(FOCUS_AUTH_HOOK_ID)
            .setExceptionMode(XposedInterface.ExceptionMode.PROTECTIVE)
            .intercept(FocusAuthHooker(this))
        focusAuthHookInstalled.set(true)
        log(Log.INFO, TAG, "Installed ${callbackClass.name}#onAuthFailed")
        return true
    }

    private fun installFocusClassLoaderHook() {
        if (!focusClassLoaderHookInstalled.compareAndSet(false, true)) return
        runCatching {
            val method = findMethod(
                ClassLoader::class.java,
                "loadClass",
                String::class.java,
                Boolean::class.javaPrimitiveType!!,
            )
            hook(method)
                .setId(FOCUS_CLASS_LOADER_HOOK_ID)
                .setExceptionMode(XposedInterface.ExceptionMode.PROTECTIVE)
                .intercept(FocusClassLoaderHooker(this))
        }.onFailure { log(Log.ERROR, TAG, "Focus ClassLoader hook installation failed", it) }
    }

    private fun isClipboardAccessMethod(method: Method): Boolean {
        val parameters = method.parameterTypes
        return method.name == "clipboardAccessAllowed" &&
            method.returnType == Boolean::class.javaPrimitiveType &&
            parameters.size == 8 &&
            parameters[0] == Int::class.javaPrimitiveType &&
            parameters[1] == String::class.java &&
            parameters[2] == String::class.java &&
            parameters[3] == Int::class.javaPrimitiveType &&
            parameters[4] == Int::class.javaPrimitiveType &&
            parameters[5] == Int::class.javaPrimitiveType &&
            parameters[6] == Boolean::class.javaPrimitiveType &&
            parameters[7] == Boolean::class.javaPrimitiveType
    }

    private fun shouldAllow(chain: XposedInterface.Chain): Boolean {
        val args = chain.args
        if (args.getOrNull(0) != OP_READ_CLIPBOARD || args.getOrNull(1) != APP_PACKAGE) {
            return false
        }
        if (preferences?.getBoolean(KEY_HOOK_ENABLED, false) != true) return false

        val uid = args.getOrNull(3) as? Int ?: return false
        val userId = args.getOrNull(4) as? Int ?: return false
        if (uid < FIRST_APPLICATION_UID || uid / PER_USER_RANGE != userId) return false

        val service = chain.thisObject ?: return false
        val appOps = readField(service, "mAppOps") as? AppOpsManager ?: return false
        if (runCatching { appOps.checkPackage(uid, APP_PACKAGE) }.isFailure) return false

        val packageManager = readField(service, "mPm") as? PackageManager ?: return false
        val installedUid = runCatching {
            findMethod(
                packageManager.javaClass,
                "getPackageUidAsUser",
                String::class.java,
                Int::class.javaPrimitiveType!!,
            ).invoke(packageManager, APP_PACKAGE, userId) as Int
        }.getOrNull() ?: return false
        return installedUid == uid
    }

    private fun readField(instance: Any, name: String): Any? = runCatching {
        findField(instance.javaClass, name).apply { isAccessible = true }.get(instance)
    }.getOrNull()

    private fun findField(type: Class<*>, name: String): Field {
        var current: Class<*>? = type
        while (current != null) {
            runCatching { current.getDeclaredField(name) }.getOrNull()?.let { return it }
            current = current.superclass
        }
        error("Field $name was not found in ${type.name}")
    }

    private fun findMethod(type: Class<*>, name: String, vararg parameters: Class<*>): Method {
        var current: Class<*>? = type
        while (current != null) {
            runCatching { current.getDeclaredMethod(name, *parameters) }.getOrNull()?.let {
                it.isAccessible = true
                return it
            }
            current = current.superclass
        }
        error("Method $name was not found in ${type.name}")
    }

    private class ClipboardAccessHooker(
        private val module: LsposedClipboardModule,
    ) : XposedInterface.Hooker {
        override fun intercept(chain: XposedInterface.Chain): Any? {
            val original = chain.proceed()
            if (original == true || !module.shouldAllow(chain)) return original
            if (firstAllowedLog.compareAndSet(false, true)) {
                module.log(Log.INFO, TAG, "Allowed READ_CLIPBOARD for verified uid/package")
            }
            return true
        }
    }

    private class FocusAuthHooker(
        private val module: LsposedClipboardModule,
    ) : XposedInterface.Hooker {
        override fun intercept(chain: XposedInterface.Chain): Any? {
            val key = chain.args.getOrNull(0) as? String
            val packageName = chain.args.getOrNull(1) as? String
            if (packageName != APP_PACKAGE || key.isNullOrBlank()) return chain.proceed()

            val callback = chain.thisObject ?: return chain.proceed()
            val success = module.findMethod(
                callback.javaClass,
                "onAuthSuccess",
                String::class.java,
                String::class.java,
            )
            success.invoke(callback, key, packageName)
            module.log(Log.INFO, TAG, "Bypassed FocusPlugin auth failure for $key")
            return null
        }
    }

    private class FocusClassLoaderHooker(
        private val module: LsposedClipboardModule,
    ) : XposedInterface.Hooker {
        override fun intercept(chain: XposedInterface.Chain): Any? {
            val result = chain.proceed()
            val className = chain.args.getOrNull(0) as? String
            if (className == FOCUS_CALLBACK_CLASS && result is Class<*>) {
                runCatching {
                    module.installFocusAuthHook(result)
                }.onFailure { module.log(Log.ERROR, TAG, "Delayed focus auth hook installation failed", it) }
            }
            return result
        }
    }

    companion object {
        private const val TAG = "MoreClipboard-LSPosed"
        private const val HOOK_ID = "moreclipboard.clipboard_access"
        private const val FOCUS_AUTH_HOOK_ID = "moreclipboard.focus_auth"
        private const val FOCUS_CLASS_LOADER_HOOK_ID = "moreclipboard.focus_class_loader"
        private const val APP_PACKAGE = "com.bcyz.moreclipboard"
        private const val SYSTEM_UI_PACKAGE = "com.android.systemui"
        private const val MIUI_SYSTEM_UI_PLUGIN_PACKAGE = "miui.systemui.plugin"
        private const val CLIPBOARD_SERVICE = "com.android.server.clipboard.ClipboardService"
        private const val FOCUS_CALLBACK_CLASS =
            "miui.systemui.notification.focus.FocusNotificationController\$inflateCallBack\$1"
        private const val PREFS_GROUP = "clipboard_access"
        private const val KEY_HOOK_ENABLED = "clipboard_background_access"
        private const val OP_READ_CLIPBOARD = 29
        private const val FIRST_APPLICATION_UID = 10_000
        private const val PER_USER_RANGE = 100_000
        private val firstAllowedLog = AtomicBoolean(false)
        private val focusAuthHookInstalled = AtomicBoolean(false)
        private val focusClassLoaderHookInstalled = AtomicBoolean(false)
    }
}
