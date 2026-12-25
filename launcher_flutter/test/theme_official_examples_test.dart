import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:whale_launcher/data/theme/theme_web_document.dart';
import 'package:whale_launcher/data/plugins/plugin_market_service.dart';
import 'package:whale_launcher/data/theme/launcher_executable_theme.dart';
import 'package:whale_launcher/data/theme/launcher_theme_package.dart';

void main() {
  for (final name in [
    'html-full-theme',
    'html-light-theme',
    'html-minimal-theme',
    'html-partial-theme',
    'color-theme'
  ]) {
    test('$name developer ZIP installs and reopens without changing assets',
        () async {
      final directory =
          await Directory.systemTemp.createTemp('theme-official-');
      final service = PluginMarketService(rootDirectory: directory.path);
      PluginMarketService? reopened;
      try {
        final source = Directory('examples/$name').absolute;
        final output = File('${directory.path}/theme.zip');
        final command = await Process.run('node', [
          '../scripts/theme-dev.js',
          'pack',
          source.path,
          output.path,
        ]);
        expect(command.exitCode, 0,
            reason: '${command.stdout}\n${command.stderr}');
        final bundle = service.validatePackage(await output.readAsBytes());
        final manifest =
            jsonDecode(await File('${source.path}/plugin.json').readAsString())
                as Map;
        expect(bundle.manifest.id, manifest['id']);
        expect(bundle.manifest.isExecutableTheme, isTrue);
        await service.install(bundle);
        reopened = PluginMarketService(rootDirectory: directory.path);
        final installed = (await reopened.listInstalled()).single;
        expect(installed.id, bundle.manifest.id);
        for (final entry in bundle.files.entries) {
          expect(
            await File('${installed.installDirectory}/${entry.key}')
                .readAsBytes(),
            entry.value,
            reason: '${entry.key} survives installation and reopen',
          );
        }
        if (name != 'color-theme') {
          final executable = LauncherExecutableTheme.parse(
            package: LauncherThemePackage.parse(installed.bundle.entryBytes,
                allowExecutable: true),
            installDirectory: installed.installDirectory,
            archiveFiles: {
              'plugin.json',
              installed.manifest.entry,
              ...installed.bundle.files.keys,
            },
            checkFiles: true,
          );
          if (name == 'html-full-theme' || name == 'html-light-theme') {
            expect(executable.topBar['brand'].label,
                name == 'html-full-theme' ? '潮汐工作台' : '极简白');
            expect(executable.topBar['power'].radius, 16);
          }
          if (name == 'html-partial-theme') {
            expect(executable.surfaceFor('status')?.entry, 'ui/status.html');
            expect(
                executable.surfaceFor('settings')?.entry, 'ui/settings.html');
            expect(executable.surfaceFor('persona'), isNull);
          } else {
            expect(executable.fullSurface?.entry, 'ui/index.html');
            expect(executable.fullSurface?.script, 'ui/app.js');
            final document = ThemeWebDocument(executable,
                executable.fullSurface!.entry, '<html>secured</html>');
            final url = WebUri(document.url.toString());
            expect(utf8.decode((await document.respond(url)).data!),
                '<html>secured</html>');
            final css = await document.respond(url.resolve('style.css?v=1'));
            expect(css.contentType, startsWith('text/css'));
            expect(css.data, bundle.files['ui/style.css']);
            for (final path in [
              '../plugin.json',
              'app.js',
              'https://outside.invalid/ui/style.css'
            ]) {
              expect(
                  (await document.respond(url.resolve(path))).statusCode, 403);
            }
          }
        }
        await reopened.uninstall(installed.id);
        expect(await reopened.listInstalled(), isEmpty);
      } finally {
        reopened?.close();
        service.close();
        await directory.delete(recursive: true);
      }
    });
  }
}
