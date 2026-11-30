package com.sersoluciones.flutter_pos_printer_platform

import android.Manifest
import android.app.Activity
import android.bluetooth.BluetoothAdapter
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.hardware.usb.UsbDevice
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.Message
import android.util.Log
import android.widget.Toast
import androidx.annotation.NonNull
import androidx.core.app.ActivityCompat
import androidx.core.app.ActivityCompat.startActivityForResult
import com.sersoluciones.flutter_pos_printer_platform.bluetooth.BluetoothConnection
import com.sersoluciones.flutter_pos_printer_platform.bluetooth.BluetoothConstants
import com.sersoluciones.flutter_pos_printer_platform.bluetooth.BluetoothService
import com.sersoluciones.flutter_pos_printer_platform.usb.USBPrinterService
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodChannel.MethodCallHandler
import io.flutter.plugin.common.MethodChannel.Result
import io.flutter.plugin.common.PluginRegistry

/** FlutterPosPrinterPlatformPlugin (Android 14+ / API 34+ lifecycle-hardened patch) */
class FlutterPosPrinterPlatformPlugin : FlutterPlugin, MethodCallHandler, PluginRegistry.RequestPermissionsResultListener,
    PluginRegistry.ActivityResultListener,
    ActivityAware {

    private val TAG = "FlutterPosPrinterPlatformPlugin"

    private var binaryMessenger: BinaryMessenger? = null

    private var channel: MethodChannel? = null
    private var messageChannel: EventChannel? = null
    private var messageUSBChannel: EventChannel? = null
    private var eventSink: EventChannel.EventSink? = null
    private var eventUSBSink: EventChannel.EventSink? = null
    private var context: Context? = null
    private var currentActivity: Activity? = null
    private var requestPermissionBT: Boolean = false
    private var isBle: Boolean = false
    private var isScan: Boolean = false
    lateinit var adapter: USBPrinterService
    private lateinit var bluetoothService: BluetoothService

    private val usbHandler = object : Handler(Looper.getMainLooper()) {
        override fun handleMessage(msg: Message) {
            super.handleMessage(msg)
            when (msg.what) {
                USBPrinterService.STATE_USB_CONNECTED -> eventUSBSink?.success(2)
                USBPrinterService.STATE_USB_CONNECTING -> eventUSBSink?.success(1)
                USBPrinterService.STATE_USB_NONE -> eventUSBSink?.success(0)
            }
        }
    }

    private val bluetoothHandler = object : Handler(Looper.getMainLooper()) {
        private val bluetoothStatus: Int
            get() = BluetoothService.bluetoothConnection?.state ?: 99

        override fun handleMessage(msg: Message) {
            super.handleMessage(msg)
            when (msg.what) {
                BluetoothConstants.MESSAGE_STATE_CHANGE -> {
                    when (bluetoothStatus) {
                        BluetoothConstants.STATE_CONNECTED -> {
                            Log.w(TAG, " -------------------------- connection BT STATE_CONNECTED ")
                            if (msg.obj != null) {
                                try {
                                    val result = msg.obj as Result?
                                    result?.success(true)
                                } catch (_: Exception) {
                                }
                            }
                            eventSink?.success(2)
                            if (this@FlutterPosPrinterPlatformPlugin::bluetoothService.isInitialized) {
                                bluetoothService.removeReconnectHandlers()
                            }
                        }
                        BluetoothConstants.STATE_CONNECTING -> {
                            Log.w(TAG, " -------------------------- connection BT STATE_CONNECTING ")
                            eventSink?.success(1)
                        }
                        BluetoothConstants.STATE_NONE -> {
                            Log.w(TAG, " -------------------------- connection BT STATE_NONE ")
                            eventSink?.success(0)
                            if (this@FlutterPosPrinterPlatformPlugin::bluetoothService.isInitialized) {
                                bluetoothService.autoConnectBt()
                            }
                        }
                        BluetoothConstants.STATE_FAILED -> {
                            Log.w(TAG, " -------------------------- connection BT STATE_FAILED ")
                            if (msg.obj != null) {
                                try {
                                    val result = msg.obj as Result?
                                    result?.success(false)
                                } catch (_: Exception) {
                                }
                            }
                            eventSink?.success(0)
                        }
                    }
                }
                BluetoothConstants.MESSAGE_WRITE -> {
                }
                BluetoothConstants.MESSAGE_READ -> {
                    val readBuf = msg.obj as? ByteArray ?: return
                    var readMessage = String(readBuf, 0, msg.arg1)
                    readMessage = readMessage.trim { it <= ' ' }
                    Log.d("bluetooth", "receive bt: $readMessage")
                }
                BluetoothConstants.MESSAGE_DEVICE_NAME -> {
                    val deviceName = msg.data.getString(BluetoothConstants.DEVICE_NAME)
                    Log.d("bluetooth", " ------------- deviceName $deviceName -----------------")
                }
                BluetoothConstants.MESSAGE_TOAST -> {
                    val bundle = msg.data
                    val ctx = context
                    if (ctx != null) {
                        bundle?.getInt(BluetoothConnection.TOAST)?.let {
                            Toast.makeText(ctx, ctx.getString(it), Toast.LENGTH_SHORT).show()
                        }
                    }
                }
                BluetoothConstants.MESSAGE_START_SCANNING -> {
                }
                BluetoothConstants.MESSAGE_STOP_SCANNING -> {
                }
                99 -> {
                }
            }
        }
    }

    override fun onAttachedToEngine(@NonNull flutterPluginBinding: FlutterPlugin.FlutterPluginBinding) {
        Log.d(TAG, "onAttachedToEngine")
        binaryMessenger = flutterPluginBinding.binaryMessenger
        context = flutterPluginBinding.applicationContext
    }

    override fun onDetachedFromEngine(@NonNull binding: FlutterPlugin.FlutterPluginBinding) {
        Log.d(TAG, "onDetachedFromEngine")
        channel?.setMethodCallHandler(null)
        messageChannel?.setStreamHandler(null)
        messageUSBChannel?.setStreamHandler(null)

        channel = null
        messageChannel = null
        messageUSBChannel = null

        if (this::bluetoothService.isInitialized) {
            bluetoothService.setHandler(null)
        }
        if (this::adapter.isInitialized) {
            adapter.setHandler(null)
            adapter.dispose()
        }
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        Log.d(TAG, "onAttachedToActivity")

        context = binding.activity.applicationContext
        currentActivity = binding.activity

        // Inicializar siempre bluetoothService primero para que ningún fallo de USB deje el lateinit sin inicializar
        bluetoothService = BluetoothService.getInstance(bluetoothHandler)
        bluetoothService.setActivity(currentActivity)

        val messenger = binaryMessenger
        if (messenger != null) {
            channel = MethodChannel(messenger, methodChannel)
            channel?.setMethodCallHandler(this)

            messageChannel = EventChannel(messenger, eventChannelBT)
            messageChannel?.setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(p0: Any?, sink: EventChannel.EventSink) {
                    eventSink = sink
                }

                override fun onCancel(p0: Any?) {
                    eventSink = null
                }
            })

            messageUSBChannel = EventChannel(messenger, eventChannelUSB)
            messageUSBChannel?.setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(p0: Any?, sink: EventChannel.EventSink) {
                    eventUSBSink = sink
                }

                override fun onCancel(p0: Any?) {
                    eventUSBSink = null
                }
            })
        }

        adapter = USBPrinterService.getInstance(usbHandler)
        try {
            adapter.init(context)
        } catch (e: Throwable) {
            Log.e(TAG, "USBPrinterService.init failed safely without crashing Activity", e)
        }

        binding.addRequestPermissionsResultListener(this)
        binding.addActivityResultListener(this)
    }

    override fun onDetachedFromActivityForConfigChanges() {
        Log.d(TAG, "onDetachedFromActivityForConfigChanges")
        currentActivity = null
        if (this::bluetoothService.isInitialized) {
            bluetoothService.setActivity(null)
        }
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        Log.d(TAG, "onReattachedToActivityForConfigChanges")
        currentActivity = binding.activity
        binding.addRequestPermissionsResultListener(this)
        binding.addActivityResultListener(this)
        if (!this::bluetoothService.isInitialized) {
            bluetoothService = BluetoothService.getInstance(bluetoothHandler)
        }
        bluetoothService.setActivity(currentActivity)
    }

    override fun onDetachedFromActivity() {
        Log.d(TAG, "onDetachedFromActivity")
        currentActivity = null
        if (this::bluetoothService.isInitialized) {
            bluetoothService.setActivity(null)
        }
    }

    override fun onMethodCall(@NonNull call: MethodCall, @NonNull result: Result) {
        isScan = false
        Log.d(TAG, "method call " + call.method.toString())
        when {
            call.method.equals("getBluetoothList") -> {
                isBle = false
                isScan = true
                if (verifyIsBluetoothIsOn()) {
                    bluetoothService.cleanHandlerBtBle()
                    channel?.let { bluetoothService.scanBluDevice(it) }
                    result.success(null)
                }
            }
            call.method.equals("getBluetoothLeList") -> {
                isBle = true
                isScan = true
                if (verifyIsBluetoothIsOn()) {
                    channel?.let { bluetoothService.scanBleDevice(it) }
                    result.success(null)
                }
            }
            call.method.equals("onStartConnection") -> {
                val address: String? = call.argument("address")
                val isBleArg: Boolean = call.argument("isBle") ?: false
                val autoConnect: Boolean = if (call.hasArgument("autoConnect")) call.argument("autoConnect") ?: false else false
                val ctx = context
                if (ctx != null && address != null && verifyIsBluetoothIsOn()) {
                    bluetoothService.setHandler(bluetoothHandler)
                    bluetoothService.onStartConnection(ctx, address, result, isBle = isBleArg, autoConnect = autoConnect)
                } else {
                    result.success(false)
                }
            }
            call.method.equals("disconnect") -> {
                try {
                    if (!this::bluetoothService.isInitialized) {
                        bluetoothService = BluetoothService.getInstance(bluetoothHandler)
                    }
                    bluetoothService.setHandler(bluetoothHandler)
                    bluetoothService.bluetoothDisconnect()
                    result.success(true)
                } catch (_: Exception) {
                    result.success(false)
                }
            }
            call.method.equals("sendDataByte") -> {
                if (verifyIsBluetoothIsOn()) {
                    bluetoothService.setHandler(bluetoothHandler)
                    val listInt: ArrayList<Int>? = call.argument("bytes")
                    if (listInt == null) {
                        result.success(false)
                        return
                    }
                    val ints = listInt.toIntArray()
                    val bytes = ints.foldIndexed(ByteArray(ints.size)) { i, a, v -> a.apply { set(i, v.toByte()) } }
                    val res = bluetoothService.sendDataByte(bytes)
                    result.success(res)
                } else {
                    result.success(false)
                }
            }
            call.method.equals("sendText") -> {
                if (verifyIsBluetoothIsOn()) {
                    val text: String? = call.argument("text")
                    if (text != null) {
                        bluetoothService.sendData(text)
                        result.success(true)
                    } else {
                        result.success(false)
                    }
                } else {
                    result.success(false)
                }
            }
            call.method.equals("getList") -> {
                if (this::bluetoothService.isInitialized) {
                    bluetoothService.cleanHandlerBtBle()
                }
                getUSBDeviceList(result)
            }
            call.method.equals("connectPrinter") -> {
                val vendor: Int? = call.argument("vendor")
                val product: Int? = call.argument("product")
                connectPrinter(vendor, product, result)
            }
            call.method.equals("close") -> {
                closeConn(result)
            }
            call.method.equals("printText") -> {
                val text: String? = call.argument("text")
                printText(text, result)
            }
            call.method.equals("printRawData") -> {
                val raw: String? = call.argument("raw")
                printRawData(raw, result)
            }
            call.method.equals("printBytes") -> {
                val bytes: ArrayList<Int>? = call.argument("bytes")
                printBytes(bytes, result)
            }
            else -> {
                result.notImplemented()
            }
        }
    }

    private fun ensureUsbAdapter(): USBPrinterService {
        if (!this::adapter.isInitialized) {
            adapter = USBPrinterService.getInstance(usbHandler)
            try {
                adapter.init(context)
            } catch (_: Throwable) {
            }
        }
        return adapter
    }

    private fun verifyIsBluetoothIsOn(): Boolean {
        if (checkPermissions()) {
            if (!this::bluetoothService.isInitialized) {
                bluetoothService = BluetoothService.getInstance(bluetoothHandler)
            }
            val btAdapter = bluetoothService.mBluetoothAdapter ?: return false
            if (!btAdapter.isEnabled) {
                if (requestPermissionBT) return false
                val enableBtIntent = Intent(BluetoothAdapter.ACTION_REQUEST_ENABLE)
                currentActivity?.let { startActivityForResult(it, enableBtIntent, PERMISSION_ENABLE_BLUETOOTH, null) }
                requestPermissionBT = true
                return false
            }
        } else {
            return false
        }
        return true
    }

    private fun getUSBDeviceList(result: Result) {
        val usbAdapter = ensureUsbAdapter()
        val list = ArrayList<HashMap<*, *>>()
        val usbDevices: List<UsbDevice> = usbAdapter.deviceList
        for (usbDevice in usbDevices) {
            val deviceMap: HashMap<String?, String?> = HashMap()
            deviceMap["name"] = usbDevice.deviceName
            deviceMap["manufacturer"] = usbDevice.manufacturerName
            deviceMap["product"] = usbDevice.productName
            deviceMap["deviceId"] = usbDevice.deviceId.toString()
            deviceMap["vendorId"] = usbDevice.vendorId.toString()
            deviceMap["productId"] = usbDevice.productId.toString()
            list.add(deviceMap)
        }
        result.success(list)
    }

    private fun connectPrinter(vendorId: Int?, productId: Int?, result: Result) {
        if (vendorId == null || productId == null) return
        val usbAdapter = ensureUsbAdapter()
        usbAdapter.setHandler(usbHandler)
        if (!usbAdapter.selectDevice(vendorId, productId)) {
            result.success(false)
        } else {
            result.success(true)
        }
    }

    private fun closeConn(result: Result) {
        val usbAdapter = ensureUsbAdapter()
        usbAdapter.setHandler(usbHandler)
        usbAdapter.closeConnectionIfExists()
        result.success(true)
    }

    private fun printText(text: String?, result: Result) {
        if (text.isNullOrEmpty()) return
        val usbAdapter = ensureUsbAdapter()
        usbAdapter.setHandler(usbHandler)
        usbAdapter.printText(text)
        result.success(true)
    }

    private fun printRawData(base64Data: String?, result: Result) {
        if (base64Data.isNullOrEmpty()) return
        val usbAdapter = ensureUsbAdapter()
        usbAdapter.setHandler(usbHandler)
        usbAdapter.printRawData(base64Data)
        result.success(true)
    }

    private fun printBytes(bytes: ArrayList<Int>?, result: Result) {
        if (bytes == null) {
            result.success(false)
            return
        }
        val usbAdapter = ensureUsbAdapter()
        usbAdapter.setHandler(usbHandler)
        usbAdapter.printBytes(bytes)
        result.success(true)
    }

    private fun checkPermissions(): Boolean {
        val permissions = mutableListOf(
            Manifest.permission.ACCESS_FINE_LOCATION,
        )

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            permissions.add(Manifest.permission.BLUETOOTH_SCAN)
            permissions.add(Manifest.permission.BLUETOOTH_CONNECT)
        }

        if (!hasPermissions(context, *permissions.toTypedArray())) {
            val act = currentActivity ?: return false
            ActivityCompat.requestPermissions(act, permissions.toTypedArray(), PERMISSION_ALL)
            return false
        }
        return true
    }

    private fun hasPermissions(context: Context?, vararg permissions: String?): Boolean {
        if (context != null) {
            for (permission in permissions) {
                if (permission != null && ActivityCompat.checkSelfPermission(context, permission) != PackageManager.PERMISSION_GRANTED) {
                    return false
                }
            }
        }
        return true
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        when (requestCode) {
            PERMISSION_ENABLE_BLUETOOTH -> {
                requestPermissionBT = false
                Log.d(TAG, "PERMISSION_ENABLE_BLUETOOTH PERMISSION_GRANTED resultCode $resultCode")
                if (resultCode == Activity.RESULT_OK && isScan && this::bluetoothService.isInitialized) {
                    channel?.let { ch ->
                        if (isBle) bluetoothService.scanBleDevice(ch) else bluetoothService.scanBluDevice(ch)
                    }
                }
                return true
            }
        }
        return false
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray): Boolean {
        Log.d(TAG, " --- requestCode $requestCode")
        when (requestCode) {
            PERMISSION_ALL -> {
                var grant = grantResults.isNotEmpty()
                grantResults.forEach { permission ->
                    val permissionGranted = permission == PackageManager.PERMISSION_GRANTED
                    Log.d(TAG, " --- requestCode $requestCode permission $permission permissionGranted $permissionGranted")
                    if (!permissionGranted) grant = false
                }
                if (!grant) {
                    context?.let { Toast.makeText(it, R.string.not_permissions, Toast.LENGTH_LONG).show() }
                } else {
                    if (verifyIsBluetoothIsOn() && isScan && this::bluetoothService.isInitialized) {
                        channel?.let { ch ->
                            if (isBle) bluetoothService.scanBleDevice(ch) else bluetoothService.scanBluDevice(ch)
                        }
                    }
                }
                return true
            }
        }
        return false
    }

    companion object {
        const val PERMISSION_ALL = 1
        const val PERMISSION_ENABLE_BLUETOOTH = 999
        const val methodChannel = "com.sersoluciones.flutter_pos_printer_platform"
        const val eventChannelBT = "com.sersoluciones.flutter_pos_printer_platform/bt_state"
        const val eventChannelUSB = "com.sersoluciones.flutter_pos_printer_platform/usb_state"
    }
}
