package com.psyche.kelivo

import android.content.ComponentName
import android.content.Context
import android.content.ServiceConnection
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import com.psyche.kelivo.shizuku.IShizukuShell
import com.psyche.kelivo.shizuku.ShizukuShellService
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import rikka.shizuku.Shizuku
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

/**
 * Native side of the Shizuku bridge (tier 1 privileged tools).
 *
 * Channel: app.shizuku_bridge. Every payload is a JSON string.
 *  - status: Shizuku install, binder, permission and user-service state.
 *  - requestPermission: shows the Shizuku permission dialog.
 *  - exec: runs a shell command through the Shizuku user service.
 *
 * The user service ([ShizukuShellService]) runs in a separate process with
 * the identity of the Shizuku server, so this class only binds it, waits for
 * the binder and forwards the call. See docs/shizuku-bridge.md.
 */
class ShizukuBridgeHandler(private val context: Context) {

    companion object {
        const val CHANNEL_NAME = "app.shizuku_bridge"
        private const val REQUEST_CODE = 5501
        private const val SHIZUKU_PACKAGE = "moe.shizuku.privileged.api"
        private const val SERVICE_TAG = "superapp_shizuku_shell"
        private const val SERVICE_VERSION = 1
        private const val CONNECT_TIMEOUT_SECONDS = 10L
        private const val PERMISSION_TIMEOUT_MS = 90_000L
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val executor = Executors.newSingleThreadExecutor()
    private val service = AtomicReference<IShizukuShell?>(null)
    private val connectLatch = AtomicReference<CountDownLatch?>(null)
    private var channel: MethodChannel? = null
    private var pendingPermission: MethodChannel.Result? = null
    private var permissionTimeout: Runnable? = null

    private val permissionListener = Shizuku.OnRequestPermissionResultListener { _, grantResult ->
        mainHandler.post { completePermission(grantResult == PackageManager.PERMISSION_GRANTED) }
    }

    private val binderDeadListener = Shizuku.OnBinderDeadListener {
        service.set(null)
    }

    private val connection = object : ServiceConnection {
        override fun onServiceConnected(name: ComponentName?, binder: IBinder?) {
            service.set(binder?.let { IShizukuShell.Stub.asInterface(it) })
            connectLatch.getAndSet(null)?.countDown()
        }

        override fun onServiceDisconnected(name: ComponentName?) {
            service.set(null)
        }
    }

    fun configure(messenger: BinaryMessenger) {
        Shizuku.addRequestPermissionResultListener(permissionListener)
        Shizuku.addBinderDeadListener(binderDeadListener)
        val methodChannel = MethodChannel(messenger, CHANNEL_NAME)
        methodChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "status" -> result.success(status().toString())
                "requestPermission" -> requestPermission(result)
                "exec" -> exec(call.arguments as? String ?: "{}", result)
                "stopService" -> {
                    unbindService()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        channel = methodChannel
    }

    fun dispose() {
        runCatching { Shizuku.removeRequestPermissionResultListener(permissionListener) }
        runCatching { Shizuku.removeBinderDeadListener(binderDeadListener) }
        channel?.setMethodCallHandler(null)
        channel = null
        completePermission(false)
        unbindService()
    }

    private fun isRunning(): Boolean = runCatching { Shizuku.pingBinder() }.getOrDefault(false)

    private fun isGranted(): Boolean = runCatching {
        isRunning() && Shizuku.checkSelfPermission() == PackageManager.PERMISSION_GRANTED
    }.getOrDefault(false)

    private fun status(): JSONObject {
        val json = JSONObject()
        json.put("supported", true)
        json.put("installed", isShizukuInstalled())
        val running = isRunning()
        json.put("running", running)
        if (running) {
            json.put("uid", runCatching { Shizuku.getUid() }.getOrDefault(-1))
            json.put("version", runCatching { Shizuku.getVersion() }.getOrDefault(0))
            val granted = isGranted()
            json.put("permission", if (granted) "granted" else "denied")
            json.put("rationale", runCatching { Shizuku.shouldShowRequestPermissionRationale() }.getOrDefault(false))
        } else {
            json.put("permission", "unknown")
            json.put("rationale", false)
        }
        json.put("serviceConnected", service.get() != null)
        return json
    }

    private fun isShizukuInstalled(): Boolean = try {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            context.packageManager.getPackageInfo(
                SHIZUKU_PACKAGE,
                PackageManager.PackageInfoFlags.of(0),
            )
        } else {
            @Suppress("DEPRECATION")
            context.packageManager.getPackageInfo(SHIZUKU_PACKAGE, 0)
        }
        true
    } catch (_: PackageManager.NameNotFoundException) {
        false
    }

    private fun requestPermission(result: MethodChannel.Result) {
        if (!isRunning()) {
            result.success(JSONObject().put("granted", false).put("error", "shizuku_not_running").toString())
            return
        }
        if (isGranted()) {
            result.success(JSONObject().put("granted", true).toString())
            return
        }
        if (pendingPermission != null) {
            result.error("busy", "A permission request is already open.", null)
            return
        }
        pendingPermission = result
        val timeout = Runnable {
            if (pendingPermission != null) {
                val json = JSONObject().put("granted", false).put("error", "permission_timeout")
                completePermission(json)
            }
        }
        permissionTimeout = timeout
        mainHandler.postDelayed(timeout, PERMISSION_TIMEOUT_MS)
        try {
            Shizuku.requestPermission(REQUEST_CODE)
        } catch (t: Throwable) {
            completePermission(JSONObject().put("granted", false).put("error", "request_failed: ${t.message.orEmpty()}"))
        }
    }

    private fun completePermission(granted: Boolean) {
        completePermission(JSONObject().put("granted", granted))
    }

    private fun completePermission(payload: JSONObject) {
        permissionTimeout?.let { mainHandler.removeCallbacks(it) }
        permissionTimeout = null
        val result = pendingPermission ?: return
        pendingPermission = null
        runCatching { result.success(payload.toString()) }
    }

    private fun exec(arguments: String, result: MethodChannel.Result) {
        val request = try {
            JSONObject(arguments)
        } catch (_: Exception) {
            result.error("bad_args", "Arguments must be a JSON object.", null)
            return
        }
        val command = request.optString("command")
        if (command.isBlank()) {
            result.error("bad_args", "command is empty.", null)
            return
        }
        val timeoutMs = request.optInt("timeoutMs", 15_000).coerceIn(100, 120_000)
        executor.execute {
            val payload = try {
                runCommand(command, timeoutMs)
            } catch (t: Throwable) {
                JSONObject().put("error", "${t.javaClass.simpleName}: ${t.message.orEmpty()}")
            }
            mainHandler.post { result.success(payload.toString()) }
        }
    }

    private fun runCommand(command: String, timeoutMs: Int): JSONObject {
        if (!isRunning()) return JSONObject().put("error", "shizuku_not_running")
        if (!isGranted()) return JSONObject().put("error", "shizuku_permission_denied")
        val shell = ensureService() ?: return JSONObject().put("error", "shizuku_service_unavailable")
        val raw = shell.exec(command, timeoutMs)
        return JSONObject(raw)
    }

    private fun userServiceArgs(): Shizuku.UserServiceArgs {
        val debuggable = (context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) != 0
        return Shizuku.UserServiceArgs(
            ComponentName(context.packageName, ShizukuShellService::class.java.name),
        )
            .daemon(false)
            .processNameSuffix("shizuku_shell")
            .tag(SERVICE_TAG)
            .debuggable(debuggable)
            .version(SERVICE_VERSION)
    }

    private fun ensureService(): IShizukuShell? {
        service.get()?.let { return it }
        val latch = CountDownLatch(1)
        connectLatch.set(latch)
        try {
            Shizuku.bindUserService(userServiceArgs(), connection)
        } catch (_: Throwable) {
            connectLatch.set(null)
            return null
        }
        latch.await(CONNECT_TIMEOUT_SECONDS, TimeUnit.SECONDS)
        return service.get()
    }

    private fun unbindService() {
        val bound = service.getAndSet(null)
        runCatching { Shizuku.unbindUserService(userServiceArgs(), connection, true) }
        runCatching { bound?.destroy() }
    }
}
