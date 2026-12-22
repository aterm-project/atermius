package com.atermius.aterm_client

import android.app.Activity
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.hardware.usb.UsbConstants
import android.hardware.usb.UsbDevice
import android.hardware.usb.UsbDeviceConnection
import android.hardware.usb.UsbManager
import android.os.Handler
import android.os.Looper
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * USB devices handed to a remote desktop ("atermius/rdp_usb"). Lists them,
 * asks for USB access only for one the user chose (now or saved on the Host)
 * and keeps the open connection whose descriptor the RDP engine duplicates.
 * Also tells Dart ("changed") when a device or a disk comes or goes, so a
 * running session can follow. Devices are identified by vendor:product.
 */
class RdpUsbAccess(
    private val activity: Activity,
    messenger: BinaryMessenger,
    private val resumed: () -> Boolean,
) {
    private val channel = MethodChannel(messenger, "atermius/rdp_usb")
    private val usb: UsbManager? = activity.getSystemService(UsbManager::class.java)
    private val main = Handler(Looper.getMainLooper())
    private val permissionAction = "${activity.packageName}.RDP_USB_PERMISSION"
    private val connections = HashMap<String, UsbDeviceConnection>()
    private var pending: Pair<String, MethodChannel.Result>? = null
    // A lost answer must not wedge later requests.
    private val timeout = Runnable { finishPermission() }

    private val receiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            when (intent.action) {
                permissionAction -> finishPermission()
                else -> channel.invokeMethod("changed", null)
            }
        }
    }

    // Media broadcasts carry a file: path, which needs its own filter.
    private val media = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            channel.invokeMethod("changed", null)
        }
    }

    init {
        val devices = IntentFilter().apply {
            addAction(permissionAction)
            addAction(UsbManager.ACTION_USB_DEVICE_ATTACHED)
            addAction(UsbManager.ACTION_USB_DEVICE_DETACHED)
        }
        val disks = IntentFilter().apply {
            addAction(Intent.ACTION_MEDIA_MOUNTED)
            addAction(Intent.ACTION_MEDIA_UNMOUNTED)
            addAction(Intent.ACTION_MEDIA_EJECT)
            addAction(Intent.ACTION_MEDIA_REMOVED)
            addAction(Intent.ACTION_MEDIA_BAD_REMOVAL)
            addDataScheme("file")
        }
        ContextCompat.registerReceiver(activity, receiver, devices, ContextCompat.RECEIVER_NOT_EXPORTED)
        ContextCompat.registerReceiver(activity, media, disks, ContextCompat.RECEIVER_NOT_EXPORTED)
        channel.setMethodCallHandler { call, result ->
            val id = call.argument<String>("id")
            when (call.method) {
                "list" -> result.success(list())
                "open" -> if (id == null) result.error("invalid", "No device", null)
                    else open(id, call.argument<Boolean>("ask") == true, result)
                "close" -> {
                    connections.remove(id)?.close()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun id(device: UsbDevice) = "%04x:%04x".format(device.vendorId, device.productId)

    private fun find(id: String): UsbDevice? = usb?.deviceList?.values?.firstOrNull { id(it) == id }

    /** Why a device cannot be handed over, as the engine's Windows list
     * numbers it: 2 keyboard or mouse, 3 hub, 4 disk, 0 it can. */
    private fun block(device: UsbDevice): Int {
        if (device.deviceClass == UsbConstants.USB_CLASS_HUB) return 3
        var result = 0
        for (i in 0 until device.interfaceCount) {
            val face = device.getInterface(i)
            if (face.interfaceClass == UsbConstants.USB_CLASS_MASS_STORAGE) return 4
            if (face.interfaceClass == UsbConstants.USB_CLASS_HID &&
                (face.interfaceProtocol == 1 || face.interfaceProtocol == 2)) result = 2
        }
        return result
    }

    private fun list(): List<Map<String, Any?>> =
        usb?.deviceList?.values.orEmpty().distinctBy { id(it) }.sortedBy { id(it) }.map {
            mapOf(
                "id" to id(it),
                "block" to block(it),
                "manufacturer" to (it.manufacturerName ?: ""),
                "name" to (it.productName ?: ""),
            )
        }

    private fun open(id: String, ask: Boolean, result: MethodChannel.Result) {
        val manager = usb
        val device = find(id)
        if (manager == null || device == null) {
            result.error("absent", "The device is not attached", null)
            return
        }
        if (manager.hasPermission(device)) {
            finishOpen(id, result)
            return
        }
        // Android's dialog never opens over another app, and one at a time.
        if (!ask || !resumed() || pending != null) {
            result.error("permission", "USB access was not granted", null)
            return
        }
        pending = id to result
        try {
            val intent = Intent(permissionAction).setPackage(activity.packageName)
            manager.requestPermission(device, PendingIntent.getBroadcast(
                activity, 0, intent, PendingIntent.FLAG_IMMUTABLE))
            main.postDelayed(timeout, 60_000)
        } catch (_: Exception) {
            finishPermission()
        }
    }

    private fun finishPermission() {
        main.removeCallbacks(timeout)
        val (id, result) = pending ?: return
        pending = null
        // An immutable PendingIntent carries no answer; ask the manager.
        val device = find(id)
        if (device == null || usb?.hasPermission(device) != true) {
            result.error("permission", "USB access was not granted", null)
        } else {
            finishOpen(id, result)
        }
    }

    private fun finishOpen(id: String, result: MethodChannel.Result) {
        val device = find(id)
        val connection = try {
            device?.let { usb?.openDevice(it) }
        } catch (_: Exception) {
            null
        }
        if (connection == null) {
            result.error("open", "The device could not be opened", null)
            return
        }
        connections.remove(id)?.close()
        connections[id] = connection
        result.success(connection.fileDescriptor)
    }

    fun close() {
        channel.setMethodCallHandler(null)
        main.removeCallbacks(timeout)
        pending?.second?.error("permission", "Closed", null)
        pending = null
        connections.values.forEach { it.close() }
        connections.clear()
        for (registered in listOf(receiver, media)) {
            try {
                activity.unregisterReceiver(registered)
            } catch (_: Exception) {
            }
        }
    }
}
