package com.taplogin.android

import android.app.Application
import com.taplogin.android.data.AppStore

class TapLoginApplication : Application() {
    lateinit var store: AppStore
        private set

    override fun onCreate() {
        super.onCreate()
        store = AppStore(filesDir)
    }
}

object AppConfig {
    /** The domain the tag links use; set with TAPLOGIN_LINK_HOST in gradle.properties. */
    val linkHost: String get() = BuildConfig.TAPLOGIN_LINK_HOST.lowercase()
}
