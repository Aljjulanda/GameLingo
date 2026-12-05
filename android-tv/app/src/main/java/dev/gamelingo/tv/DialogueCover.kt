package dev.gamelingo.tv

import android.graphics.*
import android.text.Layout
import android.text.StaticLayout
import android.text.TextDirectionHeuristics
import android.text.TextPaint
import org.json.JSONObject
import kotlin.math.abs
import kotlin.math.roundToInt

/** Normalized to the complete captured frame, including any bars already in it. */
data class DialoguePart(val box:SourceBox,val speaker:Boolean=false)

data class DialogueGeometry(val box: SourceBox, val aspect: Double, val frame: Long, val parts:List<DialoguePart> = emptyList()) {
    val valid:Boolean get()=listOf(box.x,box.y,box.w,box.h,aspect).all {it.isFinite()} && box.x>=0 && box.y>=0 && box.w>0 && box.h>0 && box.x+box.w<=1.000001 && box.y+box.h<=1.000001 && aspect in .5..4.0 && frame>=0 && parts.size<=8 && parts.all { p->
        val b=p.box;listOf(b.x,b.y,b.w,b.h).all {it.isFinite()} && b.w>0 && b.h>0 && b.x>=0 && b.y>=0 && b.x+b.w<=1.000001 && b.y+b.h<=1.000001 && b.x>=box.x-.002 && b.y>=box.y-.002 && b.x+b.w<=box.x+box.w+.002 && b.y+b.h<=box.y+box.h+.002
    } && parts.count {it.speaker}<=1
    companion object {
        fun parse(raw: JSONObject?): DialogueGeometry? {
            if (raw == null) return null
            val a = raw.optDouble("frame_aspect", Double.NaN)
            val b = SourceBox(raw.optDouble("x",Double.NaN), raw.optDouble("y",Double.NaN), raw.optDouble("w",Double.NaN), raw.optDouble("h",Double.NaN))
            val stamp=raw.opt("frame_ms") as? Number ?: return null
            if(!stamp.toDouble().isFinite())return null
            val parts=mutableListOf<DialoguePart>()
            if(raw.has("parts")) {
                val array=raw.optJSONArray("parts") ?: return null
                if(array.length() !in 1..8)return null
                for(i in 0 until array.length()) {
                    val p=array.optJSONObject(i) ?: return null
                    val role=p.optString("role")
                    if(role !in listOf("body","speaker"))return null
                    parts.add(DialoguePart(SourceBox(p.optDouble("x",Double.NaN),p.optDouble("y",Double.NaN),p.optDouble("w",Double.NaN),p.optDouble("h",Double.NaN)),role=="speaker"))
                }
                if(parts.none {!it.speaker})return null
            }
            return DialogueGeometry(b,a,stamp.toLong(),parts).takeIf {it.valid}
        }
    }
    fun stabilized(previous: DialogueGeometry?): DialogueGeometry {
        if(previous==null || abs(aspect-previous.aspect)>.001 || parts.size!=previous.parts.size || parts.map {it.speaker}!=previous.parts.map {it.speaker}) return this
        if(parts.isNotEmpty()) {
            val stabilized=parts.zip(previous.parts).map { (a,b)->
                val g=DialogueGeometry(a.box,aspect,frame).stabilized(DialogueGeometry(b.box,aspect,previous.frame))
                a.copy(box=g.box)
            }
            val x=stabilized.minOf {it.box.x};val y=stabilized.minOf {it.box.y}
            return copy(box=SourceBox(x,y,stabilized.maxOf {it.box.x+it.box.w}-x,stabilized.maxOf {it.box.y+it.box.h}-y),parts=stabilized)
        }
        val p=previous.box; val b=box
        // A conservative envelope hides small OCR edge jitter, without easing
        // through uncovered pixels. Real moves/size changes take effect at once.
        if(listOf(abs(b.x-p.x),abs(b.y-p.y),abs(b.x+b.w-p.x-p.w),abs(b.y+b.h-p.y-p.h)).any {it>.006}) return this
        val x=minOf(b.x,p.x);val y=minOf(b.y,p.y)
        return copy(box=SourceBox(x,y,maxOf(b.x+b.w,p.x+p.w)-x,maxOf(b.y+b.h,p.y+p.h)-y))
    }
}

/** Measures the entire RTL paragraph. Never ellipsizes, stretches or clips text. */
object DialogueCover {
    data class Slice(val rect:RectF,val layout:StaticLayout,val first:Int,val end:Int,val owner:Int = -1,val insetY:Float? = null)
    data class Plan(val mask:RectF, val textRect:RectF, val layout:StaticLayout, val paint:TextPaint, val paddingX:Float, val paddingY:Float,
        val masks:List<RectF> = listOf(mask),val slices:List<Slice> = listOf(Slice(textRect,layout,0,layout.lineCount)))
    private fun n(s:JSONObject,k:String,d:Double,lo:Double,hi:Double):Float = s.optDouble(k,d).let {if(it.isFinite()) it.coerceIn(lo,hi).toFloat() else d.toFloat()}
    private fun color(s:JSONObject,k:String,d:String):Int=try {Color.parseColor(s.optString(k,d))} catch(_:Exception) {Color.parseColor(d)}
    fun plan(text:CharSequence,g:DialogueGeometry,s:JSONObject,width:Int,height:Int,speaker:CharSequence=""):Plan? {
        if(width<1 || height<1 || !g.valid || text.isEmpty()) return null
        if(g.parts.isNotEmpty()) return multipart(text,speaker,g,s,width,height)
        val vw=minOf(width.toDouble(),height*g.aspect).toFloat();val vh=(vw/g.aspect).toFloat()
        val ox=(width-vw)/2;val oy=(height-vh)/2;val unit=vh/1080f
        val px=n(s,"padding_x",16.0,0.0,80.0)*unit;val py=n(s,"padding_y",12.0,0.0,80.0)*unit
        val dx=n(s,"offset_x",0.0,-10.0,10.0)*vw/100;val dy=n(s,"offset_y",0.0,-10.0,10.0)*vh/100
        val b=g.box
        // The mask is independent of the Arabic's maximum width and length.
        val mask=RectF(maxOf(0f,ox+(b.x*vw).toFloat()+dx-px),maxOf(0f,oy+(b.y*vh).toFloat()+dy-py),
            minOf(width.toFloat(),ox+((b.x+b.w)*vw).toFloat()+dx+px),minOf(height.toFloat(),oy+((b.y+b.h)*vh).toFloat()+dy+py))
        if(mask.width()<=0 || mask.height()<=0) return null
        val maxW=minOf(vw*n(s,"max_width",85.0,10.0,100.0)/100,width.toFloat())
        val maxH=minOf(vh*n(s,"max_height",40.0,5.0,90.0)/100,height.toFloat())
        val maxLines=n(s,"max_lines",6.0,1.0,16.0).toInt()
        val paint=TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
            typeface=Typeface.create(Typeface.DEFAULT,n(s,"font_weight",600.0,100.0,900.0).toInt(),false)
            textSize=n(s,"font_size",48.0,24.0,96.0)*unit
            color=color(s,"text_color","#FFFFFF")
        }
        val minSize=minOf(paint.textSize,n(s,"min_font_size",32.0,24.0,64.0)*unit)
        val align=when(s.optString("alignment","center")) {"right"->Layout.Alignment.ALIGN_NORMAL;"left"->Layout.Alignment.ALIGN_OPPOSITE;else->Layout.Alignment.ALIGN_CENTER}
        fun layout(w:Float):StaticLayout=StaticLayout.Builder.obtain(text,0,text.length,paint,(w-2*px).toInt().coerceAtLeast(1))
            .setTextDirection(TextDirectionHeuristics.RTL).setAlignment(align).setIncludePad(true)
            .setLineSpacing(n(s,"line_spacing",6.0,0.0,30.0)*unit,1f).setBreakStrategy(Layout.BREAK_STRATEGY_HIGH_QUALITY).build()
        var chosen:StaticLayout?=null;var chosenW=0f
        // Expand at the requested size first, then shrink only to the readable minimum.
        val preferSingle=g.box.h*g.aspect/g.box.w < .16
        for(lineLimit in (if(preferSingle) listOf(1,maxLines).distinct() else listOf(maxLines))) {
        paint.textSize=n(s,"font_size",48.0,24.0,96.0)*unit
        while(true) {
            var w=minOf(maxW,maxOf(1f,mask.width()))
            while(true) {
                val l=layout(w)
                val noOverflow=(0 until l.lineCount).all {l.getLineWidth(it)<=l.width+1}
                if(l.height+2*py<=maxH && l.lineCount<=lineLimit && noOverflow) {chosen=l;chosenW=w;break}
                if(w>=maxW) break
                w=minOf(maxW,w+maxOf(20*unit,maxW*.08f))
            }
            if(chosen!=null || paint.textSize<=minSize) break
            paint.textSize=maxOf(minSize,paint.textSize-maxOf(1f,2*unit))
        }
        if(chosen!=null)break
        }
        val l=chosen ?: return null // caller renders complete legacy card + bounded notice
        val h=l.height+2*py
        val left=(mask.centerX()-chosenW/2).coerceIn(0f,maxOf(0f,width-chosenW))
        val top=(mask.centerY()-h/2).coerceIn(0f,maxOf(0f,height-h))
        return Plan(mask,RectF(left,top,left+chosenW,top+h),l,paint,px,py)
    }
    /** One translated paragraph, natural Android line breaks, distributed in reading order.
     * Source masks remain separate even if the Arabic uses fewer lines. */
    private fun multipart(text:CharSequence,speaker:CharSequence,g:DialogueGeometry,s:JSONObject,width:Int,height:Int):Plan? {
        val vw=minOf(width.toDouble(),height*g.aspect).toFloat();val vh=(vw/g.aspect).toFloat()
        val ox=(width-vw)/2;val oy=(height-vh)/2;val unit=vh/1080f
        val px=n(s,"padding_x",16.0,0.0,80.0)*unit;val py=n(s,"padding_y",12.0,0.0,80.0)*unit
        val dx=n(s,"offset_x",0.0,-10.0,10.0)*vw/100;val dy=n(s,"offset_y",0.0,-10.0,10.0)*vh/100
        fun raw(b:SourceBox)=RectF(ox+(b.x*vw).toFloat()+dx,oy+(b.y*vh).toFloat()+dy,ox+((b.x+b.w)*vw).toFloat()+dx,oy+((b.y+b.h)*vh).toFloat()+dy)
        val raw=g.parts.map {raw(it.box)}
        // Split available gap equally: padding cannot join independent masks.
        val masks=raw.map {r->RectF(maxOf(0f,r.left-px),maxOf(0f,r.top-py),minOf(width.toFloat(),r.right+px),minOf(height.toFloat(),r.bottom+py))}
        for(i in raw.indices)for(j in i+1 until raw.size) {
            val a=raw[i];val b=raw[j];val ma=masks[i];val mb=masks[j]
            if(a.bottom<=b.top) {val mid=(a.bottom+b.top)/2;ma.bottom=minOf(ma.bottom,mid-1*unit);mb.top=maxOf(mb.top,mid+1*unit)}
            else if(b.bottom<=a.top) {val mid=(b.bottom+a.top)/2;mb.bottom=minOf(mb.bottom,mid-1*unit);ma.top=maxOf(ma.top,mid+1*unit)}
            else if(a.right<=b.left) {val mid=(a.right+b.left)/2;ma.right=minOf(ma.right,mid-unit);mb.left=maxOf(mb.left,mid+unit)}
            else if(b.right<=a.left) {val mid=(b.right+a.left)/2;mb.right=minOf(mb.right,mid-unit);ma.left=maxOf(ma.left,mid+unit)}
            else return null // overlapping observations cannot safely authorize separate masks
        }
        if(masks.indices.any {!masks[it].contains(raw[it])})return null
        val body=g.parts.indices.filter {!g.parts[it].speaker}.sortedWith(compareBy({raw[it].top},{raw[it].left}))
        if(body.isEmpty())return null
        val maxW=minOf(vw*n(s,"max_width",85.0,10.0,100.0)/100,width.toFloat())
        val maxH=vh*n(s,"max_height",40.0,5.0,90.0)/100
        val maxLines=n(s,"max_lines",6.0,1.0,16.0).toInt()
        val base=n(s,"font_size",48.0,24.0,96.0)*unit
        val minimum=minOf(base,n(s,"min_font_size",32.0,24.0,64.0)*unit)
        val paint=TextPaint(Paint.ANTI_ALIAS_FLAG).apply {typeface=Typeface.create(Typeface.DEFAULT,n(s,"font_weight",600.0,100.0,900.0).toInt(),false);color=color(s,"text_color","#FFFFFF")}
        val align=when(s.optString("alignment","center")) {"right"->Layout.Alignment.ALIGN_NORMAL;"left"->Layout.Alignment.ALIGN_OPPOSITE;else->Layout.Alignment.ALIGN_CENTER}
        fun layout(t:CharSequence,w:Float)=StaticLayout.Builder.obtain(t,0,t.length,paint,(w-2*px).toInt().coerceAtLeast(1))
            .setTextDirection(TextDirectionHeuristics.RTL).setAlignment(align).setIncludePad(true)
            .setLineSpacing(n(s,"line_spacing",6.0,0.0,30.0)*unit,1f).setBreakStrategy(Layout.BREAK_STRATEGY_HIGH_QUALITY).build()
        for(limit in (if(body.size==1)listOf(1,maxLines).distinct() else listOf(maxLines))) {
            var size=base
            while(true) {
                paint.textSize=size
                var w=minOf(maxW,body.maxOf {masks[it].width()}.coerceAtLeast(1f))
                while(true) {
                    val l=layout(text,w)
                    if(l.lineCount<=limit && (0 until l.lineCount).all {l.getLineWidth(it)<=l.width+1}) {
                        val slices=mutableListOf<Slice>();var line=0
                        for((slot,index) in body.withIndex()) {
                            val count=(l.lineCount-line+body.size-slot-1)/(body.size-slot)
                            if(count==0)continue
                            val end=line+count;val h=(l.getLineTop(end)-l.getLineTop(line)).toFloat()
                            val anchor=raw[index]
                            val left=(anchor.centerX()-w/2).coerceIn(0f,maxOf(0f,width-w))
                            val top=(anchor.centerY()-h/2).coerceIn(0f,maxOf(0f,height-h))
                            slices.add(Slice(RectF(left,top,left+w,top+h),l,line,end,index,0f));line=end
                        }
                        val label=g.parts.indexOfFirst {it.speaker}
                        if(label>=0 && speaker.isNotEmpty()) {
                            val sw=minOf(maxW,maxOf(masks[label].width(),paint.measureText(speaker,0,speaker.length)+2*px+2))
                            val sl=layout(speaker,sw);val h=sl.height.toFloat();val anchor=raw[label]
                            val left=(anchor.centerX()-sw/2).coerceIn(0f,maxOf(0f,width-sw));val top=(anchor.centerY()-h/2).coerceIn(0f,maxOf(0f,height-h))
                            slices.add(Slice(RectF(left,top,left+sw,top+h),sl,0,sl.lineCount,label,0f))
                        }
                        // Neither Arabic backgrounds nor source padding can bridge units.
                        val collision=slices.withIndex().any { (i,a)->slices.drop(i+1).any {RectF.intersects(a.rect,it.rect)} } ||
                            slices.any {a->masks.indices.any {i->i!=a.owner && RectF.intersects(a.rect,masks[i])}}
                        if(!collision && slices.all {it.rect.height()<=maxH} && slices.sumOf {it.rect.height().toDouble()}<=maxH) {
                            val union=RectF(masks.first());masks.drop(1).forEach {union.union(it)}
                            val target=RectF(slices.first().rect);slices.drop(1).forEach {target.union(it.rect)}
                            return Plan(union,target,l,paint,px,py,masks,slices)
                        }
                    }
                    if(w>=maxW)break
                    w=minOf(maxW,w+maxOf(20*unit,maxW*.08f))
                }
                if(size<=minimum)break
                size=maxOf(minimum,size-maxOf(1f,2*unit))
            }
        }
        return null
    }
    fun draw(canvas:Canvas,p:Plan,s:JSONObject,alpha:Float) {
        val layer=canvas.saveLayerAlpha(null,(255*alpha).roundToInt().coerceIn(0,255))
        val bg=Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color=color(s,"background_color","#101418")
            this.alpha=(n(s,"background_opacity",100.0,0.0,100.0)/100*255).roundToInt().coerceIn(0,255)
        }
        val background=Path().apply {p.masks.forEach {addRect(it,Path.Direction.CW)};p.slices.forEach {addRect(it.rect,Path.Direction.CW)}}
        canvas.drawPath(background,bg)
        p.paint.alpha=255
        for(slice in p.slices) {
            canvas.save()
            canvas.clipRect(slice.rect)
            canvas.translate(slice.rect.left+p.paddingX,slice.rect.top+(slice.insetY ?: p.paddingY)-slice.layout.getLineTop(slice.first))
            canvas.clipRect(0f,slice.layout.getLineTop(slice.first).toFloat(),slice.layout.width.toFloat(),slice.layout.getLineTop(slice.end).toFloat())
            slice.layout.draw(canvas);canvas.restore()
        }
        canvas.restoreToCount(layer)
    }
}
