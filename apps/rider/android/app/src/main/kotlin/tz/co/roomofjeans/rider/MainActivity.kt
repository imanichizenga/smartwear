package tz.co.roomofjeans.rider

import android.annotation.SuppressLint
import android.content.ActivityNotFoundException
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * M10 §5 — the battery-optimisation guide's native side (`tz.co.roomofjeans.rider/battery`):
 *  * `info` → manufacturer, brand, model, SDK and whether the app is already exempt from battery optimisation;
 *  * `requestIgnore` → the system "Let app always run in background?" dialog (REQUEST_IGNORE_BATTERY_OPTIMIZATIONS —
 *    allowed for apps whose core function is continuous location during a delivery; see docs/QA_CHECKLIST.md);
 *  * `openVendor` → the manufacturer's auto-start / background screen (Transsion, Xiaomi, Samsung, Oppo/realme/
 *    OnePlus), falling back to this app's system settings page when that screen isn't there.
 */
class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "tz.co.roomofjeans.rider/battery").setMethodCallHandler { call, result ->
            when (call.method) {
                "info" -> result.success(
                    mapOf(
                        "manufacturer" to Build.MANUFACTURER.orEmpty(),
                        "brand" to Build.BRAND.orEmpty(),
                        "model" to Build.MODEL.orEmpty(),
                        "sdk" to Build.VERSION.SDK_INT,
                        "ignoring" to isIgnoring(),
                    ),
                )
                "requestIgnore" -> result.success(requestIgnore())
                "openVendor" -> result.success(openVendor())
                "openAppSettings" -> result.success(openAppDetails())
                else -> result.notImplemented()
            }
        }
    }

    private fun isIgnoring(): Boolean {
        val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
        return pm.isIgnoringBatteryOptimizations(packageName)
    }

    @SuppressLint("BatteryLife")
    private fun requestIgnore(): Boolean {
        if (isIgnoring()) return true
        return start(Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, Uri.parse("package:$packageName"))) ||
            start(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
    }

    private fun openVendor(): Boolean {
        val m = (Build.MANUFACTURER.orEmpty() + " " + Build.BRAND.orEmpty()).lowercase()
        val candidates = when {
            listOf("tecno", "infinix", "itel", "transsion").any { it in m } -> listOf(
                ComponentName("com.transsion.phonemaster", "com.cyin.himgr.autostart.AutoStartActivity"),
                ComponentName("com.transsion.phonemanager", "com.itel.autobootmanager.activity.AutoBootMgrActivity"),
            )
            listOf("xiaomi", "redmi", "poco").any { it in m } -> listOf(
                ComponentName("com.miui.securitycenter", "com.miui.permcenter.autostart.AutoStartManagementActivity"),
                ComponentName("com.miui.powerkeeper", "com.miui.powerkeeper.ui.HiddenAppsConfigActivity"),
            )
            "samsung" in m -> listOf(
                ComponentName("com.samsung.android.lool", "com.samsung.android.sm.battery.ui.BatteryActivity"),
                ComponentName("com.samsung.android.sm", "com.samsung.android.sm.battery.ui.BatteryActivity"),
            )
            listOf("oppo", "realme", "oneplus").any { it in m } -> listOf(
                ComponentName("com.coloros.safecenter", "com.coloros.safecenter.permission.startup.StartupAppListActivity"),
                ComponentName("com.coloros.safecenter", "com.coloros.safecenter.startupapp.StartupAppListActivity"),
                ComponentName("com.oppo.safe", "com.oppo.safe.permission.startup.StartupAppListActivity"),
            )
            else -> emptyList()
        }
        for (c in candidates) {
            if (start(Intent().setComponent(c))) return true
        }
        return openAppDetails()
    }

    private fun openAppDetails(): Boolean = start(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName")))

    private fun start(i: Intent): Boolean = try {
        startActivity(i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        true
    } catch (e: ActivityNotFoundException) {
        false
    } catch (e: SecurityException) {
        false
    }
}
