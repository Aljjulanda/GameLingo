package dev.gamelingo.tv
import org.junit.Assert.*
import org.junit.Test

class DialogueCoverLifetimeTest {
    @Test fun duplicateFramesDoNotRenewAndOlderGenerationsCannotMoveTheDeadline() {
        val s=SubtitleState();assertTrue(s.sourcePresent("a",2,0,frame=100))
        s.show("a","ثابت",0,8000,3,stableCue=true)
        assertFalse(s.sourcePresent("a",2,900,frame=100))
        assertFalse(s.sourcePresent("a",1,1000,frame=200))
        assertEquals(1800L,s.entries.single().until)
        assertTrue(s.sourcePresent("a",2,1000,frame=200));assertEquals(2800L,s.entries.single().until)
    }
    @Test fun confirmedAbsenceGraceClosesTheCueOnceWithoutResurrectionOrRenewal() {
        val s=SubtitleState();s.sourcePresent("a",2,0);s.show("a","ثابت",0,8000,3,stableCue=true)
        s.sourceGone("a",2,500,750)
        assertEquals(1250L,s.entries.single().until)
        assertEquals(.5f,s.alpha(s.entries.single(),1150,200),.001f)
        s.sourceGone("a",2,1000,750);assertEquals(1250L,s.entries.single().until)
        assertFalse(s.sourcePresent("a",3,1100,frame=300));assertFalse(s.sourceShow("a",3,1100))
        s.expire(1251);assertTrue(s.entries.isEmpty())
    }
}
