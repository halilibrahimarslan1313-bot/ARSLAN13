package com.cimenerji.cim_enerji_app

import android.content.Intent
import android.net.Uri
import android.provider.OpenableColumns
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    private val channelName = "com.cimenerji.cim_enerji_app/cad_import"
    private var cadChannel: MethodChannel? = null
    private var pendingCadFile: Map<String, Any?>? = null
    private var pendingCadImportStarted = false
    private var dartReady = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        cadChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName).also { channel ->
            channel.setMethodCallHandler { call, result ->
                if (call.method == "takePendingCadFile") {
                    val pending = pendingCadFile
                    pendingCadFile = null
                    dartReady = true
                    result.success(pending)
                    if (pendingCadImportStarted) {
                        pendingCadImportStarted = false
                        cadChannel?.invokeMethod("cadImportStarted", null)
                    }
                } else {
                    result.notImplemented()
                }
            }
        }
        handleCadIntent(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleCadIntent(intent)
    }

    private fun handleCadIntent(intent: Intent?) {
        val action = intent?.action
        if (action != Intent.ACTION_VIEW &&
            action != Intent.ACTION_SEND &&
            action != Intent.ACTION_SEND_MULTIPLE
        ) return

        val uri = when (action) {
            Intent.ACTION_VIEW -> intent.data
            Intent.ACTION_SEND -> intent.clipData?.getItemAt(0)?.uri
                ?: intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)
                ?: intent.data
            Intent.ACTION_SEND_MULTIPLE -> intent.clipData?.getItemAt(0)?.uri
                ?: intent.getParcelableExtra<ArrayList<Uri>>(Intent.EXTRA_STREAM)?.firstOrNull()
                ?: intent.data
            else -> null
        } ?: return
        val name = displayName(uri)
        val extension = name.substringAfterLast('.', "").lowercase()
        if (extension !in setOf("dxf", "dwg", "dwf")) return

        val payload = mutableMapOf<String, Any?>(
            "name" to name,
            "extension" to extension,
        )
        if (extension != "dxf") {
            deliverCadFile(payload)
            return
        }

        if (dartReady) {
            cadChannel?.invokeMethod("cadImportStarted", null)
        } else {
            pendingCadImportStarted = true
        }
        Thread({
            var imported: File? = null
            try {
                val outputFile = File.createTempFile("cad-import-", ".dxf", cacheDir)
                imported = outputFile
                val input = contentResolver.openInputStream(uri)
                    ?: throw IllegalStateException("Dosya içeriği açılamadı.")
                input.use { source ->
                    outputFile.outputStream().use { destination -> source.copyTo(destination) }
                }
                payload["path"] = outputFile.absolutePath
            } catch (error: Exception) {
                imported?.delete()
                payload["error"] = "Dosyalar uygulamasından DXF okunamadı: ${error.message}"
            }
            runOnUiThread { deliverCadFile(payload) }
        }, "cad-import-reader").start()
    }

    private fun deliverCadFile(payload: Map<String, Any?>) {
        if (dartReady) {
            cadChannel?.invokeMethod("openCadFile", payload)
        } else {
            pendingCadFile = payload
        }
    }

    private fun displayName(uri: Uri): String {
        var name = uri.lastPathSegment?.substringAfterLast('/') ?: "drawing"
        contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
            if (cursor.moveToFirst()) {
                val nameIndex = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (nameIndex >= 0) name = cursor.getString(nameIndex) ?: name
            }
        }
        return name
    }
}
