package com.example.likhlo

import android.app.Notification
import android.content.Context
import android.provider.Telephony
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import org.json.JSONObject
import java.util.UUID

/** Opt-in, device-local handoff. Only new individual alerts from the selected
 * SMS sources or the JazzCash application reach the import parser. */
class PaymentAlertListener : NotificationListenerService() {
    companion object {
        const val STORE = "likhlo_alert_inbox"
    }

    override fun onListenerConnected() {
        val prefs = getSharedPreferences(STORE, Context.MODE_PRIVATE)
        if (prefs.getBoolean("enabled", false) && prefs.all.keys.any { it.startsWith("event/") }) {
            PaymentAlertEngine.notifyPending(this)
        }
    }

    override fun onNotificationPosted(sbn: StatusBarNotification) {
        val prefs = getSharedPreferences(STORE, Context.MODE_PRIVATE)
        if (!prefs.getBoolean("enabled", false)) return
        val n = sbn.notification
        if ((n.flags and Notification.FLAG_GROUP_SUMMARY) != 0) return
        val extras = n.extras ?: return
        val title = extras.getCharSequence(Notification.EXTRA_TITLE)?.toString()?.trim() ?: ""
        val source = when {
            sbn.packageName == "com.techlogix.mobilinkcustomer" -> "JazzCash"
            sbn.packageName == Telephony.Sms.getDefaultSmsPackage(this) && title == "8558" -> "JazzCash"
            sbn.packageName == Telephony.Sms.getDefaultSmsPackage(this) && title == "18258" -> "UBL"
            sbn.packageName == Telephony.Sms.getDefaultSmsPackage(this) && title.equals("Easypaisa", ignoreCase = true) -> "Easypaisa"
            else -> return
        }
        val body = (extras.getCharSequence(Notification.EXTRA_BIG_TEXT)
            ?: extras.getCharSequence(Notification.EXTRA_TEXT) ?: return).toString()
        if (body.length > 2000 || !Regex("""(?i)\b(?:PKR|Rs\.?)\s*\d""").containsMatchIn(body) ||
            Regex("""(?i)\b(?:OTP|PIN|password|verification|offer|win|apply|code)\b""").containsMatchIn(body)) return
        val id = UUID.nameUUIDFromBytes((source + "|" + body).toByteArray()).toString()
        val key = "event/$id"
        if (prefs.contains(key)) return
        val value = JSONObject().put("source", source).put("body", body)
            .put("channel", if (sbn.packageName == Telephony.Sms.getDefaultSmsPackage(this)) "SMS" else "JazzCash app")
            .put("at", sbn.postTime).toString()
        if (prefs.edit().putString(key, value).commit()) {
            PaymentAlertEngine.notifyPending(this)
        }
    }
}
