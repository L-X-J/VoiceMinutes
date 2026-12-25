package net.icxl.app.voiceminutes

import org.junit.Assert.*
import org.junit.Test

class JournalInputTest {
    @Test fun onlyAnInterruptedJournalCanResumeWhenAndroidRestoresInput() {
        Mic.state = "recording"
        try {
            assertFalse(Mic.updateSilenced(true))
            Mic.journal = JournalInput()
            assertTrue(Mic.updateSilenced(true))
            assertEquals("waiting", Mic.state)
            assertFalse(Mic.updateSilenced(true))
            assertTrue(Mic.updateSilenced(false))
            assertEquals("recording", Mic.state)

            assertTrue(Mic.updateSilenced(true))
            Mic.pause()
            assertFalse(Mic.updateSilenced(false))
            assertEquals("paused", Mic.state)
            Mic.resume()
            assertTrue(Mic.updateSilenced(true))
            Mic.stopping = true
            assertFalse(Mic.updateSilenced(false))
        } finally {
            Mic.state = "idle"
            Mic.journal = null
            Mic.stopping = false
        }
    }

    @Test fun convertsToMono16kAndDrainsExactlyOnce() {
        val input = JournalInput()
        val sink = MonoSink(input::append)
        repeat(48_000) { sink.sample(0x1234, 48_000) }
        sink.drain()
        val first = input.drain().single()
        val pcm = first["pcm"] as ByteArray
        assertEquals(32_000, pcm.size)
        assertEquals(0x34, pcm[0].toInt())
        assertEquals(0x12, pcm[1].toInt())
        assertNull(first["lat"])
        assertNull(first["lon"])
        assertTrue((input.drain().single()["pcm"] as ByteArray).isEmpty())
    }

    @Test fun pauseKeepsTheTailSeparateFromTheNextRecordingEpoch() {
        val input = JournalInput()
        input.append(ByteArray(320) { 7 }, 320)
        input.pause()
        input.append(ByteArray(640) { 5 }, 640)
        val chunks = input.drain()
        assertEquals(listOf(0, 1), chunks.map { it["epoch"] })
        assertArrayEquals(ByteArray(320) { 7 }, chunks.first()["pcm"] as ByteArray)
        assertArrayEquals(ByteArray(640) { 5 }, chunks.last()["pcm"] as ByteArray)
    }

    @Test(expected = AudioProblem::class)
    fun abandonedFlutterEngineCannotAccumulateAnUnboundedRecording() {
        val input = JournalInput()
        val second = ByteArray(32_000)
        repeat(31) { input.append(second, second.size) }
    }
}
