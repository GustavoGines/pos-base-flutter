package com.sersoluciones.flutter_pos_printer_platform.usb

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.hardware.usb.UsbDevice
import android.hardware.usb.UsbManager
import android.os.Build
import android.util.Log

class UsbReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context?, intent: Intent?) {
        val safeIntent = intent ?: return
        Log.d("UsbReceiver", "Inside USB Broadcast action ${safeIntent.action}")

        if (UsbManager.ACTION_USB_DEVICE_ATTACHED == safeIntent.action) {
            val usbDevice: UsbDevice? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                safeIntent.getParcelableExtra(UsbManager.EXTRA_DEVICE, UsbDevice::class.java)
            } else {
                @Suppress("DEPRECATION")
                safeIntent.getParcelableExtra(UsbManager.EXTRA_DEVICE)
            }

            val permIntent = Intent("com.flutter_pos_printer.USB_PERMISSION").apply {
                context?.packageName?.let { setPackage(it) }
            }
            val mPermissionIndent = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                PendingIntent.getBroadcast(context, 0, permIntent, PendingIntent.FLAG_IMMUTABLE)
            } else {
                PendingIntent.getBroadcast(context, 0, permIntent, 0)
            }
            val mUSBManager = context?.getSystemService(Context.USB_SERVICE) as? UsbManager
            if (usbDevice != null) {
                mUSBManager?.requestPermission(usbDevice, mPermissionIndent)
            }
        }
    }
}
