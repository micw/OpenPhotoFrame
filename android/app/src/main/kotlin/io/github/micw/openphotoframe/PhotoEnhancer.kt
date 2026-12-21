package io.github.micw.openphotoframe

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.media.ExifInterface
import android.util.Log
import java.io.File
import java.io.FileOutputStream
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToInt

/**
 * Gentle, adaptive enhancement for photos sent to the frame by phone.
 * Upright, sized for the panel (long edge 2560 max), levels stretched,
 * dark photos lifted, mild color for the small LCD. The untouched
 * original is kept in a hidden .originals folder next to the result.
 * Any failure leaves the original as the slideshow photo.
 */
object PhotoEnhancer {
    private const val TAG = "PhotoEnhancer"
    private const val MAX_LONG = 2560
    private const val MAX_SHORT = 1440

    /** Returns the path of the photo the slideshow should show. */
    fun process(rawPath: String, targetDir: String): String {
        val raw = File(rawPath)
        val stem = raw.nameWithoutExtension
        val originals = File(targetDir, ".originals").apply { mkdirs() }
        val kept = File(originals, raw.name)
        return try {
            val out = File(targetDir, "$stem.jpg")
            val tmp = File(File(targetDir, ".incoming").apply { mkdirs() }, "$stem.enh.jpg")
            enhance(raw, tmp)
            // Skip photos the frame already has: compare the enhanced copy with the
            // slideshow photos, which were enhanced the same way
            try {
                val dup = findDuplicate(tmp, File(targetDir).parentFile ?: File(targetDir))
                if (dup != null) {
                    tmp.delete(); raw.delete()
                    Log.i(TAG, "Duplicate of ${dup.name}, not added")
                    return dup.path
                }
            } catch (e: Throwable) {
                Log.w(TAG, "Duplicate check skipped: ${e.message}")
            }
            raw.copyTo(kept, overwrite = true)
            raw.delete()
            if (!tmp.renameTo(out)) { tmp.copyTo(out, true); tmp.delete() }
            out.path
        } catch (e: Throwable) {
            Log.w(TAG, "Enhance failed, keeping original: ${e.message}")
            val fallback = File(targetDir, raw.name)
            if (!raw.renameTo(fallback)) { raw.copyTo(fallback, true); raw.delete() }
            fallback.path
        }
    }

    private const val CHECK_BUDGET_MS = 8_000L
    private val EXTS = setOf("jpg", "jpeg", "png", "webp", "heic", "heif")

    /** 256-bit difference hash of a small, upright, grey copy of the photo. */
    private fun fingerprint(f: File): LongArray? {
        val b = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(f.path, b)
        if (b.outWidth <= 0) return null
        var s = 1
        while (min(b.outWidth, b.outHeight) / (s * 2) >= 64) s *= 2
        val small = BitmapFactory.decodeFile(f.path, BitmapFactory.Options().apply { inSampleSize = s }) ?: return null
        val rot = try {
            when (ExifInterface(f.path).getAttributeInt(ExifInterface.TAG_ORIENTATION, 1)) {
                ExifInterface.ORIENTATION_ROTATE_90 -> 90f
                ExifInterface.ORIENTATION_ROTATE_180 -> 180f
                ExifInterface.ORIENTATION_ROTATE_270 -> 270f
                else -> 0f
            }
        } catch (_: Exception) { 0f }
        val up = if (rot != 0f) Bitmap.createBitmap(small, 0, 0, small.width, small.height, Matrix().apply { postRotate(rot) }, true) else small
        val mid = Bitmap.createScaledBitmap(up, 68, 64, true)
        val g = Bitmap.createScaledBitmap(mid, 17, 16, true)
        mid.recycle()
        val out = LongArray(4)
        var bit = 0
        for (y in 0 until 16) for (x in 0 until 16) {
            val a = g.getPixel(x, y); val c = g.getPixel(x + 1, y)
            val la = ((a shr 16) and 255) * 77 + ((a shr 8) and 255) * 150 + (a and 255) * 29
            val lc = ((c shr 16) and 255) * 77 + ((c shr 8) and 255) * 150 + (c and 255) * 29
            if (la > lc) out[bit / 64] = out[bit / 64] or (1L shl (bit % 64))
            bit++
        }
        if (up !== small) up.recycle()
        small.recycle(); g.recycle()
        return out
    }

    private fun distance(a: LongArray, b: LongArray): Int =
        (0 until 4).sumOf { java.lang.Long.bitCount(a[it] xor b[it]) }

    /** Compares the new photo with every slideshow photo, using a cached fingerprint list. */
    private fun findDuplicate(raw: File, root: File): File? {
        val mine = fingerprint(raw) ?: return null
        val cacheFile = File("/data/user/0/io.github.micw.openphotoframe/cache/fingerprints.txt")
        val cache = HashMap<String, Pair<Long, LongArray>>()
        if (cacheFile.exists()) cacheFile.readLines().forEach { line ->
            val p = line.split('\t')
            if (p.size == 6) cache[p[0]] = Pair(p[1].toLong(), longArrayOf(p[2].toLong(), p[3].toLong(), p[4].toLong(), p[5].toLong()))
        }
        val fresh = HashMap<String, Pair<Long, LongArray>>()
        var found: File? = null
        var best = 999; var scanned = 0
        // Safety: never hold a photo back because the check is slow. After the time
        // budget the photo is added anyway; fingerprints done so far are cached, so
        // the next check gets further.
        val t0 = System.currentTimeMillis()
        var timedOut = false
        val files = root.walkTopDown().onEnter { !it.name.startsWith(".") }.filter {
            it.isFile && it.extension.lowercase() in EXTS && it.path != raw.path
        }
        for (f in files) {
            val hit = cache[f.path]
            val cached = if (hit != null && hit.first == f.lastModified()) hit.second else null
            if (cached == null && System.currentTimeMillis() - t0 > CHECK_BUDGET_MS) { timedOut = true; continue }
            val fp = cached ?: fingerprint(f)
            if (fp != null) {
                fresh[f.path] = Pair(f.lastModified(), fp)
                val d = distance(mine, fp); scanned++
                if (d < best) best = d
                if (found == null && d <= 36) found = f
            }
        }
        if (timedOut) Log.i(TAG, "Duplicate check ran out of time after $scanned photos; photo added, cache warmed")
        try {
            cacheFile.writeText(fresh.entries.joinToString("\n") { (k, v) ->
                "$k\t${v.first}\t${v.second.joinToString("\t")}"
            })
        } catch (_: Exception) {}
        Log.i(TAG, "Duplicate check: $scanned photos in ${root.path}, closest $best")
        return found
    }

    private fun enhance(src: File, dst: File) {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(src.path, bounds)
        if (bounds.outWidth <= 0) throw IllegalStateException("not decodable")
        var sample = 1
        while (max(bounds.outWidth, bounds.outHeight) / (sample * 2) >= MAX_LONG) sample *= 2
        val opts = BitmapFactory.Options().apply {
            inSampleSize = sample
            inPreferredConfig = Bitmap.Config.ARGB_8888
        }
        var bmp = BitmapFactory.decodeFile(src.path, opts) ?: throw IllegalStateException("decode")

        // Upright
        val rot = try {
            when (ExifInterface(src.path).getAttributeInt(ExifInterface.TAG_ORIENTATION, 1)) {
                ExifInterface.ORIENTATION_ROTATE_90 -> 90f
                ExifInterface.ORIENTATION_ROTATE_180 -> 180f
                ExifInterface.ORIENTATION_ROTATE_270 -> 270f
                else -> 0f
            }
        } catch (_: Exception) { 0f }

        // Size for the panel
        val w0 = bmp.width; val h0 = bmp.height
        val rw = if (rot == 90f || rot == 270f) h0 else w0
        val rh = if (rot == 90f || rot == 270f) w0 else h0
        val s = if (rw >= rh) min(1f, min(MAX_LONG.toFloat() / rw, MAX_SHORT.toFloat() / rh))
                else min(1f, min(MAX_SHORT.toFloat() / rw, MAX_LONG.toFloat() / rh))
        if (rot != 0f || s < 1f) {
            val m = Matrix().apply { postScale(s, s); postRotate(rot) }
            val nb = Bitmap.createBitmap(bmp, 0, 0, w0, h0, m, true)
            if (nb !== bmp) bmp.recycle()
            bmp = nb
        }

        val w = bmp.width; val h = bmp.height
        val px = IntArray(w * h)
        bmp.getPixels(px, 0, w, 0, 0, w, h)

        // Luminance histogram and saturation sample
        val hist = IntArray(256)
        var satSum = 0L; var satN = 0
        for (i in px.indices) {
            val c = px[i]
            val r = (c shr 16) and 255; val g = (c shr 8) and 255; val b = c and 255
            hist[(r * 77 + g * 150 + b * 29) shr 8]++
            if (i and 15 == 0) {
                val mx = max(r, max(g, b)); val mn = min(r, min(g, b))
                satSum += if (mx == 0) 0 else (mx - mn) * 255 / mx
                satN++
            }
        }
        val total = px.size.toLong()
        fun pct(p: Double): Int {
            val t = total * p; var c = 0L
            for (i in 0..255) { c += hist[i]; if (c >= t) return i }
            return 255
        }
        var lo = min(pct(0.004), 28); var hi = max(pct(0.996), 225)
        val lut = IntArray(256) { it }
        if (lo > 3 || hi < 252) {
            val sc = 255.0 / max(1, hi - lo)
            for (i in 0..255) lut[i] = ((i - lo) * sc).roundToInt().coerceIn(0, 255)
        }
        var mean = 0.0
        for (i in 0..255) mean += lut[i].toDouble() * hist[i]
        mean /= total
        val gamma = when {
            mean < 105 -> (mean / 118.0).pow(0.6).coerceIn(0.72, 1.0)
            mean > 175 -> (mean / 160.0).pow(0.5).coerceAtMost(1.15)
            else -> 1.0
        }
        if (gamma != 1.0) for (i in 0..255) lut[i] = (255 * (lut[i] / 255.0).pow(gamma)).roundToInt().coerceIn(0, 255)
        // mild contrast folded into the curve
        for (i in 0..255) lut[i] = ((lut[i] - 128) * 1.04 + 128).roundToInt().coerceIn(0, 255)

        val sat = if (satN > 0) satSum / satN else 255
        val sf = if (sat < 70) 1.12f else if (sat < 110) 1.06f else 1.0f

        for (i in px.indices) {
            val c = px[i]
            var r = lut[(c shr 16) and 255]; var g = lut[(c shr 8) and 255]; var b = lut[c and 255]
            if (sf != 1.0f) {
                val l = (r * 77 + g * 150 + b * 29) shr 8
                r = (l + (r - l) * sf).roundToInt().coerceIn(0, 255)
                g = (l + (g - l) * sf).roundToInt().coerceIn(0, 255)
                b = (l + (b - l) * sf).roundToInt().coerceIn(0, 255)
            }
            px[i] = (0xFF shl 24) or (r shl 16) or (g shl 8) or b
        }
        val out = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        out.setPixels(px, 0, w, 0, 0, w, h)
        bmp.recycle()
        FileOutputStream(dst).use { out.compress(Bitmap.CompressFormat.JPEG, 90, it) }
        out.recycle()
        Log.i(TAG, "Enhanced ${src.name}: ${w}x$h lo=$lo hi=$hi gamma=${"%.2f".format(gamma)} sat=$sf")
    }
}
