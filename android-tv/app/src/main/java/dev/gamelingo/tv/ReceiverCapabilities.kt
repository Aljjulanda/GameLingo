package dev.gamelingo.tv

/** Versioned features are independent of the stable subtitle envelope v1. */
object ReceiverCapabilities {
    const val revision = 1
    val features = listOf("document_v1", "speaker_v1", "display_ack", "menu_v1", "spatial_v1",
        "source_lifetime_v1", "roi_edit_v1", "persistent_preview_v1", "spatial_ack_v1", "diagnostics_v1", "stable_cue_v1", "dialogue_cover_v1","dialogue_cover_parts_v2")
    fun incompatibility(revision: Int?, features: List<String>): String? = when {
        revision != null && revision != this.revision -> "Unsupported capability revision; subtitles remain available."
        "menu_v1" !in features || "spatial_v1" !in features -> "Source lacks menu/spatial support; subtitles remain available."
        else -> null
    }
}
