package dev.swiftmultiplatform.http

import android.content.ContentProvider
import android.content.ContentValues
import android.net.Uri

/** Lets Swift find [HttpEngine], once, before any activity. Android makes providers first; this one holds no data. */
class HttpStart : ContentProvider() {
    override fun onCreate(): Boolean {
        try {
            System.loadLibrary("ComposeApp")
            HttpEngine.start()
            SocketEngine.start()
        } catch (_: UnsatisfiedLinkError) {
            // This app's Swift code doesn't link SwiftMultiplatformHttp.
        }
        return true
    }
    override fun query(uri: Uri, projection: Array<out String>?, selection: String?, selectionArgs: Array<out String>?, sortOrder: String?) = null
    override fun getType(uri: Uri): String? = null
    override fun insert(uri: Uri, values: ContentValues?): Uri? = null
    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?) = 0
    override fun update(uri: Uri, values: ContentValues?, selection: String?, selectionArgs: Array<out String>?) = 0
}
