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
data class DialogueGeometry(val box: SourceBox, val aspect: Double, val frame: Long) {
    val valid:Boolean get()=listOf(box.x,box.y,box.w,box.h,aspect).all {it.isFinite()} && box.x>=0 && box.y>=0 && box.w>0 && box.h>0 && box.x+box.w<=1.000001 && box.y+box.h<=1.000001 && aspect in .5..4.0 && frame>=0
    companion object {
        fun parse(raw: JSONObject?): DialogueGeometry? {
            if (raw == null) return null
            val a = raw.optDouble("frame_aspect", Double.NaN)
            val b = SourceBox(raw.optDouble("x",Double.NaN), raw.optDouble("y",Double.NaN), raw.optDouble("w",Double.NaN), raw.optDouble("h",Double.NaN))
            val stamp=raw.opt("frame_ms") as? Number ?: return null
            if(!stamp.toDouble().isFinite())return null
            return DialogueGeometry(b,a,stamp.toLong()).takeIf {it.valid}
        }
    }
    fun stabilized(previous: DialogueGeometry?): DialogueGeometry {
        if(previous==null || abs(aspect-previous.aspect)>.001) return this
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
    data class Plan(val mask:RectF, val textRect:RectF, val layout:StaticLayout, val paint:TextPaint, val paddingX:Float, val paddingY:Float)
    private fun n(s:JSONObject,k:String,d:Double,lo:Double,hi:Double):Float = s.optDouble(k,d).let {if(it.isFinite()) it.coerceIn(lo,hi).toFloat() else d.toFloat()}
    private fun color(s:JSONObject,k:String,d:String):Int=try {Color.parseColor(s.optString(k,d))} catch(_:Exception) {Color.parseColor(d)}
    fun plan(text:CharSequence,g:DialogueGeometry,s:JSONObject,width:Int,height:Int):Plan? {
        if(width<1 || height<1 || !g.valid) return null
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
        while(true) {
            var w=minOf(maxW,maxOf(1f,mask.width()))
            while(true) {
                val l=layout(w)
                val noOverflow=(0 until l.lineCount).all {l.getLineWidth(it)<=l.width+1}
                if(l.height+2*py<=maxH && l.lineCount<=maxLines && noOverflow) {chosen=l;chosenW=w;break}
                if(w>=maxW) break
                w=minOf(maxW,w+maxOf(20*unit,maxW*.08f))
            }
            if(chosen!=null || paint.textSize<=minSize) break
            paint.textSize=maxOf(minSize,paint.textSize-maxOf(1f,2*unit))
        }
        val l=chosen ?: return null // caller renders complete legacy card + bounded notice
        val h=l.height+2*py
        val left=(mask.centerX()-chosenW/2).coerceIn(0f,maxOf(0f,width-chosenW))
        val top=(mask.centerY()-h/2).coerceIn(0f,maxOf(0f,height-h))
        return Plan(mask,RectF(left,top,left+chosenW,top+h),l,paint,px,py)
    }
    fun draw(canvas:Canvas,p:Plan,s:JSONObject,alpha:Float) {
        val layer=canvas.saveLayerAlpha(null,(255*alpha).roundToInt().coerceIn(0,255))
        val bg=Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color=color(s,"background_color","#101418")
            this.alpha=(n(s,"background_opacity",100.0,0.0,100.0)/100*255).roundToInt().coerceIn(0,255)
        }
        val background=Path().apply {addRect(p.mask,Path.Direction.CW);addRect(p.textRect,Path.Direction.CW)}
        canvas.drawPath(background,bg)
        p.paint.alpha=255
        canvas.save();canvas.translate(p.textRect.left+p.paddingX,p.textRect.top+p.paddingY);p.layout.draw(canvas);canvas.restore()
        canvas.restoreToCount(layer)
    }
}
