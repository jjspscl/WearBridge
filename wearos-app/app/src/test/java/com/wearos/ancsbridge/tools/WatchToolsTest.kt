package com.wearos.ancsbridge.tools

import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test

class WatchToolsTest {
    private val writes = mutableListOf<ToolFrame>()
    private val watch = WatchTools

    @Before fun connect() {
        watch.beginSession { writes.add(requireNotNull(ToolFrame.decode(it))) }
        assertEquals(1, writes.single().op)
    }

    @After fun disconnect() = watch.disconnected()

    @Test fun resyncRequiresFreshHelloAndDoesNotReplayCommands() {
        grant(31)
        watch.receive(ToolFrame(9, 42, byteArrayOf(0, 1, 65, 0, 49)))
        watch.startCapture(0, 1)
        writes.clear()
        watch.receive(requireNotNull(ToolFrame.decode(byteArrayOf(1, 126, 1, 0, 0, 0))))
        assertEquals(1, writes.single().op)
        assertTrue(watch.outstanding.isEmpty())
        assertTrue(watch.contacts.isEmpty())
        assertFalse(watch.canCapture())
        val fresh = writes.single().id
        watch.receive(ToolFrame(126, 1))
        assertEquals(listOf(fresh, fresh), writes.map { it.id })
        watch.receive(ToolFrame(2, fresh, byteArrayOf(7)))
        assertTrue(watch.canCapture())
    }

    private fun grant(mask: Int) = watch.receive(ToolFrame(2, watch.helloId, byteArrayOf(mask.toByte())))

    @Test fun requireCurrentStateAndMatchingCompletion() {
        watch.receive(ToolFrame(2, watch.helloId + 1, byteArrayOf(31)))
        assertFalse(watch.canCapture())
        grant(3)
        assertFalse(watch.canCapture())
        grant(7)
        assertTrue(watch.startCapture(10, 3))
        val capture = writes.last()
        assertArrayEquals(byteArrayOf(10, 3), capture.payload)
        assertFalse(watch.startCapture(0, 1))
        watch.receive(ToolFrame(3, capture.id + 1, byteArrayOf(0)))
        assertNull(watch.lastResult)
        watch.receive(ToolFrame(3, capture.id, byteArrayOf(0)))
        assertEquals("Capture: done", watch.lastResult)
        assertTrue(watch.outstanding.isEmpty())
    }

    @Test fun contactReassemblyAndRevocation() {
        val head = ToolFrame(9, 42, byteArrayOf(0, 2, 65, 0))
        val tail = ToolFrame(9, 42, byteArrayOf(1, 2, 49))
        grant(17)
        watch.receive(head)
        assertTrue(watch.contacts.isEmpty())
        watch.receive(tail)
        assertEquals(WatchTools.Contact("A", "1"), watch.contacts.single())
        assertEquals(42L, writes.last().id)
        assertArrayEquals(byteArrayOf(0), writes.last().payload)
        watch.receive(head)
        watch.receive(tail)
        assertEquals(1, watch.contacts.size)
        watch.receive(head.copy(id = 43))
        grant(1)
        grant(17)
        watch.receive(tail.copy(id = 43))
        assertTrue(watch.contacts.isEmpty())
        watch.receive(ToolFrame(9, 44, byteArrayOf(0, 1, -1, 0, 49)))
        assertArrayEquals(byteArrayOf(3), writes.last().payload)
        assertTrue(watch.contacts.isEmpty())
    }

    @Test fun disconnectClearsPrivateStateAndDisablesTools() {
        grant(31)
        watch.receive(ToolFrame(9, 42, byteArrayOf(0, 1, 65, 0, 49)))
        assertTrue(watch.startRemoteRing())
        assertFalse(watch.startRemoteRing())
        watch.disconnected()
        assertFalse(watch.ringRemote)
        assertFalse(watch.canCapture())
        assertTrue(watch.contacts.isEmpty())
        assertTrue(watch.outstanding.isEmpty())
    }
}
