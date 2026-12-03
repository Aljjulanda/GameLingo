package dev.gamelingo.tv

import org.junit.Assert.*
import org.junit.Test

/** Simulated receiver clocks; no physical TV/rendering claim. */
class StableCueTest {
    @Test fun timedTransportReplayComparesRedrawsGapsMissesAndLatency() {
        data class Event(val at:Long,val kind:String)
        // Synthetic clock: source growth, translation completion, duplicate,
        // obsolete clear and timeout. No measured OCR/model/network timings.
        val fixture=listOf(Event(0,"pack_ready"),Event(200,"growth_model_ready"),
            Event(500,"next_source"),Event(600,"next_ready"),Event(610,"duplicate"),
            Event(650,"old_clear"),Event(700,"stale_completion"))
        fun replay(stable:Boolean):List<Long> {
            val state=SubtitleState();var redraws=0L;var blank=0L;var firstB = -1L
            for(now in 0L..2300L step 10L) {
                for(event in fixture.filter {it.at==now}) when(event.kind) {
                    "pack_ready" -> {
                        state.sourceShow("a",1,now)
                        state.show("a","انتظر",now,8000,3,source="Please wait",stableCue=stable)
                    }
                    "growth_model_ready" -> {
                        val before=state.entries.single().text
                        state.show("a","انتظر بجوار البوابة",now,8000,3,source="Please wait beside the gate",stableCue=stable)
                        if(state.entries.single().text!=before)redraws++
                    }
                    "next_source" -> if(!stable)state.sourceGone("a",1)
                    "next_ready","duplicate" -> {
                        state.sourceShow("b",2,now)
                        state.show("b","لا تفتح الباب",now,8000,3,source="Do not open the door",stableCue=stable,replacesId=if(stable) "a" else null)
                    }
                    "old_clear" -> state.sourceGone("a",1)
                    "stale_completion" -> if(state.sourceShow("a",1,now))state.show("a","متأخرة",now,8000,3,stableCue=stable)
                }
                state.expire(now)
                if(now in 500L until 600L && state.entries.isEmpty())blank+=10
                if(firstB<0 && state.entries.any {it.id=="b"})firstB=now
            }
            assertEquals(listOf("b"),state.entries.map {it.id})
            assertEquals("Duplicate does not extend lifetime",2400L,state.entries.single().until)
            return listOf(redraws,blank,firstB)
        }
        val old=replay(false);val current=replay(true)
        assertEquals(listOf(1L,100L,600L),old)
        assertEquals(listOf(0L,0L,600L),current)
        println("SYNTHETIC_TRANSPORT_REPLAY baseline_redraws/gap_ms/next_display_ms=$old stable=$current missed_ready_cues=0; not device measurements")
    }
    @Test fun replacesAtomicallyAndDuplicateDoesNotRestartClockOrRewrite() {
        val state=SubtitleState()
        state.sourceShow("a",1,0)
        state.show("a","الأولى",0,8000,3,stableCue=true)
        val until=state.entries.single().until
        state.sourceShow("a",1,200)
        state.show("a","صياغة أخرى",200,8000,3,meaningfulCorrection=true,stableCue=true)
        assertEquals("الأولى",state.entries.single().text)
        assertEquals(until,state.entries.single().until)
        state.sourceShow("b",2,300)
        state.show("b","الجديدة",300,8000,3,stableCue=true,replacesId="a")
        assertEquals(listOf("b"),state.entries.map {it.id})
        state.sourceGone("a",1)
        assertEquals(listOf("b"),state.entries.map {it.id})
        assertFalse(state.sourceShow("a",1,400))
        state.expire(2101)
        state.show("b","متأخرة",2200,8000,3,stableCue=true)
        assertTrue(state.entries.isEmpty())
    }
}
