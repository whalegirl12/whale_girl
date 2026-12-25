'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const root = path.join(__dirname, '..');
const workflow = fs.readFileSync(path.join(root, '.github/workflows/linux.yml'), 'utf8');
const build = workflow.slice(workflow.indexOf('- name: Build Linux archives'), workflow.indexOf('- name: Verify Linux packages'));
for (const dependency of ['libepoxy-dev', 'libsecret-1-dev', 'libwayland-dev']) {
  assert.ok(build.includes(dependency), `Linux WebView build requires ${dependency}`);
}
for (const dependency of ['libwpewebkit-1.0-dev', 'libwpe-1.0-dev', 'libwpebackend-fdo-1.0-dev']) {
  assert.ok(!workflow.includes(dependency), `Ubuntu 24.04 does not provide ${dependency}`);
}
for (const [file, marker] of [
  ['linux/flutter/generated_plugin_registrant.cc', 'flutter_inappwebview_linux_plugin_register_with_registrar'],
  ['macos/Flutter/GeneratedPluginRegistrant.swift', 'InAppWebViewFlutterPlugin.register'],
  ['windows/flutter/generated_plugin_registrant.cc', 'FlutterInappwebviewWindowsPluginCApiRegisterWithRegistrar'],
]) {
  assert.ok(fs.readFileSync(path.join(root, 'launcher_flutter', file), 'utf8').includes(marker));
}
console.log('Theme desktop registration and Linux dependency checks passed');
