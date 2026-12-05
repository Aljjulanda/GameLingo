package dev.gamelingo.tv

import android.graphics.*
import android.view.View
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import org.robolectric.annotation.LooperMode
import java.io.File

/** Actual Android RTL layout and Skia; not a physical HDMI alignment test. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk=[28],qualifiers="w1920dp-h1080dp-land-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@LooperMode(LooperMode.Mode.PAUSED)
class DialogueCoverTest {
    private fun settings()=JSONObject().put("enabled",true).put("background_color","#101418").put("background_opacity",100)
    private fun geometry(x:Double=.25,y:Double=.73,w:Double=.50,h:Double=.13,frame:Long=100)=JSONObject()
        .put("x",x).put("y",y).put("w",w).put("h",h).put("frame_aspect",16.0/9).put("frame_ms",frame)
    private fun view(enabled:Boolean=true)=SubtitleCanvas(RuntimeEnvironment.getApplication()) {}.apply {
        style=JSONObject().put("source_cover",settings().put("enabled",enabled))
        measure(View.MeasureSpec.makeMeasureSpec(1920,View.MeasureSpec.EXACTLY),View.MeasureSpec.makeMeasureSpec(1080,View.MeasureSpec.EXACTLY));layout(0,0,1920,1080)
    }
    private fun show(id:String="a",text:String="انتظر هنا.",g:JSONObject?=geometry(),generation:Long=1)=JSONObject()
        .put("type","subtitle_show").put("id",id).put("translated",text).put("source","Please wait here.")
        .put("source_generation",generation).put("stable_cue",true).put("source_geometry",g ?: JSONObject.NULL)
    private fun draw(view:SubtitleCanvas):Bitmap=Bitmap.createBitmap(1920,1080,Bitmap.Config.ARGB_8888).also {view.draw(Canvas(it))}
    private fun save(bitmap:Bitmap,name:String) {
        val root=File(requireNotNull(System.getProperty("gamelingo.renderOutput")))
        check(root.mkdirs() || root.isDirectory)
        File(root,"dialogue-cover-$name.png").outputStream().use {assertTrue(bitmap.compress(Bitmap.CompressFormat.PNG,100,it))}
    }
    @Test fun actualSpeakerAndWrappedEnglishGlyphsAndShadowAreHiddenByShorterArabic() {
        val before=Bitmap.createBitmap(1920,1080,Bitmap.Config.ARGB_8888)
        val c=Canvas(before);c.drawColor(Color.rgb(42,54,64))
        val paint=Paint(Paint.ANTI_ALIAS_FLAG).apply {color=Color.YELLOW;textSize=32f;typeface=Typeface.DEFAULT_BOLD;setShadowLayer(4f,3f,3f,Color.BLACK)}
        val block=RectF();val units=mutableListOf<DialoguePart>();val glyphBoxes=mutableListOf<RectF>()
        listOf("Alex:","We should leave before the guards return.","Keep close. There is another way through the gate.").forEachIndexed {i,line->
            val baseline=760f+42*i;val glyph=Rect();paint.getTextBounds(line,0,line.length,glyph)
            val bounds=RectF(520f+glyph.left,baseline+glyph.top,520f+glyph.right,baseline+glyph.bottom)
            if(i==0)block.set(bounds) else block.union(bounds)
            glyphBoxes.add(bounds)
            units.add(DialoguePart(SourceBox(bounds.left/1920.0,bounds.top/1080.0,bounds.width()/1920.0,bounds.height()/1080.0),i==0))
            paint.style=Paint.Style.STROKE;paint.strokeWidth=3f;c.drawText(line,520f,baseline,paint)
            paint.style=Paint.Style.FILL;c.drawText(line,520f,baseline,paint)
        }
        paint.clearShadowLayer();paint.color=Color.WHITE;paint.textSize=30f;c.drawText("HP 100",80f,80f,paint)
        val g=DialogueGeometry(SourceBox(block.left/1920.0,block.top/1080.0,block.width()/1920.0,block.height()/1080.0),16.0/9,100,units)
        val p=DialogueCover.plan("انتظر هنا.",g,settings(),1920,1080)!!
        assertTrue(p.mask.contains(block))
        assertEquals(3,p.masks.size)
        for(i in units.indices)assertTrue(p.masks[i].contains(glyphBoxes[i]))
        save(before,"actual-source-speaker-three-lines")
        val after=requireNotNull(before.copy(Bitmap.Config.ARGB_8888,true))
        DialogueCover.draw(Canvas(after),p,settings(),1f)
        val inspected=RectF(block).apply {inset(-8f,-8f)}
        var sourceYellow=0;var remainingYellow=0
        for(y in inspected.top.toInt()..inspected.bottom.toInt())for(x in inspected.left.toInt()..inspected.right.toInt()) {
            fun yellow(pixel:Int)=Color.red(pixel)>150 && Color.green(pixel)>150 && Color.blue(pixel)<100
            if(yellow(before.getPixel(x,y)))sourceYellow++
            if(yellow(after.getPixel(x,y)))remainingYellow++
        }
        assertTrue(sourceYellow>100);assertEquals(0,remainingYellow)
        assertEquals(before.getPixel(95,70),after.getPixel(95,70))
        val gapY=((glyphBoxes[1].bottom+glyphBoxes[2].top)/2).toInt()
        assertEquals("Space between source lines stays visible",before.getPixel(900,gapY),after.getPixel(900,gapY))
        save(after,"actual-source-covered-short-arabic")
        before.recycle();after.recycle()
    }
    @Test fun shorterArabicCannotShrinkMaskAndOpacityReallyHidesSource() {
        val s=settings();val g=DialogueGeometry.parse(geometry())!!
        val short=DialogueCover.plan("انتظر.",g,s,1920,1080)!!
        val long=DialogueCover.plan("يجب أن نغادر قبل عودة الحراس ونسلك الطريق الآخر عبر البوابة.",g,s,1920,1080)!!
        assertEquals(short.mask,long.mask)
        assertTrue(short.mask.left<=480 && short.mask.right>=1440)
        assertTrue(short.mask.top<=788.4 && short.mask.bottom>=928.8)
        val bitmap=Bitmap.createBitmap(1920,1080,Bitmap.Config.ARGB_8888)
        val canvas=Canvas(bitmap);canvas.drawColor(Color.YELLOW)
        DialogueCover.draw(canvas,short,s,1f)
        assertEquals(Color.rgb(16,20,24),bitmap.getPixel(500,800))
        save(bitmap,"short-full-mask");bitmap.recycle()
        s.put("background_opacity",35)
        val translucent=Bitmap.createBitmap(1920,1080,Bitmap.Config.ARGB_8888)
        val c=Canvas(translucent);c.drawColor(Color.YELLOW);DialogueCover.draw(c,short,s,1f)
        assertNotEquals(Color.rgb(16,20,24),translucent.getPixel(500,800))
        save(translucent,"translucent-source-visible");translucent.recycle()
    }
    @Test fun expandsThenRespectsReadableMinimumAndFallsBackInsteadOfClipping() {
        val g=DialogueGeometry.parse(geometry(w=.22))!!
        val s=settings().put("font_size",60).put("min_font_size",36).put("max_lines",8)
        val text="يجب أن نغادر المكان قبل عودة الحراس ونسلك الطريق الآخر عبر البوابة. ".repeat(4)
        val p=DialogueCover.plan(text,g,s,1920,1080)!!
        assertTrue(p.textRect.width()>g.box.w*1920)
        assertTrue(p.paint.textSize>=36);assertTrue(p.layout.lineCount<=8)
        assertEquals(text.length,p.layout.getLineEnd(p.layout.lineCount-1))
        assertEquals(-1,p.layout.getParagraphDirection(0))
        val bitmap=Bitmap.createBitmap(1920,1080,Bitmap.Config.ARGB_8888);DialogueCover.draw(Canvas(bitmap),p,s,1f)
        save(bitmap,"long-rtl-expanded");bitmap.recycle()
        s.put("max_width",10).put("max_height",5).put("max_lines",1)
        assertNull(DialogueCover.plan(text,g,s,1920,1080))
        val v=view();v.style.put("source_cover",s);v.message(show(text=text));draw(v).recycle()
        assertNull(v.measuredCover);assertEquals(text,v.state.entries.single().text)
    }
    @Test fun widthLimitNeverCutsTheMaskAndEdgesAndAspectFitAreMapped() {
        val s=settings().put("max_width",20)
        val wide=DialogueCover.plan("نعم.",DialogueGeometry.parse(geometry(w=.7,x=.1))!!,s,1920,1080)!!
        assertTrue(wide.mask.width()>1920*.7);assertTrue(wide.textRect.width()<=384.1)
        val edge=DialogueCover.plan("انتظر هنا.",DialogueGeometry.parse(geometry(x=.01,y=.92,w=.4,h=.07))!!,s,1920,1080)!!
        assertTrue(edge.mask.left>=0 && edge.mask.bottom<=1080)
        assertTrue(edge.textRect.left>=0 && edge.textRect.bottom<=1080)
        val pillar=DialogueGeometry(SourceBox(.25,.5,.5,.1),4.0/3,1)
        val p=DialogueCover.plan("نعم.",pillar,settings().put("padding_x",0).put("padding_y",0),1920,1080)!!
        assertEquals(600f,p.mask.left,.01f);assertEquals(1320f,p.mask.right,.01f)
        val letter=DialogueCover.plan("نعم.",DialogueGeometry(SourceBox(.25,.5,.5,.1),2.4,1),settings().put("padding_x",0).put("padding_y",0),1920,1080)!!
        assertEquals(540f,letter.mask.top,.01f);assertEquals(620f,letter.mask.bottom,.01f)
    }
    @Test fun geometryUpdatesKeepCueTextAndClocksAndRetireOldCoverBeforeReadyReplacement() {
        val v=view();v.message(show());draw(v).recycle()
        val entry=v.state.entries.single();val shown=entry.shownAt;val until=entry.until
        val first=v.measuredCover!!.mask
        v.message(JSONObject().put("type","subtitle_source_present").put("id","a").put("source_generation",1)
            .put("source_frame_ms",200).put("source_geometry",geometry(x=.4,w=.4,frame=200)))
        draw(v).recycle()
        assertEquals(shown,v.state.entries.single().shownAt)
        assertEquals("انتظر هنا.",v.state.entries.single().text)
        assertNotEquals(first.left,v.measuredCover!!.mask.left)
        val newUntil=v.state.entries.single().until
        v.message(show(text="صياغة مكررة",g=geometry(frame=100)))
        draw(v).recycle();assertEquals(newUntil,v.state.entries.single().until)
        assertEquals("انتظر هنا.",v.state.entries.single().text)
        v.message(JSONObject().put("type","subtitle_source_present").put("id","b").put("source_generation",2)
            .put("source_frame_ms",300).put("source_geometry",geometry(frame=300)).put("retire_cover_id","a"))
        draw(v).recycle();assertNull(v.measuredCover);assertEquals("a",v.state.entries.single().id)
        v.message(show("b","الجديدة",geometry(frame=300),2).put("replaces_id","a"));draw(v).recycle()
        assertEquals("b",v.state.entries.single().id);assertNotNull(v.measuredCover)
        v.message(JSONObject().put("type","subtitle_source_gone").put("id","a").put("source_generation",1))
        draw(v).recycle();assertNotNull(v.measuredCover)
        assertTrue(until>=shown)
    }
    @Test fun invalidGeometryAndDisabledModeUseExistingCardsAndDocumentsStaySeparate() {
        for(g in listOf<JSONObject?>(null,geometry(w=0.0),geometry(x=.8,w=.5),geometry().put("frame_aspect",9))) {
            val v=view();v.message(show(g=g));draw(v).recycle();assertNull(v.measuredCover);assertEquals(1,v.state.entries.size)
        }
        val v=view(false);v.message(show());draw(v).recycle();assertNull(v.measuredCover)
        v.style.put("source_cover",settings());v.message(JSONObject().put("type","document_show").put("translated","مستند كامل"))
        draw(v).recycle();assertNull(v.measuredCover);assertNotNull(v.measuredDocument)
    }
    @Test fun jitterIsConservativeAndRealMovementIsImmediate() {
        val first=DialogueGeometry(SourceBox(.25,.7,.5,.1),16.0/9,1)
        val jitter=DialogueGeometry(SourceBox(.252,.701,.499,.099),16.0/9,2).stabilized(first)
        assertTrue(jitter.box.x<=first.box.x && jitter.box.x+jitter.box.w>=.751)
        val moved=DialogueGeometry(SourceBox(.4,.6,.3,.2),16.0/9,3)
        assertEquals(moved,moved.stabilized(jitter))
    }
    @Test fun multipartKeepsSpeakerAndBodyUnitsSeparateAndAllArabicLinesExactlyOnce() {
        val parts=listOf(DialoguePart(SourceBox(.25,.55,.08,.03),true),DialoguePart(SourceBox(.25,.65,.5,.03)),DialoguePart(SourceBox(.25,.77,.45,.03)))
        val g=DialogueGeometry(SourceBox(.25,.55,.5,.25),16.0/9,10,parts)
        val text="يجب أن نغادر قبل عودة الحراس ونسلك الطريق الآخر عبر البوابة."
        val p=requireNotNull(DialogueCover.plan(text,g,settings(),1920,1080,"Alex"))
        assertEquals(3,p.masks.size)
        val body=p.slices.filter {it.layout===p.layout}
        assertEquals(text.length,body.last().layout.getLineEnd(body.last().end-1))
        assertEquals((0 until p.layout.lineCount).toList(),body.flatMap {(it.first until it.end).toList()})
        assertTrue(p.slices.any {it.layout.text.toString()=="Alex"})
        for(i in p.masks.indices)for(j in i+1 until p.masks.size)assertFalse(RectF.intersects(p.masks[i],p.masks[j]))
        val bitmap=Bitmap.createBitmap(1920,1080,Bitmap.Config.ARGB_8888)
        val c=Canvas(bitmap);c.drawColor(Color.rgb(42,54,64));DialogueCover.draw(c,p,settings(),1f)
        assertEquals(Color.rgb(42,54,64),bitmap.getPixel(900,665))
        save(bitmap,"multipart-speaker-and-body");bitmap.recycle()
    }
    @Test fun oneSourceLineTriesReadableSingleLineBeforeWrapping() {
        val g=DialogueGeometry(SourceBox(.4,.7,.2,.04),16.0/9,10,listOf(DialoguePart(SourceBox(.4,.7,.2,.04))))
        val s=settings().put("font_size",60).put("min_font_size",32)
        val p=requireNotNull(DialogueCover.plan("يجب أن نغادر المكان قبل عودة الحراس عبر البوابة.",g,s,1920,1080))
        assertEquals(1,p.layout.lineCount);assertTrue(p.paint.textSize>=32)
        val long="يجب أن نغادر المكان قبل عودة الحراس عبر البوابة. ".repeat(8)
        val wrapped=requireNotNull(DialogueCover.plan(long,g,s.put("max_height",80).put("max_lines",16),1920,1080))
        assertTrue(wrapped.layout.lineCount>1);assertEquals(long.length,wrapped.layout.getLineEnd(wrapped.layout.lineCount-1))
        assertTrue(wrapped.slices.all {it.rect.left>=0 && it.rect.right<=1920 && it.rect.top>=0 && it.rect.bottom<=1080})
    }
    @Test fun multipartParserRejectsMalformedExcessiveAndUncontainedParts() {
        val valid=geometry().put("parts",org.json.JSONArray().put(JSONObject().put("role","body").put("x",.3).put("y",.75).put("w",.4).put("h",.03)))
        assertNotNull(DialogueGeometry.parse(valid))
        for(bad in listOf(JSONObject().put("role","word"),JSONObject().put("role","body").put("x",.01).put("y",.1).put("w",.1).put("h",.1))) {
            assertNull(DialogueGeometry.parse(geometry().put("parts",org.json.JSONArray().put(bad))))
        }
        val tooMany=org.json.JSONArray();repeat(9) {tooMany.put(valid.getJSONArray("parts").getJSONObject(0))}
        assertNull(DialogueGeometry.parse(geometry().put("parts",tooMany)))
        assertNull(DialogueGeometry.parse(geometry().put("parts",org.json.JSONArray())))
    }

}
