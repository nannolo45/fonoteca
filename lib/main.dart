import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path_provider/path_provider.dart';

import 'library/store.dart';
import 'player/media_controls.dart';
import 'ui/app.dart';
import 'ui/common.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  LicenseRegistry.addLicense(() async* {
    yield LicenseEntryWithLineBreaks(const ['Hanken Grotesk'], await rootBundle.loadString('assets/fonts/OFL.txt'));
  });
  final custom = Platform.environment['FONOTECA_DATA'];
  store = Store(custom ?? (await getApplicationSupportDirectory()).path);
  runApp(const FonotecaApp());
  unawaited(store.start());
  unawaited(connectMediaControls(store.player, (t) => store.artPath(t.cover)));
}
