package dev.pinlink.phaseonecheck

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel

// Accessed on Android's main thread by the activity, service, and channel.
internal object PinLinkRuntime {
    private const val CHANNEL = "dev.pinlink/background_connection"
    private var flutter: FlutterEngine? = null
    private var channel: MethodChannel? = null
    private var serviceRunning = false

    private fun preferences(context: Context) =
        context.getSharedPreferences("pinlink_background", Context.MODE_PRIVATE)

    fun enabled(context: Context) = preferences(context).getBoolean("enabled", false)

    fun allowed(context: Context) =
        Build.VERSION.SDK_INT < Build.VERSION_CODES.S ||
            context.checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) ==
            PackageManager.PERMISSION_GRANTED

    private fun state(context: Context) = mapOf(
        "enabled" to enabled(context),
        "running" to serviceRunning,
    )

    fun serviceState(context: Context, running: Boolean) {
        serviceRunning = running
        channel?.invokeMethod("stateChanged", state(context))
    }

    fun start(context: Context) {
        val intent = Intent(context, PinLinkConnectionService::class.java)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            context.startForegroundService(intent)
        } else {
            context.startService(intent)
        }
    }

    fun disable(context: Context) {
        preferences(context).edit().putBoolean("enabled", false).apply()
        context.stopService(Intent(context, PinLinkConnectionService::class.java))
        serviceState(context, false)
    }

    fun engine(context: Context): FlutterEngine {
        flutter?.let { return it }
        val app = context.applicationContext
        val engine = FlutterEngine(app)
        flutter = engine
        channel = MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL).apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "saveBot", "openBot" -> {
                        val id = call.argument<String>("device")
                        val name = call.argument<String>("name").orEmpty()
                        val valid = Regex("[a-zA-Z0-9_]{5,32}")
                        if (id == null || !id.matches(Regex("[a-fA-F0-9]{32}"))) {
                            result.success(false)
                        } else if (call.method == "saveBot") {
                            preferences(app).edit().putString("bot_$id", name.takeIf { it.matches(valid) }).apply()
                            result.success(true)
                        } else {
                            val bot = preferences(app).getString("bot_$id", null)
                            result.success(bot != null && bot.matches(valid) && runCatching {
                                app.startActivity(Intent(Intent.ACTION_VIEW, android.net.Uri.parse("https://t.me/$bot"))
                                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                            }.isSuccess)
                        }
                    }
                    "timeZoneId" -> result.success(java.util.TimeZone.getDefault().id)
                    "state" -> result.success(state(app))
                    "setEnabled" -> {
                        if (call.arguments == true) {
                            if (!allowed(app)) {
                                result.error(
                                    "bluetooth_permission",
                                    "Allow Nearby devices to enable background reconnect.",
                                    null,
                                )
                            } else {
                                try {
                                    preferences(app).edit().putBoolean("enabled", true).apply()
                                    start(app)
                                    result.success(state(app))
                                } catch (error: RuntimeException) {
                                    disable(app)
                                    result.error("background_start", error.localizedMessage, null)
                                }
                            }
                        } else {
                            disable(app)
                            result.success(state(app))
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        }
        engine.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint.createDefault())
        return engine
    }
}
