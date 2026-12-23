package com.orvian.orvian

import android.content.ActivityNotFoundException
import android.content.Intent
import android.provider.AlarmClock
import android.provider.CalendarContract
import android.provider.MediaStore
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.text.Normalizer

/** Acciones que solo existen como Intents de Android. Cada una responde lo que ocurrió de verdad. */
class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "orvian/device").setMethodCallHandler { call, result ->
            try {
                val reply = handle(call)
                if (reply == null) result.notImplemented() else result.success(reply)
            } catch (e: ActivityNotFoundException) {
                result.success(reply("failed", "No hay ninguna aplicación instalada que pueda hacerlo."))
            } catch (e: SecurityException) {
                result.success(reply("failed", "Android no permitió la acción: ${e.message}"))
            } catch (e: Exception) {
                result.error("device", e.message, null)
            }
        }
    }

    private fun reply(status: String, detail: String = "") = mapOf("status" to status, "detail" to detail)

    private fun handle(call: MethodCall): Map<String, String>? = when (call.method) {
        "open_app" -> openApp(call.argument<String>("name").orEmpty())
        "set_alarm" -> {
            startActivity(Intent(AlarmClock.ACTION_SET_ALARM)
                .putExtra(AlarmClock.EXTRA_HOUR, call.argument<Int>("hour"))
                .putExtra(AlarmClock.EXTRA_MINUTES, call.argument<Int>("minute"))
                .putExtra(AlarmClock.EXTRA_MESSAGE, call.argument<String>("label") ?: "Orvian")
                .putExtra(AlarmClock.EXTRA_SKIP_UI, true))
            reply("done", "La app Reloj aceptó la petición. Android no devuelve una confirmación posterior.")
        }
        "set_timer" -> {
            startActivity(Intent(AlarmClock.ACTION_SET_TIMER)
                .putExtra(AlarmClock.EXTRA_LENGTH, call.argument<Int>("seconds"))
                .putExtra(AlarmClock.EXTRA_MESSAGE, call.argument<String>("label") ?: "Orvian")
                .putExtra(AlarmClock.EXTRA_SKIP_UI, true))
            reply("done", "La app Reloj aceptó la petición. Android no devuelve una confirmación posterior.")
        }
        "open_camera" -> {
            startActivity(Intent(
                if (call.argument<Boolean>("video") == true) MediaStore.INTENT_ACTION_VIDEO_CAMERA
                else MediaStore.INTENT_ACTION_STILL_IMAGE_CAMERA))
            reply("done", "Cámara abierta. La foto la hace el usuario.")
        }
        "add_calendar_event" -> {
            startActivity(Intent(Intent.ACTION_INSERT).setData(CalendarContract.Events.CONTENT_URI)
                .putExtra(CalendarContract.Events.TITLE, call.argument<String>("title"))
                .putExtra(CalendarContract.EXTRA_EVENT_BEGIN_TIME, call.argument<Number>("start_ms")!!.toLong())
                .putExtra(CalendarContract.EXTRA_EVENT_END_TIME, call.argument<Number>("end_ms")!!.toLong())
                .putExtra(CalendarContract.Events.EVENT_LOCATION, call.argument<String>("location")))
            reply("needs_user", "Evento preparado en el calendario; falta que el usuario pulse guardar.")
        }
        else -> null
    }

    private fun plain(s: String) = Normalizer.normalize(s.lowercase().trim(), Normalizer.Form.NFD)
        .replace(Regex("\\p{Mn}+"), "")

    private fun openApp(name: String): Map<String, String> {
        val wanted = plain(name)
        if (wanted.isEmpty()) return reply("failed", "Falta el nombre de la aplicación.")
        val apps = packageManager
            .queryIntentActivities(Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER), 0)
            .map { it.loadLabel(packageManager).toString() to it.activityInfo.packageName }
        val exact = apps.filter { plain(it.first) == wanted }
        val found = exact.ifEmpty { apps.filter { plain(it.first).contains(wanted) } }.distinctBy { it.second }
        if (found.isEmpty()) return reply("failed", "«$name» no está instalada.")
        if (found.size > 1 && exact.isEmpty()) {
            return reply("failed", "Hay varias coincidencias: ${found.take(6).joinToString { it.first }}. Pregunta cuál.")
        }
        val (label, pkg) = found.first()
        val launch = packageManager.getLaunchIntentForPackage(pkg)
            ?: return reply("failed", "Android no permite abrir «$label».")
        startActivity(launch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        return reply("done", "$label abierta.")
    }
}
