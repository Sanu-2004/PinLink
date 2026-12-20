package dev.pinlink.phaseonecheck

import android.content.Context
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    override fun provideFlutterEngine(context: Context): FlutterEngine =
        PinLinkRuntime.engine(context)

    override fun shouldDestroyEngineWithHost() = false
}
