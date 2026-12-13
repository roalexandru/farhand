package ai.pmnotes.farhand.core

import farhand.v1.Datachannel as D
import org.json.JSONObject
import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertIs
import kotlin.test.assertNull
import kotlin.test.assertTrue

class ZoomDetailTest {
    private fun vectors(): JSONObject {
        var dir: File? = File("").absoluteFile
        while (dir != null && !File(dir, "protocol/test-vectors/channel-messages.json").exists()) dir = dir.parentFile
        return JSONObject(File(dir!!, "protocol/test-vectors/channel-messages.json").readText()).getJSONObject("viewport_marker")
    }

    @Test fun markerMatchesTheVectors() {
        val v = vectors()
        assertEquals(ViewportMarker.STRIP_ROWS, v.getInt("stripRows"))
        assertEquals(ViewportMarker.CELL_WIDTH, v.getInt("cellWidth"))
        assertEquals(ViewportMarker.CELL_COUNT, v.getInt("cells"))
        val cases = v.getJSONArray("cases")
        for (i in 0 until cases.length()) {
            val c = cases.getJSONObject(i)
            val g = c.getInt("generation")
            val cells = (0 until c.getJSONArray("cells").length()).map { c.getJSONArray("cells").getInt(it) == 1 }
            assertEquals(cells, ViewportMarker.cells(g), "cells for $g")
            assertEquals(g, ViewportMarker.read(cells))
            // And from a luma row, as a decoded frame carries it.
            val row = IntArray(ViewportMarker.MIN_WIDTH + 100) { x -> if (x < ViewportMarker.MIN_WIDTH && cells[x / 32]) 235 else 16 }
            assertEquals(g, ViewportMarker.readRow { row[it] })
        }
        val invalid = v.getJSONArray("invalid")
        for (i in 0 until invalid.length()) {
            val a = invalid.getJSONObject(i).getJSONArray("cells")
            assertNull(ViewportMarker.read((0 until a.length()).map { a.getInt(it) == 1 }))
        }
    }

    // A 5K display streamed at 2560 wide, shown on a 1080 px wide phone screen.
    private fun view(zoom: Float, cx: Float = 0.5f, cy: Float = 0.5f): ZoomView {
        val viewW = 2400f; val viewH = 1080f
        val fitW = 1920f; val fitH = 1080f   // 16:9 letterboxed in the view
        val w = fitW * zoom; val h = fitH * zoom
        var x = viewW / 2 - cx * w; var y = viewH / 2 - cy * h
        if (w <= viewW) x = (viewW - w) / 2
        if (h <= viewH) y = (viewH - h) / 2
        return ZoomView(viewW, viewH, 2560f, 1440f, FRect(x, y, w, h))
    }

    @Test fun wholeDisplayUntilZoomBringsDetail() {
        assertEquals(ZoomDetail.Decision.Whole, ZoomDetail.decide(view(1f), 5120f, 2880f, null))
        assertEquals(ZoomDetail.Decision.Whole, ZoomDetail.decide(view(1.2f), 5120f, 2880f, null))
        val d = ZoomDetail.decide(view(3f), 5120f, 2880f, null)
        assertIs<ZoomDetail.Decision.Ask>(d)
        assertTrue(d.area.rect.w < 1 && d.area.width <= ZoomDetail.MAX_WIDTH)
        // The display's own pixels never qualify.
        assertEquals(ZoomDetail.Decision.Whole, ZoomDetail.decide(view(3f), 2560f, 1440f, null))
        // A small pan keeps the area.
        assertEquals(ZoomDetail.Decision.Keep, ZoomDetail.decide(view(3f, 0.505f), 5120f, 2880f, d.area))
    }

    @Test fun controllerAsksTimesOutAndFallsBack() {
        val sent = ArrayList<D.ChannelMessage>()
        val timers = ArrayList<Pair<Long, () -> Unit>>()
        var clock = 1000L
        val c = ZoomDetailController({ sent.add(it) }, { ms, b -> val e = ms to b; timers.add(e); { timers.remove(e) } }, { clock })
        var fellBack = false
        c.onFallback = { fellBack = true }
        c.available = true
        c.update(view(3f), 5120f, 2880f)
        // A new size waits for the zoom to settle.
        assertTrue(sent.isEmpty())
        timers.removeAt(0).second()
        assertEquals(1, sent.size)
        val ask = sent[0].setViewport
        assertEquals(1, ask.generation)
        c.applied(D.ViewportApplied.newBuilder().setGeneration(1).setX(ask.x).setY(ask.y).setWidth(ask.width).setHeight(ask.height)
            .setWidthPx(ask.widthPx).setHeightPx(ask.heightPx).build())
        // No frame of it within the deadline: the whole display for the rest of the session.
        timers.removeAt(timers.size - 1).second()
        assertTrue(fellBack)
        assertTrue(c.refused)
        assertEquals(0, sent.last().setViewport.generation)
        clock += 1000
        c.update(view(4f), 5120f, 2880f)
        assertEquals(2, sent.size)
    }
}
