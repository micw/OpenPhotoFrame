# Android release runtime licenses

With Flutter 3.47.7 and the [locked packages](../../pubspec.lock) for 1.16.0+24, Gradle resolved **nine Flutter plugin projects and 92 external modules** on `:app:releaseRuntimeClasspath`. Of those modules, **83 supplied a JAR or AAR** and nine only contributed metadata to this resolution. This inventory covers the inputs for all three [CI release splits](../../.github/workflows/build-apk.yml), not a claim that every class survives shrinking or that a published APK contains all notices. No APK was built or signed for this report.

The [app build](../../android/app/build.gradle.kts) declares only JUnit under `testImplementation`; **that does not mean the runtime classpath is empty**. Flutter, the Kotlin plugin and plugin subprojects add dependencies. For example, `photo_manager` brings in Glide and `shared_preferences_android` brings in AndroidX DataStore. Gradle 9.3.1, Android Gradle Plugin 9.1.1, the Kotlin build plugin 2.4.20 and JUnit 4.13.2 are not counted as runtime libraries. Kotlin runtime modules are counted below.

## Android plugin projects

These are the project nodes other than `:app`, matched against `.flutter-plugins-dependencies` and the [locked packages](../../pubspec.lock). Their package-root licenses are also in the [Pub review](pub.md); do not count them as additional Maven artifacts.

| Package license | Projects and locked versions |
| --- | --- |
| MIT | `file_picker` 8.3.7, `permission_handler_android` 13.0.1, `screen_brightness_android` 2.1.3 |
| BSD-3-Clause | `flutter_plugin_android_lifecycle` 2.0.33, `package_info_plus` 9.0.0, `path_provider_android` 2.2.22, `shared_preferences_android` 2.4.18, `wakelock_plus` 1.4.0 |
| Apache-2.0 | `photo_manager` 3.8.3 |

## Evidence and release checks

- **Apache-2.0:** 82 POMs declare this alone. `listenablefuture` inherits it from [guava-parent 26.0-android](https://repo.maven.apache.org/maven2/com/google/guava/guava-parent/26.0-android/guava-parent-26.0-android.pom). Include the [license](https://www.apache.org/licenses/LICENSE-2.0), preserve applicable attributions and NOTICE content, and identify changes to modified files.
- **Kotlin:** the [standard library credits](https://github.com/JetBrains/kotlin/blob/v2.4.20/license/README.md) identify third-party code not listed separately in the POM. Keep the ThreeTen Backport and Boost texts and GWT and Guava credits in [Android notices](Android-NOTICES.txt).
- **DataStore:** `datastore-preferences-external-protobuf` is repackaged proto-lite under **BSD-3-Clause**, not the Apache license of adjacent modules. Preserve its copyright, conditions and disclaimer and observe the non-endorsement clause. `datastore-core-android` includes `libdatastore_shared_counter.so` for arm64-v8a, armeabi-v7a, x86 and x86_64; x86 is not a CI release split.
- **Glide:** all four POMs list Simplified BSD and Apache-2.0. The [4.15.1 license](https://github.com/bumptech/glide/blob/v4.15.1/LICENSE) assigns terms by source, not a free choice: BSD-style for unmarked main code, Apache-2.0 for DiskLruCache and **MIT for the GIF decoder**. Both `DiskLruCache.class` and `StandardGifDecoder.class` occur in the resolved archives. Retain the full upstream notices including the MIT copyright and permission text. The license also discusses GIF encoder sources; no separate encoder module resolved.
- **Flutter:** the four `io.flutter` POMs omit licenses. The Java embedding and three ABI-specific `libflutter.so` inputs match the [engine revision](https://github.com/flutter/flutter/blob/3.47.7/bin/internal/engine.version). Flutter 3.47.7 and Dart 3.13.5 have [Flutter](https://github.com/flutter/flutter/blob/3.47.7/LICENSE) and [Dart](https://github.com/dart-lang/sdk/blob/3.13.5/LICENSE) BSD-3-Clause terms for their own code. The engine is **not BSD-only**. Preserve the [engine license bundle](pub.md#sdk-evidence). Unlike Flutter 3.41.6, this bundle does not list `fallback_root_certificates`. The SDK's `bin/cache/pkg/sky_engine/LICENSE` SHA-256 was `3c0040023a5789bf56d6bf41fd44f08b21758523d41f128fb7dd6beb398d1191`. Its notices include Skia, ICU, BoringSSL and many other components; they are not a per-ABI linkage manifest. Generated Dart AOT code (`libapp.so`) is not a Maven module.
- **Distribution gap:** [Flutter's license collector](https://github.com/flutter/flutter/blob/3.47.7/packages/flutter_tools/lib/src/license_collector.dart) reads package notices and additional license files, not this Maven graph. A filename scan of resolved archives and their nested JARs found license entries only for AndroidX Annotation JVM and ExifInterface. Neither that scan nor a POM rules out embedded third-party code or proves that recipients receive the required texts. Check each release APK and accompanying materials, add missing licenses and notices, and verify users can access them. This inventory does not replace those texts.

## Resolved external modules

Each coordinate links to its exact upstream POM. Versions are selected versions after conflict resolution, not all requested versions. **Metadata** means no separate binary in the external artifact view (including the coroutines BOM and multiplatform redirects). “Glide” and “Flutter” refer to the exceptions above.

| Module and version (POM) | Input | License evidence |
| --- | --- | --- |
| [`androidx.activity:activity-ktx:1.8.1`](https://dl.google.com/dl/android/maven2/androidx/activity/activity-ktx/1.8.1/activity-ktx-1.8.1.pom) | AAR | Apache-2.0 |
| [`androidx.activity:activity:1.8.1`](https://dl.google.com/dl/android/maven2/androidx/activity/activity/1.8.1/activity-1.8.1.pom) | AAR | Apache-2.0 |
| [`androidx.annotation:annotation-experimental:1.4.0`](https://dl.google.com/dl/android/maven2/androidx/annotation/annotation-experimental/1.4.0/annotation-experimental-1.4.0.pom) | AAR | Apache-2.0 |
| [`androidx.annotation:annotation-jvm:1.9.1`](https://dl.google.com/dl/android/maven2/androidx/annotation/annotation-jvm/1.9.1/annotation-jvm-1.9.1.pom) | JAR | Apache-2.0 |
| [`androidx.annotation:annotation:1.9.1`](https://dl.google.com/dl/android/maven2/androidx/annotation/annotation/1.9.1/annotation-1.9.1.pom) | Metadata | Apache-2.0 |
| [`androidx.appcompat:appcompat-resources:1.1.0`](https://dl.google.com/dl/android/maven2/androidx/appcompat/appcompat-resources/1.1.0/appcompat-resources-1.1.0.pom) | AAR | Apache-2.0 |
| [`androidx.appcompat:appcompat:1.1.0`](https://dl.google.com/dl/android/maven2/androidx/appcompat/appcompat/1.1.0/appcompat-1.1.0.pom) | AAR | Apache-2.0 |
| [`androidx.arch.core:core-common:2.2.0`](https://dl.google.com/dl/android/maven2/androidx/arch/core/core-common/2.2.0/core-common-2.2.0.pom) | JAR | Apache-2.0 |
| [`androidx.arch.core:core-runtime:2.2.0`](https://dl.google.com/dl/android/maven2/androidx/arch/core/core-runtime/2.2.0/core-runtime-2.2.0.pom) | AAR | Apache-2.0 |
| [`androidx.asynclayoutinflater:asynclayoutinflater:1.0.0`](https://dl.google.com/dl/android/maven2/androidx/asynclayoutinflater/asynclayoutinflater/1.0.0/asynclayoutinflater-1.0.0.pom) | AAR | Apache-2.0 |
| [`androidx.collection:collection-ktx:1.1.0`](https://dl.google.com/dl/android/maven2/androidx/collection/collection-ktx/1.1.0/collection-ktx-1.1.0.pom) | JAR | Apache-2.0 |
| [`androidx.collection:collection:1.1.0`](https://dl.google.com/dl/android/maven2/androidx/collection/collection/1.1.0/collection-1.1.0.pom) | JAR | Apache-2.0 |
| [`androidx.concurrent:concurrent-futures:1.1.0`](https://dl.google.com/dl/android/maven2/androidx/concurrent/concurrent-futures/1.1.0/concurrent-futures-1.1.0.pom) | JAR | Apache-2.0 |
| [`androidx.coordinatorlayout:coordinatorlayout:1.0.0`](https://dl.google.com/dl/android/maven2/androidx/coordinatorlayout/coordinatorlayout/1.0.0/coordinatorlayout-1.0.0.pom) | AAR | Apache-2.0 |
| [`androidx.core:core-ktx:1.13.1`](https://dl.google.com/dl/android/maven2/androidx/core/core-ktx/1.13.1/core-ktx-1.13.1.pom) | AAR | Apache-2.0 |
| [`androidx.core:core:1.13.1`](https://dl.google.com/dl/android/maven2/androidx/core/core/1.13.1/core-1.13.1.pom) | AAR | Apache-2.0 |
| [`androidx.cursoradapter:cursoradapter:1.0.0`](https://dl.google.com/dl/android/maven2/androidx/cursoradapter/cursoradapter/1.0.0/cursoradapter-1.0.0.pom) | AAR | Apache-2.0 |
| [`androidx.customview:customview:1.1.0`](https://dl.google.com/dl/android/maven2/androidx/customview/customview/1.1.0/customview-1.1.0.pom) | AAR | Apache-2.0 |
| [`androidx.datastore:datastore-android:1.1.7`](https://dl.google.com/dl/android/maven2/androidx/datastore/datastore-android/1.1.7/datastore-android-1.1.7.pom) | AAR | Apache-2.0 |
| [`androidx.datastore:datastore-core-android:1.1.7`](https://dl.google.com/dl/android/maven2/androidx/datastore/datastore-core-android/1.1.7/datastore-core-android-1.1.7.pom) | AAR | Apache-2.0 |
| [`androidx.datastore:datastore-core-okio-jvm:1.1.7`](https://dl.google.com/dl/android/maven2/androidx/datastore/datastore-core-okio-jvm/1.1.7/datastore-core-okio-jvm-1.1.7.pom) | JAR | Apache-2.0 |
| [`androidx.datastore:datastore-core-okio:1.1.7`](https://dl.google.com/dl/android/maven2/androidx/datastore/datastore-core-okio/1.1.7/datastore-core-okio-1.1.7.pom) | Metadata | Apache-2.0 |
| [`androidx.datastore:datastore-core:1.1.7`](https://dl.google.com/dl/android/maven2/androidx/datastore/datastore-core/1.1.7/datastore-core-1.1.7.pom) | Metadata | Apache-2.0 |
| [`androidx.datastore:datastore-preferences-android:1.1.7`](https://dl.google.com/dl/android/maven2/androidx/datastore/datastore-preferences-android/1.1.7/datastore-preferences-android-1.1.7.pom) | AAR | Apache-2.0 |
| [`androidx.datastore:datastore-preferences-core-android:1.1.7`](https://dl.google.com/dl/android/maven2/androidx/datastore/datastore-preferences-core-android/1.1.7/datastore-preferences-core-android-1.1.7.pom) | AAR | Apache-2.0 |
| [`androidx.datastore:datastore-preferences-core:1.1.7`](https://dl.google.com/dl/android/maven2/androidx/datastore/datastore-preferences-core/1.1.7/datastore-preferences-core-1.1.7.pom) | Metadata | Apache-2.0 |
| [`androidx.datastore:datastore-preferences-external-protobuf:1.1.7`](https://dl.google.com/dl/android/maven2/androidx/datastore/datastore-preferences-external-protobuf/1.1.7/datastore-preferences-external-protobuf-1.1.7.pom) | JAR | BSD-3-Clause |
| [`androidx.datastore:datastore-preferences-proto:1.1.7`](https://dl.google.com/dl/android/maven2/androidx/datastore/datastore-preferences-proto/1.1.7/datastore-preferences-proto-1.1.7.pom) | JAR | Apache-2.0 |
| [`androidx.datastore:datastore-preferences:1.1.7`](https://dl.google.com/dl/android/maven2/androidx/datastore/datastore-preferences/1.1.7/datastore-preferences-1.1.7.pom) | Metadata | Apache-2.0 |
| [`androidx.datastore:datastore:1.1.7`](https://dl.google.com/dl/android/maven2/androidx/datastore/datastore/1.1.7/datastore-1.1.7.pom) | Metadata | Apache-2.0 |
| [`androidx.documentfile:documentfile:1.0.0`](https://dl.google.com/dl/android/maven2/androidx/documentfile/documentfile/1.0.0/documentfile-1.0.0.pom) | AAR | Apache-2.0 |
| [`androidx.drawerlayout:drawerlayout:1.0.0`](https://dl.google.com/dl/android/maven2/androidx/drawerlayout/drawerlayout/1.0.0/drawerlayout-1.0.0.pom) | AAR | Apache-2.0 |
| [`androidx.exifinterface:exifinterface:1.4.1`](https://dl.google.com/dl/android/maven2/androidx/exifinterface/exifinterface/1.4.1/exifinterface-1.4.1.pom) | AAR | Apache-2.0 |
| [`androidx.fragment:fragment-ktx:1.7.1`](https://dl.google.com/dl/android/maven2/androidx/fragment/fragment-ktx/1.7.1/fragment-ktx-1.7.1.pom) | AAR | Apache-2.0 |
| [`androidx.fragment:fragment:1.7.1`](https://dl.google.com/dl/android/maven2/androidx/fragment/fragment/1.7.1/fragment-1.7.1.pom) | AAR | Apache-2.0 |
| [`androidx.interpolator:interpolator:1.0.0`](https://dl.google.com/dl/android/maven2/androidx/interpolator/interpolator/1.0.0/interpolator-1.0.0.pom) | AAR | Apache-2.0 |
| [`androidx.legacy:legacy-support-core-ui:1.0.0`](https://dl.google.com/dl/android/maven2/androidx/legacy/legacy-support-core-ui/1.0.0/legacy-support-core-ui-1.0.0.pom) | AAR | Apache-2.0 |
| [`androidx.legacy:legacy-support-core-utils:1.0.0`](https://dl.google.com/dl/android/maven2/androidx/legacy/legacy-support-core-utils/1.0.0/legacy-support-core-utils-1.0.0.pom) | AAR | Apache-2.0 |
| [`androidx.lifecycle:lifecycle-common-java8:2.7.0`](https://dl.google.com/dl/android/maven2/androidx/lifecycle/lifecycle-common-java8/2.7.0/lifecycle-common-java8-2.7.0.pom) | JAR | Apache-2.0 |
| [`androidx.lifecycle:lifecycle-common:2.7.0`](https://dl.google.com/dl/android/maven2/androidx/lifecycle/lifecycle-common/2.7.0/lifecycle-common-2.7.0.pom) | JAR | Apache-2.0 |
| [`androidx.lifecycle:lifecycle-livedata-core-ktx:2.7.0`](https://dl.google.com/dl/android/maven2/androidx/lifecycle/lifecycle-livedata-core-ktx/2.7.0/lifecycle-livedata-core-ktx-2.7.0.pom) | AAR | Apache-2.0 |
| [`androidx.lifecycle:lifecycle-livedata-core:2.7.0`](https://dl.google.com/dl/android/maven2/androidx/lifecycle/lifecycle-livedata-core/2.7.0/lifecycle-livedata-core-2.7.0.pom) | AAR | Apache-2.0 |
| [`androidx.lifecycle:lifecycle-livedata:2.7.0`](https://dl.google.com/dl/android/maven2/androidx/lifecycle/lifecycle-livedata/2.7.0/lifecycle-livedata-2.7.0.pom) | AAR | Apache-2.0 |
| [`androidx.lifecycle:lifecycle-process:2.7.0`](https://dl.google.com/dl/android/maven2/androidx/lifecycle/lifecycle-process/2.7.0/lifecycle-process-2.7.0.pom) | AAR | Apache-2.0 |
| [`androidx.lifecycle:lifecycle-runtime-ktx:2.7.0`](https://dl.google.com/dl/android/maven2/androidx/lifecycle/lifecycle-runtime-ktx/2.7.0/lifecycle-runtime-ktx-2.7.0.pom) | AAR | Apache-2.0 |
| [`androidx.lifecycle:lifecycle-runtime:2.7.0`](https://dl.google.com/dl/android/maven2/androidx/lifecycle/lifecycle-runtime/2.7.0/lifecycle-runtime-2.7.0.pom) | AAR | Apache-2.0 |
| [`androidx.lifecycle:lifecycle-viewmodel-ktx:2.7.0`](https://dl.google.com/dl/android/maven2/androidx/lifecycle/lifecycle-viewmodel-ktx/2.7.0/lifecycle-viewmodel-ktx-2.7.0.pom) | AAR | Apache-2.0 |
| [`androidx.lifecycle:lifecycle-viewmodel-savedstate:2.7.0`](https://dl.google.com/dl/android/maven2/androidx/lifecycle/lifecycle-viewmodel-savedstate/2.7.0/lifecycle-viewmodel-savedstate-2.7.0.pom) | AAR | Apache-2.0 |
| [`androidx.lifecycle:lifecycle-viewmodel:2.7.0`](https://dl.google.com/dl/android/maven2/androidx/lifecycle/lifecycle-viewmodel/2.7.0/lifecycle-viewmodel-2.7.0.pom) | AAR | Apache-2.0 |
| [`androidx.loader:loader:1.0.0`](https://dl.google.com/dl/android/maven2/androidx/loader/loader/1.0.0/loader-1.0.0.pom) | AAR | Apache-2.0 |
| [`androidx.localbroadcastmanager:localbroadcastmanager:1.0.0`](https://dl.google.com/dl/android/maven2/androidx/localbroadcastmanager/localbroadcastmanager/1.0.0/localbroadcastmanager-1.0.0.pom) | AAR | Apache-2.0 |
| [`androidx.preference:preference:1.2.1`](https://dl.google.com/dl/android/maven2/androidx/preference/preference/1.2.1/preference-1.2.1.pom) | AAR | Apache-2.0 |
| [`androidx.print:print:1.0.0`](https://dl.google.com/dl/android/maven2/androidx/print/print/1.0.0/print-1.0.0.pom) | AAR | Apache-2.0 |
| [`androidx.profileinstaller:profileinstaller:1.3.1`](https://dl.google.com/dl/android/maven2/androidx/profileinstaller/profileinstaller/1.3.1/profileinstaller-1.3.1.pom) | AAR | Apache-2.0 |
| [`androidx.recyclerview:recyclerview:1.0.0`](https://dl.google.com/dl/android/maven2/androidx/recyclerview/recyclerview/1.0.0/recyclerview-1.0.0.pom) | AAR | Apache-2.0 |
| [`androidx.savedstate:savedstate-ktx:1.2.1`](https://dl.google.com/dl/android/maven2/androidx/savedstate/savedstate-ktx/1.2.1/savedstate-ktx-1.2.1.pom) | AAR | Apache-2.0 |
| [`androidx.savedstate:savedstate:1.2.1`](https://dl.google.com/dl/android/maven2/androidx/savedstate/savedstate/1.2.1/savedstate-1.2.1.pom) | AAR | Apache-2.0 |
| [`androidx.slidingpanelayout:slidingpanelayout:1.2.0`](https://dl.google.com/dl/android/maven2/androidx/slidingpanelayout/slidingpanelayout/1.2.0/slidingpanelayout-1.2.0.pom) | AAR | Apache-2.0 |
| [`androidx.startup:startup-runtime:1.1.1`](https://dl.google.com/dl/android/maven2/androidx/startup/startup-runtime/1.1.1/startup-runtime-1.1.1.pom) | AAR | Apache-2.0 |
| [`androidx.swiperefreshlayout:swiperefreshlayout:1.0.0`](https://dl.google.com/dl/android/maven2/androidx/swiperefreshlayout/swiperefreshlayout/1.0.0/swiperefreshlayout-1.0.0.pom) | AAR | Apache-2.0 |
| [`androidx.tracing:tracing:1.2.0`](https://dl.google.com/dl/android/maven2/androidx/tracing/tracing/1.2.0/tracing-1.2.0.pom) | AAR | Apache-2.0 |
| [`androidx.transition:transition:1.4.1`](https://dl.google.com/dl/android/maven2/androidx/transition/transition/1.4.1/transition-1.4.1.pom) | AAR | Apache-2.0 |
| [`androidx.vectordrawable:vectordrawable-animated:1.1.0`](https://dl.google.com/dl/android/maven2/androidx/vectordrawable/vectordrawable-animated/1.1.0/vectordrawable-animated-1.1.0.pom) | AAR | Apache-2.0 |
| [`androidx.vectordrawable:vectordrawable:1.1.0`](https://dl.google.com/dl/android/maven2/androidx/vectordrawable/vectordrawable/1.1.0/vectordrawable-1.1.0.pom) | AAR | Apache-2.0 |
| [`androidx.versionedparcelable:versionedparcelable:1.1.1`](https://dl.google.com/dl/android/maven2/androidx/versionedparcelable/versionedparcelable/1.1.1/versionedparcelable-1.1.1.pom) | AAR | Apache-2.0 |
| [`androidx.viewpager:viewpager:1.0.0`](https://dl.google.com/dl/android/maven2/androidx/viewpager/viewpager/1.0.0/viewpager-1.0.0.pom) | AAR | Apache-2.0 |
| [`androidx.window.extensions.core:core:1.0.0`](https://dl.google.com/dl/android/maven2/androidx/window/extensions/core/core/1.0.0/core-1.0.0.pom) | AAR | Apache-2.0 |
| [`androidx.window:window-java:1.2.0`](https://dl.google.com/dl/android/maven2/androidx/window/window-java/1.2.0/window-java-1.2.0.pom) | AAR | Apache-2.0 |
| [`androidx.window:window:1.2.0`](https://dl.google.com/dl/android/maven2/androidx/window/window/1.2.0/window-1.2.0.pom) | AAR | Apache-2.0 |
| [`com.getkeepsafe.relinker:relinker:1.4.5`](https://repo.maven.apache.org/maven2/com/getkeepsafe/relinker/relinker/1.4.5/relinker-1.4.5.pom) | AAR | Apache-2.0 |
| [`com.github.bumptech.glide:annotations:4.15.1`](https://repo.maven.apache.org/maven2/com/github/bumptech/glide/annotations/4.15.1/annotations-4.15.1.pom) | JAR | Glide |
| [`com.github.bumptech.glide:disklrucache:4.15.1`](https://repo.maven.apache.org/maven2/com/github/bumptech/glide/disklrucache/4.15.1/disklrucache-4.15.1.pom) | JAR | Glide |
| [`com.github.bumptech.glide:gifdecoder:4.15.1`](https://repo.maven.apache.org/maven2/com/github/bumptech/glide/gifdecoder/4.15.1/gifdecoder-4.15.1.pom) | AAR | Glide |
| [`com.github.bumptech.glide:glide:4.15.1`](https://repo.maven.apache.org/maven2/com/github/bumptech/glide/glide/4.15.1/glide-4.15.1.pom) | AAR | Glide |
| [`com.google.guava:listenablefuture:1.0`](https://repo.maven.apache.org/maven2/com/google/guava/listenablefuture/1.0/listenablefuture-1.0.pom) | JAR | Apache-2.0 (parent) |
| [`com.squareup.okio:okio-jvm:3.4.0`](https://repo.maven.apache.org/maven2/com/squareup/okio/okio-jvm/3.4.0/okio-jvm-3.4.0.pom) | JAR | Apache-2.0 |
| [`com.squareup.okio:okio:3.4.0`](https://repo.maven.apache.org/maven2/com/squareup/okio/okio/3.4.0/okio-3.4.0.pom) | Metadata | Apache-2.0 |
| [`io.flutter:arm64_v8a_release:1.0.0-deb287481e3ce9468f3434937ced4240a70539ca`](https://storage.googleapis.com/download.flutter.io/io/flutter/arm64_v8a_release/1.0.0-deb287481e3ce9468f3434937ced4240a70539ca/arm64_v8a_release-1.0.0-deb287481e3ce9468f3434937ced4240a70539ca.pom) | JAR | Flutter |
| [`io.flutter:armeabi_v7a_release:1.0.0-deb287481e3ce9468f3434937ced4240a70539ca`](https://storage.googleapis.com/download.flutter.io/io/flutter/armeabi_v7a_release/1.0.0-deb287481e3ce9468f3434937ced4240a70539ca/armeabi_v7a_release-1.0.0-deb287481e3ce9468f3434937ced4240a70539ca.pom) | JAR | Flutter |
| [`io.flutter:flutter_embedding_release:1.0.0-deb287481e3ce9468f3434937ced4240a70539ca`](https://storage.googleapis.com/download.flutter.io/io/flutter/flutter_embedding_release/1.0.0-deb287481e3ce9468f3434937ced4240a70539ca/flutter_embedding_release-1.0.0-deb287481e3ce9468f3434937ced4240a70539ca.pom) | JAR | Flutter |
| [`io.flutter:x86_64_release:1.0.0-deb287481e3ce9468f3434937ced4240a70539ca`](https://storage.googleapis.com/download.flutter.io/io/flutter/x86_64_release/1.0.0-deb287481e3ce9468f3434937ced4240a70539ca/x86_64_release-1.0.0-deb287481e3ce9468f3434937ced4240a70539ca.pom) | JAR | Flutter |
| [`org.jetbrains.kotlin:kotlin-android-extensions-runtime:1.9.22`](https://repo.maven.apache.org/maven2/org/jetbrains/kotlin/kotlin-android-extensions-runtime/1.9.22/kotlin-android-extensions-runtime-1.9.22.pom) | JAR | Apache-2.0 |
| [`org.jetbrains.kotlin:kotlin-parcelize-runtime:1.9.22`](https://repo.maven.apache.org/maven2/org/jetbrains/kotlin/kotlin-parcelize-runtime/1.9.22/kotlin-parcelize-runtime-1.9.22.pom) | JAR | Apache-2.0 |
| [`org.jetbrains.kotlin:kotlin-stdlib-jdk7:1.9.22`](https://repo.maven.apache.org/maven2/org/jetbrains/kotlin/kotlin-stdlib-jdk7/1.9.22/kotlin-stdlib-jdk7-1.9.22.pom) | JAR | Apache-2.0 |
| [`org.jetbrains.kotlin:kotlin-stdlib-jdk8:1.8.20`](https://repo.maven.apache.org/maven2/org/jetbrains/kotlin/kotlin-stdlib-jdk8/1.8.20/kotlin-stdlib-jdk8-1.8.20.pom) | JAR | Apache-2.0 |
| [`org.jetbrains.kotlin:kotlin-stdlib:2.4.20`](https://repo.maven.apache.org/maven2/org/jetbrains/kotlin/kotlin-stdlib/2.4.20/kotlin-stdlib-2.4.20.pom) | JAR | Apache-2.0 |
| [`org.jetbrains.kotlinx:kotlinx-coroutines-android:1.7.3`](https://repo.maven.apache.org/maven2/org/jetbrains/kotlinx/kotlinx-coroutines-android/1.7.3/kotlinx-coroutines-android-1.7.3.pom) | JAR | Apache-2.0 |
| [`org.jetbrains.kotlinx:kotlinx-coroutines-bom:1.7.3`](https://repo.maven.apache.org/maven2/org/jetbrains/kotlinx/kotlinx-coroutines-bom/1.7.3/kotlinx-coroutines-bom-1.7.3.pom) | Metadata | Apache-2.0 |
| [`org.jetbrains.kotlinx:kotlinx-coroutines-core-jvm:1.7.3`](https://repo.maven.apache.org/maven2/org/jetbrains/kotlinx/kotlinx-coroutines-core-jvm/1.7.3/kotlinx-coroutines-core-jvm-1.7.3.pom) | JAR | Apache-2.0 |
| [`org.jetbrains.kotlinx:kotlinx-coroutines-core:1.7.3`](https://repo.maven.apache.org/maven2/org/jetbrains/kotlinx/kotlinx-coroutines-core/1.7.3/kotlinx-coroutines-core-1.7.3.pom) | Metadata | Apache-2.0 |
| [`org.jetbrains:annotations:23.0.0`](https://repo.maven.apache.org/maven2/org/jetbrains/annotations/23.0.0/annotations-23.0.0.pom) | JAR | Apache-2.0 |
| [`org.jspecify:jspecify:1.0.0`](https://repo.maven.apache.org/maven2/org/jspecify/jspecify/1.0.0/jspecify-1.0.0.pom) | JAR | Apache-2.0 |

## Reproduce the inventory

Use Temurin 17, Flutter 3.47.7, Android SDK 37 and the [pinned Gradle 9.3.1 distribution](../../android/gradle/wrapper/gradle-wrapper.properties) on `PATH`. Set `FLUTTER_ROOT` and `ANDROID_HOME` to absolute SDK paths. Run from the candidate commit. This uses a temporary archive, not local signing configuration. CI uses `flutter pub get`; enforcing the lock here also rejects package drift. There is no equivalent committed Gradle runtime lock, so compare fresh results before each release.

```sh
set -eu
work=$(mktemp -d)
git archive HEAD | tar -x -C "$work"
cd "$work"
cp pubspec.lock original.lock
"$FLUTTER_ROOT/bin/flutter" --no-version-check pub get --enforce-lockfile
cmp pubspec.lock original.lock
printf 'flutter.sdk=%s\nsdk.dir=%s\n' "$FLUTTER_ROOT" "$ANDROID_HOME" > android/local.properties
cat > audit.gradle <<'EOF'
gradle.projectsEvaluated {
  def app = gradle.rootProject.findProject(':app')
  if (app) app.tasks.register('auditRelease') {
    doLast {
      def c = app.configurations.releaseRuntimeClasspath
      c.incoming.resolutionResult.allComponents.each { println "COMPONENT ${it.id}" }
      def view = c.incoming.artifactView {
        componentFilter { it instanceof org.gradle.api.artifacts.component.ModuleComponentIdentifier }
      }
      view.artifacts.each { println "ARTIFACT ${it.id.componentIdentifier} ${it.file}" }
    }
  }
}
EOF
gradle --no-daemon -p android -I "$PWD/audit.gradle" -Psplit-per-abi=true \
  -Ptarget-platform=android-arm,android-arm64,android-x64 \
  :app:auditRelease :app:dependencies --configuration releaseRuntimeClasspath > report.log
if grep -F FAILED report.log >&2; then
  exit 1
else
  status=$?
  # Only grep status 1 means no matches; propagate read errors.
  if [ "$status" -ne 1 ]; then exit "$status"; fi
fi
grep '^COMPONENT ' report.log | sort -u
grep '^ARTIFACT ' report.log | sort -u
```

Inspect the dependency tree for introduction paths and the `ARTIFACT` files with `unzip -l` (also inspect `classes.jar` inside AARs). To recheck the published POM names, including missing declarations, run in the same temporary directory:

```sh
python3 - <<'PY'
from urllib.request import urlopen
from xml.etree import ElementTree as ET
for line in sorted(set(open('report.log'))):
    if not line.startswith('COMPONENT ') or line.startswith('COMPONENT project '):
        continue
    g, a, v = line.split()[1].split(':')
    base = 'https://repo.maven.apache.org/maven2'
    if g.startswith('androidx.'):
        base = 'https://dl.google.com/dl/android/maven2'
    elif g == 'io.flutter':
        base = 'https://storage.googleapis.com/download.flutter.io'
    url = f"{base}/{g.replace('.', '/')}/{a}/{v}/{a}-{v}.pom"
    pom = ET.parse(urlopen(url, timeout=30))
    names = pom.findall('./{*}licenses/{*}license/{*}name')
    print(line.split()[1], [n.text for n in names] or 'check parent/source', url)
PY
```

For an existing release artifact, list native files with `unzip -Z1 "$apk" 'lib/*/*.so'` and unpack Flutter notices with `unzip -p "$apk" assets/flutter_assets/NOTICES.Z | gzip -dc`. Verify notice content, not just file presence. Check separate distribution documents and any source availability instructions as well.
