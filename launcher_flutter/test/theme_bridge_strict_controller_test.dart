import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';

class UnsupportedBridgePlatform extends LauncherPlatform {
  UnsupportedBridgePlatform(super.rootDirectory);
  @override
  bool get bridgeSupported => false;
}

void main() {
  test('SDK strict restart propagates unsupported and busy failures', () async {
    final host = LauncherAppController(
        platform: UnsupportedBridgePlatform(Directory.systemTemp.path));
    addTearDown(host.dispose);
    await host.restartBridge();
    expect(host.statusText, contains('失败'));
    await expectLater(host.restartBridge(strict: true), throwsStateError);
    expect(host.isBusy, false);
    host.starting = true;
    await host.restartBridge();
    await expectLater(host.restartBridge(strict: true), throwsStateError);
    host.starting = false;
  });
}
