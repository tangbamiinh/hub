package com.psyche.kelivo

import android.app.Activity
import android.content.Context
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.os.Build
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Exposes the phone's audio devices to the realtime interpreter, so a session
 * can run on a headset instead of the speaker -- which is the difference
 * between the recogniser hearing the room and hearing the phone's own voice.
 *
 * Selection goes through the *communication* route: the interpreter plays its
 * replies with USAGE_VOICE_COMMUNICATION and records with
 * VOICE_COMMUNICATION, so both follow `setCommunicationDevice` on API 31+.
 * Older releases only get the legacy speakerphone flag.
 */
class AudioRoutePlugin(
    private val activity: Activity,
    messenger: BinaryMessenger,
) : MethodChannel.MethodCallHandler {
    private val channel = MethodChannel(messenger, CHANNEL)
    private val audioManager =
        activity.getSystemService(Context.AUDIO_SERVICE) as AudioManager

    init {
        channel.setMethodCallHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "list" -> result.success(
                mapOf(
                    "inputs" to describe(AudioManager.GET_DEVICES_INPUTS),
                    "outputs" to describe(AudioManager.GET_DEVICES_OUTPUTS),
                    "selectable" to (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S),
                ),
            )
            "select" -> result.success(
                select(
                    inputId = call.argument<Int>("inputId"),
                    outputId = call.argument<Int>("outputId"),
                ),
            )
            "clear" -> {
                clear()
                result.success(true)
            }
            else -> result.notImplemented()
        }
    }

    private fun describe(direction: Int): List<Map<String, Any?>> =
        audioManager.getDevices(direction).map { device ->
            mapOf(
                "id" to device.id,
                "label" to label(device),
                "type" to typeName(device.type),
                "isInput" to (device.isSource),
                "isOutput" to (device.isSink),
            )
        }

    private fun select(inputId: Int?, outputId: Int?): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) {
            // Only the speaker flag exists here; input routing is impossible.
            if (inputId != null) return false
            audioManager.mode = AudioManager.MODE_IN_COMMUNICATION
            audioManager.isSpeakerphoneOn = outputId != null && isSpeaker(outputId)
            return true
        }
        if (inputId == null && outputId == null) {
            clear()
            return true
        }
        audioManager.mode = AudioManager.MODE_IN_COMMUNICATION
        var applied = false
        // One device at a time: the route is a property of the session, and the
        // headset's mic and earpiece are the same physical choice.
        val wanted = outputId ?: inputId
        val device = findDevice(wanted)
        if (device != null) {
            applied = audioManager.setCommunicationDevice(device)
        }
        if (!applied && outputId != null) {
            audioManager.isSpeakerphoneOn = isSpeaker(outputId)
            applied = true
        }
        return applied
    }

    private fun clear() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            audioManager.clearCommunicationDevice()
        }
        audioManager.isSpeakerphoneOn = false
        audioManager.mode = AudioManager.MODE_NORMAL
    }

    private fun findDevice(id: Int?): AudioDeviceInfo? {
        if (id == null) return null
        val all = audioManager.getDevices(AudioManager.GET_DEVICES_INPUTS) +
            audioManager.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
        return all.firstOrNull { it.id == id }
    }

    private fun isSpeaker(id: Int): Boolean =
        findDevice(id)?.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER

    private fun label(device: AudioDeviceInfo): String {
        val product = device.productName?.toString()?.trim().orEmpty()
        val kind = typeName(device.type)
        return if (product.isEmpty() || product.equals(kind, ignoreCase = true)) {
            kind
        } else {
            "$kind · $product"
        }
    }

    private fun typeName(type: Int): String = when (type) {
        AudioDeviceInfo.TYPE_BUILTIN_MIC -> "Phone microphone"
        AudioDeviceInfo.TYPE_BUILTIN_SPEAKER -> "Speaker"
        AudioDeviceInfo.TYPE_BUILTIN_EARPIECE -> "Earpiece"
        AudioDeviceInfo.TYPE_WIRED_HEADSET -> "Wired headset"
        AudioDeviceInfo.TYPE_WIRED_HEADPHONES -> "Wired headphones"
        AudioDeviceInfo.TYPE_BLUETOOTH_SCO -> "Bluetooth headset"
        AudioDeviceInfo.TYPE_BLUETOOTH_A2DP -> "Bluetooth audio"
        AudioDeviceInfo.TYPE_USB_DEVICE -> "USB audio"
        AudioDeviceInfo.TYPE_USB_HEADSET -> "USB headset"
        AudioDeviceInfo.TYPE_HEARING_AID -> "Hearing aid"
        AudioDeviceInfo.TYPE_TELEPHONY -> "Telephony"
        else -> "Audio device $type"
    }

    companion object {
        private const val CHANNEL = "hub/audio_route"
    }
}
