package com.wearos.ancsbridge.tools

import java.nio.ByteBuffer
import java.nio.ByteOrder

/** B7 always fits the minimum ATT payload, including contact fragments. */
data class ToolFrame(val op: Int, val id: Long, val payload: ByteArray = byteArrayOf()) {
    fun encode(): ByteArray {
        require(valid())
        return ByteBuffer.allocate(6 + payload.size).order(ByteOrder.LITTLE_ENDIAN)
            .put(1).put(op.toByte()).putInt(id.toInt()).put(payload).array()
    }

    private fun valid(): Boolean = id in 1..0xffff_ffffL && when (op) {
        1, 5, 6, 7, 8, 10, 126, 20, 21 -> payload.isEmpty()
        2 -> payload.size == 1 && payload[0].toInt() in 0..31
        3 -> payload.size == 1 && payload[0].toInt() in 0..4
        4 -> payload.size == 2 && payload[0].toInt() in listOf(0, 3, 10) && payload[1].toInt() in listOf(1, 3)
        9 -> payload.size in 3..14 && payload[1].toInt() in 1..16 && payload[0].toInt() in 0 until payload[1].toInt()
        // Optional camera extras: flags [0..31], maxZoom [1..5], zoom [1..maxZoom].
        16 -> payload.size == 3 && payload[0].toInt() in 0..31 &&
            payload[1].toInt() in 1..5 && payload[2].toInt() in 1..payload[1].toInt()
        17 -> payload.size == 1 && payload[0].toInt() in 0..10
        18 -> payload.size == 1 && payload[0].toInt() in 1..5
        19 -> payload.size == 1 && payload[0].toInt() in 0..1
        else -> false
    }

    companion object {
        fun decode(data: ByteArray): ToolFrame? {
            if (data.size !in 6..20 || data[0].toInt() != 1) return null
            val id = ByteBuffer.wrap(data).order(ByteOrder.LITTLE_ENDIAN).getInt(2).toLong() and 0xffff_ffffL
            return ToolFrame(data[1].toInt(), id, data.copyOfRange(6, data.size)).takeIf { it.valid() }
        }
    }
}
