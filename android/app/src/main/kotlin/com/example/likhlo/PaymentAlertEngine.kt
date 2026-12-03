package com.example.likhlo

import android.content.Context
import android.content.Intent
import androidx.annotation.MainThread
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel

/** The alert listener and Activity use the same app engine and ledger writer. */
internal object PaymentAlertEngine {
    private var engine: FlutterEngine? = null
    private var channel: MethodChannel? = null

    @MainThread
    fun get(context: Context): FlutterEngine {
        engine?.let { return it }
        val app = context.applicationContext
        val created = FlutterEngine(app)
        val alerts = MethodChannel(created.dartExecutor.binaryMessenger, "com.likhlo/payment_alerts")
        val inbox = app.getSharedPreferences(PaymentAlertListener.STORE, Context.MODE_PRIVATE)
        channel = alerts
        alerts.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "enabled" -> result.success(inbox.getBoolean("enabled", false))
                    "access" -> {
                        val component = android.content.ComponentName(app, PaymentAlertListener::class.java)
                        val listeners = android.provider.Settings.Secure.getString(app.contentResolver, "enabled_notification_listeners").orEmpty()
                        result.success(listeners.split(":").any { android.content.ComponentName.unflattenFromString(it) == component })
                    }
                    "configure" -> {
                        val enabled = call.arguments == true
                        val edit = inbox.edit()
                        if (!enabled) edit.clear()
                        edit.putBoolean("enabled", enabled).apply()
                        result.success(null)
                    }
                    "openAccess" -> {
                        app.startActivity(Intent(android.provider.Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS).apply {
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        })
                        result.success(null)
                    }
                    "pending" -> result.success(inbox.all.filterKeys { it.startsWith("event/") })
                    "ack" -> {
                        val key = call.arguments as? String
                        if (key != null && key.startsWith("event/")) inbox.edit().remove(key).apply()
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.error("alert_inbox", e.localizedMessage, null)
            }
        }
        engine = created
        created.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint.createDefault())
        return created
    }

    @MainThread
    fun notifyPending(context: Context) {
        if (engine == null) {
            get(context)
        } else {
            channel?.invokeMethod("changed", null)
        }
    }
}
