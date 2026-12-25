import 'package:material_ui/material_ui.dart';

import '../../app/launcher_controller.dart';
import '../../app/launcher_theme.dart';
import '../../data/plugins/plugin_market_service.dart';
import '../../data/theme/launcher_theme_package.dart';
import 'built_in_appearance_editor.dart';
import 'theme_application_flow.dart';
import '../../ui/widgets/theme_package_preview.dart';
import '../../ui/widgets/theme_settings_editor.dart';
import '../../ui/widgets/launcher_widgets.dart';

/// Native theme manager for installed launcher themes.
///
/// Marketplace installation remains in PluginsPage; this page focuses on the
/// themes already present locally and the currently active appearance.
class ThemesPage extends StatefulWidget {
  const ThemesPage({
    super.key,
    required this.controller,
    this.loadInstalledThemes,
    this.restoreBuiltIn,
    this.applyInstalledTheme,
  });

  final LauncherAppController controller;
  final Future<List<InstalledPlugin>> Function()? loadInstalledThemes;
  final Future<void> Function()? restoreBuiltIn;
  final Future<void> Function(InstalledPlugin item)? applyInstalledTheme;

  @override
  State<ThemesPage> createState() => _ThemesPageState();
}

class _ThemesPageState extends State<ThemesPage> {
  List<InstalledPlugin> _themes = const [];
  bool _loading = true;
  String? _error;
  String? _busyId;
  late bool _visible;
  int _loadRevision = 0;

  LauncherAppController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    _visible = c.page == LauncherPage.themes;
    c.addListener(_pageChanged);
    _load();
  }

  @override
  void dispose() {
    c.removeListener(_pageChanged);
    super.dispose();
  }

  void _pageChanged() {
    final visible = c.page == LauncherPage.themes;
    if (visible == _visible) return;
    _visible = visible;
    // IndexedStack 保留离开的管理页，回来时重新读取插件市场刚安装的包。
    if (visible) _load();
  }

  Future<void> _load() async {
    final revision = ++_loadRevision;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final installed = await (widget.loadInstalledThemes?.call() ??
          c.pluginMarket.listInstalled());
      if (!mounted || revision != _loadRevision) return;
      final themes = installed.where((item) => item.manifest.isTheme).toList();
      themes.sort((a, b) {
        String name(InstalledPlugin item) {
          try {
            return LauncherThemePackage.parse(item.bundle.entryBytes,
                    allowExecutable: true)
                .name
                .toLowerCase();
          } catch (_) {
            return item.manifest.name.toLowerCase();
          }
        }

        final byName = name(a).compareTo(name(b));
        return byName != 0 ? byName : a.id.compareTo(b.id);
      });
      setState(() {
        _themes = themes;
      });
    } catch (error) {
      if (mounted && revision == _loadRevision) {
        setState(() => _error = '读取已安装主题失败：$error');
      }
    } finally {
      if (mounted && revision == _loadRevision) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _apply(InstalledPlugin item) async {
    setState(() => _busyId = item.id);
    try {
      final apply = widget.applyInstalledTheme;
      if (apply == null) {
        await applyInstalledThemeFromUi(
          context: context,
          controller: c,
          item: item,
        );
      } else {
        await apply(item);
      }
    } catch (error) {
      if (mounted) {
        await showAppDialog(context,
            title: '无法应用主题', body: '$error', confirm: '知道了');
      }
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Future<void> _restoreBuiltIn() async {
    setState(() => _busyId = '__builtin__');
    try {
      final restore = widget.restoreBuiltIn;
      if (restore == null) {
        await restoreBuiltInThemeFromUi(context: context, controller: c);
      } else {
        await restore();
      }
    } catch (error) {
      if (mounted) {
        await showAppDialog(context,
            title: '无法恢复内置外观', body: '$error', confirm: '知道了');
      }
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = LauncherTheme.of(context).colors;
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        final selectedId = c.activeThemePluginId;
        return ListView(
          padding: const EdgeInsets.all(24),
          children: [
            Row(children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('外观与主题',
                        style: TextStyle(
                            color: colors.text,
                            fontSize: 24,
                            fontWeight: FontWeight.w700)),
                    const SizedBox(height: 6),
                    Text('一次使用一套外观。恢复内置后会保留原来的背景和配色。',
                        style: TextStyle(color: colors.text2)),
                  ],
                ),
              ),
              IconButton(
                  tooltip: '刷新已安装主题',
                  onPressed: _loading ? null : _load,
                  icon: const Icon(Icons.refresh_rounded)),
            ]),
            const SizedBox(height: 18),
            Card(
              child: ListTile(
                leading: const Icon(Icons.palette_outlined),
                title: const Text('鲸鲸内置外观'),
                subtitle: Text(selectedId.isEmpty ? '当前使用中' : '恢复之前的背景和配色'),
                trailing: selectedId.isEmpty
                    ? const Chip(label: Text('正在使用'))
                    : OutlinedButton(
                        onPressed: _busyId == null ? _restoreBuiltIn : null,
                        child: const Text('恢复内置')),
              ),
            ),
            if (selectedId.isEmpty)
              ExpansionTile(
                title: const Text('自定义内置外观'),
                children: [BuiltInAppearanceEditor(controller: c)],
              ),
            const SizedBox(height: 10),
            if (_loading && _themes.isNotEmpty) const LinearProgressIndicator(),
            if (_loading && _themes.isEmpty)
              const Center(child: CircularProgressIndicator())
            else if (_error != null)
              Card(
                child: ListTile(
                  leading: const Icon(Icons.error_outline),
                  title: Text(_error!),
                  trailing:
                      TextButton(onPressed: _load, child: const Text('重试')),
                ),
              )
            else if (_themes.isEmpty)
              const Card(
                child: Padding(
                  padding: EdgeInsets.all(20),
                  child: Text('还没有安装主题。可以在「插件市场 → 启动器主题」中浏览和安装。'),
                ),
              )
            else
              for (final item in _themes) _themeCard(item, selectedId),
          ],
        );
      },
    );
  }

  Widget _themeCard(InstalledPlugin item, String activeId) {
    final colors = LauncherTheme.of(context).colors;
    try {
      final theme = LauncherThemePackage.parse(item.bundle.entryBytes,
          allowExecutable: true);
      final description = theme.metadata['description'];
      final active = item.id == activeId;
      return Card(
        key: ValueKey<String>(item.id),
        margin: const EdgeInsets.only(bottom: 12),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(theme.name,
                          style: TextStyle(
                              color: colors.text,
                              fontSize: 17,
                              fontWeight: FontWeight.w700)),
                      const SizedBox(height: 3),
                      Text('${theme.id} · v${theme.version}',
                          style: TextStyle(color: colors.muted)),
                    ],
                  ),
                ),
                if (active)
                  const Chip(label: Text('正在使用'))
                else
                  FilledButton.tonal(
                    onPressed: _busyId == null ? () => _apply(item) : null,
                    child: Text(_busyId == item.id ? '正在切换…' : '应用主题'),
                  ),
              ]),
              if (description is String && description.isNotEmpty) ...[
                const SizedBox(height: 10),
                Text(description, style: TextStyle(color: colors.text2)),
              ],
              const SizedBox(height: 12),
              ThemePackagePreview(
                theme: theme,
                previewBytes: themePreviewBytes(theme, item.bundle.files),
              ),
              // A package update can change a setting's type or range. Reload
              // that editor while preserving drafts on unchanged packages.
              ThemeSettingsEditor(
                key: ValueKey<String>('${theme.id}:${item.bundle.entrySha256}'),
                controller: c,
                theme: theme,
              ),
            ],
          ),
        ),
      );
    } catch (error) {
      return Card(
        key: ValueKey<String>(item.id),
        margin: const EdgeInsets.only(bottom: 12),
        child: ListTile(
          leading: const Icon(Icons.warning_amber_rounded),
          title: Text(item.manifest.name),
          subtitle: Text('主题包无法读取：$error'),
        ),
      );
    }
  }
}
