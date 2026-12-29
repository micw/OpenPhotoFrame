package io.github.micw.openphotoframe

import android.content.Intent
import java.io.File
import javax.xml.parsers.DocumentBuilderFactory
import org.junit.Assert.assertTrue
import org.junit.Test
import org.w3c.dom.Element

class MainActivityManifestTest {
    @Test
    fun mainActivityHasSeparateLauncherAndHomeFilters() {
        val manifest = DocumentBuilderFactory.newInstance().newDocumentBuilder()
            .parse(File("src/main/AndroidManifest.xml"))
        val activity = manifest.documentElement.elements("activity").single {
            it.getAttribute("android:name") == ".MainActivity"
        }
        val mainFilters = activity.elements("intent-filter").filter { filter ->
            filter.elements("action").any { it.getAttribute("android:name") == Intent.ACTION_MAIN }
        }.map { filter ->
            filter.elements("category").map { it.getAttribute("android:name") }.toSet()
        }

        assertTrue("Missing launcher filter", setOf(Intent.CATEGORY_LAUNCHER) in mainFilters)
        assertTrue("Missing home filter", setOf(Intent.CATEGORY_HOME, Intent.CATEGORY_DEFAULT) in mainFilters)
    }

    private fun Element.elements(tag: String): List<Element> {
        val nodes = getElementsByTagName(tag)
        return List(nodes.length) { nodes.item(it) as Element }
    }
}
