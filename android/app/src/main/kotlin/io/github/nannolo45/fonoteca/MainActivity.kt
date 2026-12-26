package io.github.nannolo45.fonoteca

import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : AudioServiceActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // The engine outlives this activity while music plays in the background,
        // so nothing here may hold on to the activity.
        SharedFolders.attach(flutterEngine.dartExecutor.binaryMessenger, applicationContext)
        Updates.attach(flutterEngine.dartExecutor.binaryMessenger, applicationContext)
    }
}
