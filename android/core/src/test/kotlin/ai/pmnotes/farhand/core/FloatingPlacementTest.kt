package ai.pmnotes.farhand.core

import kotlin.test.Test
import kotlin.test.assertEquals

class FloatingPlacementTest {
    @Test fun standardSitsBottomCentre() {
        val (x, y) = FloatingPlacement.STANDARD.center(1000f, 800f, 200f, 60f, 10f)
        assertEquals(500f, x); assertEquals(800f - 30f - 10f, y)
    }

    @Test fun releaseSnapsAndClamps() {
        // Near the centre line and the bottom: snaps to both.
        assertEquals(FloatingPlacement(0.5f, 1f), FloatingPlacement.released(510f, 750f, 1000f, 800f, 200f, 60f, 10f, 24f))
        // Dragged off the top-left: clamped to the corner.
        assertEquals(FloatingPlacement(0f, 0f), FloatingPlacement.released(-50f, -50f, 1000f, 800f, 200f, 60f, 10f, 24f))
    }

    @Test fun survivesARotation() {
        val p = FloatingPlacement.released(200f, 300f, 1000f, 800f, 200f, 60f, 10f, 24f)
        val (x, _) = p.center(800f, 1000f, 200f, 60f, 10f)
        // Same fraction of the free room on the new shape.
        assertEquals(110f + (690f - 110f) * p.x, x, 0.01f)
    }

    @Test fun tooSmallCentres() {
        assertEquals(50f to 50f, FloatingPlacement(0f, 0f).center(100f, 100f, 200f, 200f, 10f))
        assertEquals(FloatingPlacement.STANDARD, FloatingPlacement.of(Float.NaN, 0.2f))
    }
}
