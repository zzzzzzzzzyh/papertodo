package com.papertodo.mobile

import android.os.Build
import android.app.Activity
import android.appwidget.AppWidgetManager
import android.content.ComponentName
import android.content.Intent
import java.io.ByteArrayOutputStream
import androidx.core.app.ActivityCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    companion object {
        internal const val OPEN_WIDGET_ID = "openWidgetId"
        internal const val ADD_WIDGET_TODO = "addWidgetTodo"
        internal const val OPEN_WIDGET_PAPER = "openWidgetPaper"
        internal const val OPEN_WIDGET_ITEM = "openWidgetItem"
    }

    private var widgetNavigation: MethodChannel? = null
    private var cleanupCompanion: (() -> Unit)? = null
    private var knowledgeBridge: KnowledgeBridge? = null
    private val permissionResults = mutableListOf<MethodChannel.Result>()
    private var transferResult: MethodChannel.Result? = null
    private var exportText: String? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        knowledgeBridge = KnowledgeBridge(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
        cleanupCompanion = CompanionBridge.attach(
            applicationContext,
            flutterEngine,
            openWidgetPicker = { startActivity(Intent(this, WidgetPaperPicker::class.java)) }
        )
        widgetNavigation = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.papertodo.mobile/widget_navigation")
            .also { channel ->
                channel.setMethodCallHandler { call, result ->
                    if (call.method == "takePaper") result.success(takeWidgetPaper())
                    else result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.papertodo.mobile/backup").setMethodCallHandler { call, result ->
            if (transferResult != null) { result.error("busy", "A file transfer is already open", null); return@setMethodCallHandler }
            when (call.method) {
                "export" -> {
                    transferResult = result
                    exportText = call.arguments as String
                    startActivityForResult(Intent(Intent.ACTION_CREATE_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE)
                        .setType("application/json").putExtra(Intent.EXTRA_TITLE, "PaperTodo-backup.json"), 501)
                }
                "import" -> {
                    transferResult = result
                    startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("application/json"), 502)
                }
                else -> result.notImplemented()
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.papertodo.mobile/notifications")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "hasPermission" -> result.success(CompanionNotifications.permitted(this))
                    "requestPermission" -> {
                        if (CompanionNotifications.permitted(this) || Build.VERSION.SDK_INT < 33) {
                            result.success(CompanionNotifications.permitted(this))
                        } else {
                            permissionResults.add(result)
                            if (permissionResults.size == 1) ActivityCompat.requestPermissions(this,
                                arrayOf(android.Manifest.permission.POST_NOTIFICATIONS), 101)
                        }
                    }
                    "showNotification" -> result.success(CompanionNotifications.show(this,
                        call.argument<Int>("id") ?: 9999,
                        call.argument<String>("title") ?: "PaperTodo",
                        call.argument<String>("body") ?: ""))
                    else -> result.notImplemented()
                }
            }
    }
    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == 101) {
            val granted = CompanionNotifications.permitted(this)
            for (result in permissionResults) result.success(granted)
            permissionResults.clear()
            CompanionNotifications.refresh(this)
        }
    }
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        // An unrelated launch must not replace a widget tap still waiting for Flutter.
        if (intent.hasExtra(OPEN_WIDGET_ID)) {
            setIntent(intent)
            widgetNavigation?.invokeMethod("openPaper", null)
        }
    }

    private fun takeWidgetPaper(): Map<String, Any?>? {
        val launch = intent ?: return null
        val id = launch.getIntExtra(OPEN_WIDGET_ID, AppWidgetManager.INVALID_APPWIDGET_ID)
        val add = launch.getBooleanExtra(ADD_WIDGET_TODO, false)
        val paper = launch.getStringExtra(OPEN_WIDGET_PAPER)
        val item = launch.getStringExtra(OPEN_WIDGET_ITEM)
        launch.removeExtra(OPEN_WIDGET_ID)
        launch.removeExtra(ADD_WIDGET_TODO)
        launch.removeExtra(OPEN_WIDGET_PAPER)
        launch.removeExtra(OPEN_WIDGET_ITEM)
        if (id == AppWidgetManager.INVALID_APPWIDGET_ID) return null
        val widgets = AppWidgetManager.getInstance(this)
            .getAppWidgetIds(ComponentName(this, PaperTodoWidget::class.java))
        return if (id in widgets) mapOf(
            "paperId" to (paper ?: WidgetPaperPicker.selected(this, id)),
            "itemId" to item, "add" to add,
        ) else null
    }

    override fun onStart() { super.onStart(); CompanionBridge.foreground = true; knowledgeBridge?.setForeground(true) }
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != 501 && requestCode != 502) return
        val result = transferResult ?: return
        transferResult = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) { exportText = null; result.success(if (requestCode == 501) false else null); return }
        val text = exportText
        exportText = null
        Thread {
            try {
                val response: Any? = if (requestCode == 501) {
                    contentResolver.openOutputStream(uri, "wt")!!.use { it.write(text!!.toByteArray(Charsets.UTF_8)) }
                    true
                } else {
                    contentResolver.openInputStream(uri)!!.use { stream ->
                        val output = ByteArrayOutputStream()
                        val buffer = ByteArray(8192)
                        while (true) {
                            val count = stream.read(buffer)
                            if (count < 0) break
                            require(output.size() + count <= 32 * 1024 * 1024) { "Backup exceeds 32 MB" }
                            output.write(buffer, 0, count)
                        }
                        output.toString("UTF-8")
                    }
                }
                runOnUiThread { result.success(response) }
            } catch (error: Exception) { runOnUiThread { result.error("transfer", error.message, null) } }
        }.start()
    }
    override fun onStop() { CompanionBridge.foreground = false; knowledgeBridge?.setForeground(false); super.onStop() }
    override fun onTrimMemory(level: Int) {
        super.onTrimMemory(level)
        if (level >= android.content.ComponentCallbacks2.TRIM_MEMORY_RUNNING_LOW) knowledgeBridge?.releaseModel()
    }
    override fun onDestroy() {
        super.onDestroy()
        widgetNavigation?.setMethodCallHandler(null)
        widgetNavigation = null
        cleanupCompanion?.invoke(); cleanupCompanion = null
        knowledgeBridge?.close(); knowledgeBridge = null
    }
}
