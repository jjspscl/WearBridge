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

    // MARK: camera extras (synthetic CAMERA_STATE, countdown, zoom, flash, video)

    companion object {
        const val ARMED = 1
        const val RECORDING = 2
        const val FLASH_SUPPORTED = 4
        const val FLASH_ON = 8
    }

    private fun camera(flags: Int, max: Int, zoom: Int) = watch.receive(
        ToolFrame(16, watch.helloId, byteArrayOf(flags.toByte(), max.toByte(), zoom.toByte()))
    )

    private fun complete(id: Long, status: Int) =
        watch.receive(ToolFrame(3, id, byteArrayOf(status.toByte())))

    @Test fun extrasRequireTrustedGrantReadyAndCurrentState() {
        camera(ARMED or FLASH_SUPPORTED, 5, 1) // no grant: state not exposed
        assertEquals(0, watch.zoom)
        assertEquals(0, watch.maxZoom)
        grant(1) // trusted, camera not allowed
        camera(ARMED or FLASH_SUPPORTED, 5, 1)
        assertEquals(0, watch.maxZoom)
        assertFalse(watch.startZoom(2))
        grant(3) // camera allowed, not ready
        camera(ARMED or FLASH_SUPPORTED, 5, 1)
        assertEquals(0, watch.maxZoom)
        assertFalse(watch.startZoom(2))
        grant(7)
        camera(ARMED or FLASH_SUPPORTED, 5, 1)
        assertEquals(5, watch.maxZoom)
        assertEquals(1, watch.zoom)
        val before = writes.size
        assertTrue(watch.startZoom(2))
        assertEquals(before + 1, writes.size)
        assertEquals(18, writes.last().op)
        assertArrayEquals(byteArrayOf(2), writes.last().payload)
    }

    @Test fun zoomRangeAndFlashCapabilityAreEnforced() {
        grant(7)
        camera(ARMED, 3, 2) // flash not supported
        assertFalse(watch.startFlash(true))
        assertFalse(watch.startZoom(0))
        assertFalse(watch.startZoom(4)) // above maxZoom 3
        assertTrue(watch.startZoom(3))
        camera(ARMED or FLASH_SUPPORTED or FLASH_ON, 3, 2)
        assertTrue(watch.flashOn)
        val before = writes.size
        assertTrue(watch.startFlash(false))
        assertEquals(before + 1, writes.size)
        assertEquals(19, writes.last().op)
        assertArrayEquals(byteArrayOf(0), writes.last().payload)
    }

    @Test fun videoIsOptInAndResultGated() {
        grant(7)
        camera(FLASH_SUPPORTED, 5, 1) // not armed
        assertFalse(watch.startVideo())
        assertFalse(watch.stopVideo())
        camera(ARMED or FLASH_SUPPORTED, 5, 1)
        assertTrue(watch.startVideo())
        assertEquals(20, writes.last().op)
        assertTrue(writes.last().payload.isEmpty())
        assertFalse(watch.isRecording) // no RESULT yet
        assertFalse(watch.startVideo()) // already pending
        complete(writes.last().id, 3) // failed save
        assertFalse(watch.isRecording)

        assertTrue(watch.startVideo())
        val startId = writes.last().id
        camera(ARMED or RECORDING or 16, 5, 1)
        assertTrue(watch.isRecording)
        assertFalse(watch.startCapture(0, 1))
        assertFalse(watch.startZoom(2))
        assertFalse(watch.startFlip())
        assertTrue(watch.stopVideo())
        assertEquals(21, writes.last().op)
        assertTrue(writes.last().payload.isEmpty())
        assertTrue(watch.isRecording)
        camera(ARMED or 16, 5, 1) // stopped, Photos still pending
        assertTrue(watch.outstanding.containsKey(startId))
        complete(startId, 0)
        complete(writes.last().id, 0)
        camera(ARMED, 5, 1)
        assertEquals("Video saved to Photos", watch.lastResult)
        assertFalse(watch.isRecording)
        assertFalse(watch.stopVideo())
    }

    @Test fun closingPreviewRetainsPendingSaveButRevocationDropsIt() {
        grant(7)
        camera(ARMED, 2, 1)
        assertTrue(watch.startVideo())
        val id = writes.last().id
        grant(3)
        assertFalse(watch.canExtras())
        assertTrue(watch.outstanding.containsKey(id))
        complete(id, 0)
        assertEquals("Video saved to Photos", watch.lastResult)
        grant(7)
        camera(ARMED, 2, 1)
        assertTrue(watch.startVideo())
        val revoked = writes.last().id
        grant(1)
        assertFalse(watch.outstanding.containsKey(revoked))
    }

    @Test fun staleAndInvalidCameraStateIsIgnored() {
        grant(7)
        camera(ARMED or FLASH_SUPPORTED, 5, 2)
        watch.receive(ToolFrame(16, watch.helloId + 1, byteArrayOf(ARMED.toByte(), 5, 4))) // stale HELLO
        camera(32, 5, 4) // flags > 31
        camera(ARMED, 0, 0) // maxZoom 0
        camera(ARMED, 3, 4) // zoom > maxZoom
        watch.receive(ToolFrame(16, watch.helloId, byteArrayOf(ARMED.toByte(), 5))) // short
        assertEquals(2, watch.zoom)
        assertEquals(5, watch.maxZoom)
        camera(ARMED or FLASH_SUPPORTED, 5, 5) // duplicate ID accepted as fresh state
        assertEquals(5, watch.zoom)
    }

    @Test fun revocationClearsCameraExtras() {
        grant(7)
        camera(ARMED or RECORDING or FLASH_SUPPORTED or FLASH_ON, 5, 3)
        assertTrue(watch.isRecording)
        assertTrue(watch.flashOn)
        assertEquals(3, watch.zoom)

        grant(3) // camera ready lost
        assertEquals(0, watch.zoom)
        assertEquals(0, watch.maxZoom)
        assertFalse(watch.flashOn)
        assertFalse(watch.isRecording)
        assertEquals(0, watch.countdownSeconds)
        assertFalse(watch.startZoom(2))
        assertFalse(watch.startVideo())
    }

    @Test fun countdownAppliesOnlyToOutstandingCapture() {
        grant(7)
        camera(0, 1, 1)
        assertTrue(watch.startCapture(10, 1))
        val captureId = writes.last().id
        watch.receive(ToolFrame(17, captureId, byteArrayOf(5)))
        assertEquals(5, watch.countdownSeconds)
        watch.receive(ToolFrame(17, captureId + 1, byteArrayOf(4))) // wrong ID
        watch.receive(ToolFrame(17, captureId, byteArrayOf(11))) // above range
        watch.receive(ToolFrame(17, captureId, byteArrayOf())) // empty
        assertEquals(5, watch.countdownSeconds)
        watch.receive(ToolFrame(17, captureId, byteArrayOf(0)))
        assertEquals(0, watch.countdownSeconds)

        complete(captureId, 0)
        watch.receive(ToolFrame(17, captureId, byteArrayOf(7))) // no outstanding capture
        assertEquals(0, watch.countdownSeconds)
    }

    @Test fun phoneOnlyCameraOpsFromPhoneDirectionAreIgnored() {
        grant(7)
        camera(ARMED or FLASH_SUPPORTED, 5, 1)
        val before = writes.size
        watch.receive(ToolFrame(18, watch.helloId, byteArrayOf(3)))
        watch.receive(ToolFrame(19, watch.helloId, byteArrayOf(1)))
        watch.receive(ToolFrame(20, watch.helloId))
        watch.receive(ToolFrame(21, watch.helloId))
        assertEquals(before, writes.size)
        assertEquals(1, watch.zoom)
        assertFalse(watch.isRecording)
    }
}
