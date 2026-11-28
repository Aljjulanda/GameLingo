package dev.gamelingo.tv

import org.junit.Assert.*
import org.junit.Test

class Upgrade060Test {
    @Test fun capabilityRevisionIncludesLifetimeAndSpatialAcknowledgement() {
        assertNull(ReceiverCapabilities.incompatibility(1, ReceiverCapabilities.features))
        assertTrue("source_lifetime_v1" in ReceiverCapabilities.features)
        assertTrue("spatial_ack_v1" in ReceiverCapabilities.features)
        assertNotNull(ReceiverCapabilities.incompatibility(99, ReceiverCapabilities.features))
        assertNotNull(ReceiverCapabilities.incompatibility(null, listOf("speaker_v1")))
    }
    @Test fun intentionalExpiryAndLateSourceProtectionRemainIndependentOfCapabilities() {
        val state = SubtitleState()
        state.sourcePresent("a", 1, 0)
        state.show("a", "نص عربي", 0, 8000, 3)
        state.sourceGone("a", 1)
        assertFalse(state.sourceShow("a", 1, 100))
        assertTrue(state.entries.isEmpty())
    }
}
