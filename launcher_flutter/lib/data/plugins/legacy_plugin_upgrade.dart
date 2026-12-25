part of 'plugin_market_service.dart';

class LegacyInstalledPlugin {
  const LegacyInstalledPlugin._(this.id, this._root,
      {this.author = '',
      this.version = '',
      String hash = '',
      this.recoveryPending = false})
      : _hash = hash;

  final String id, author, version;
  final String _root, _hash;
  final bool recoveryPending;

  bool get recognized => _hash.isNotEmpty;
}

class LegacyPluginUpgrade {
  LegacyPluginUpgrade._(this.source, this._bundle, this._settings,
      this._settingsHash, List<String> manual, this.unreadableSettings)
      : importedFields = List.unmodifiable(_settings.keys),
        manualFields = List.unmodifiable(manual);

  final LegacyInstalledPlugin source;
  final PluginPackageBundle _bundle;
  final Map<String, dynamic> _settings;
  final String _settingsHash;
  final List<String> importedFields, manualFields;
  final bool unreadableSettings;
  PluginManifest get manifest => _bundle.manifest;
}

final _legacyId = RegExp(r'^[a-z][a-z0-9-]{0,47}$');
final _legacyVersion = RegExp(r'^\d{1,9}(\.\d{1,9}){2,3}$');
final _deviceName = RegExp(r'^(con|prn|aux|nul|com[1-9]|lpt[1-9])$');
final _secretField = RegExp(
    r'password|passwd|secret|token|credential|api.?key|private.?key|cookie|authorization|(^|[_-])key($|[_-])',
    caseSensitive: false);

bool _validLegacyId(String id) =>
    _legacyId.hasMatch(id) && !_deviceName.hasMatch(id);

bool _matchesHost(PluginManifest manifest, String version, int epoch) =>
    manifest.hostCompatibilityError(version, appEpoch: epoch) == null;

String _legacyDigest(List<int> bytes) => sha256.convert(bytes).toString();
FileSystemEntityType _diskType(String path) =>
    FileSystemEntity.typeSync(path, followLinks: false);
const _absent = FileSystemEntityType.notFound;

void _ordinaryDirectory(Directory dir, {bool create = false}) {
  final type = _diskType(dir.path);
  if (type == _absent && create) {
    dir.createSync();
  } else if (type != _absent && type != FileSystemEntityType.directory) {
    throw const PluginMarketException('插件目录必须是普通目录。');
  }
}

Uint8List? _readLegacyFile(File file, int max) {
  final type = _diskType(file.path);
  if (type == _absent) return null;
  if (type != FileSystemEntityType.file || file.lengthSync() > max) {
    throw const PluginMarketException('旧插件文件超过大小限制或不是普通文件。');
  }
  final bytes = file.readAsBytesSync();
  if (bytes.length > max) {
    throw const PluginMarketException('旧插件文件超过大小限制。');
  }
  return bytes;
}

Map<String, dynamic> _legacyJson(List<int> bytes) {
  final value = jsonDecode(utf8.decode(bytes));
  if (value is! Map<String, dynamic>) throw const FormatException();
  return value;
}

LegacyInstalledPlugin? _inspectLegacyZip(String root, String id) {
  final file = File(p.join(root, '$id.zip'));
  if (_diskType(file.path) == _absent) return null;
  final unknown = LegacyInstalledPlugin._(id, root);
  try {
    final bytes = _readLegacyFile(file, pluginPackageLimit)!;
    final zip = ZipDecoder().decodeBytes(bytes);
    final manifests = zip.where((item) => item.name == 'plugin.json');
    if (manifests.length != 1) return unknown;
    final manifest = manifests.single;
    if (!manifest.isFile ||
        manifest.isSymbolicLink ||
        manifest.size > pluginManifestLimit) {
      return unknown;
    }
    final metadata = _legacyJson(manifest.content);
    if (metadata['format'] == 'whale-plugin/1') return null;
    if (metadata.containsKey('format') || metadata.containsKey('Format')) {
      return unknown;
    }
    final lower = <String, dynamic>{};
    for (final entry in metadata.entries) {
      final key = entry.key.toLowerCase();
      if (lower.containsKey(key)) return unknown;
      lower[key] = entry.value;
    }
    if (lower['kind'] == 'persona') return null;
    final api = lower['api'];
    final author = _textValue(lower['author']);
    final version = _textValue(lower['version']);
    if (lower['id'] != id ||
        api is! int ||
        api < 1 ||
        api > 4 ||
        author.isEmpty ||
        author.length > 96 ||
        author.runes.any((code) => code < 32 || code == 127) ||
        !_legacyVersion.hasMatch(version)) {
      return unknown;
    }
    return LegacyInstalledPlugin._(id, root,
        author: author, version: version, hash: _legacyDigest(bytes));
  } catch (_) {
    return unknown;
  }
}

String _migrationSettingsHash(Map<String, Uint8List> files) =>
    _legacyDigest(utf8.encode(jsonEncode(
        files.map((key, bytes) => MapEntry(key, _legacyDigest(bytes))))));

bool _settingsFieldCanMove(
    String key, Map<String, dynamic> schema, Object? value) {
  if (schema['format'] == 'secret' || _secretField.hasMatch(key)) {
    return false;
  }
  if (value is Map<String, dynamic>) {
    final properties = schema['properties'];
    return properties is Map &&
        value.entries.every((entry) {
          final child = properties[entry.key];
          return child is Map<String, dynamic> &&
              _settingsFieldCanMove(entry.key, child, entry.value);
        });
  }
  if (value is List) {
    final items = schema['items'];
    return items is Map<String, dynamic> &&
        value.every((item) => _settingsFieldCanMove(key, items, item));
  }
  return true;
}

extension LegacyPluginMigration on PluginMarketService {
  Set<String> get _migrationRoots => {pluginsRoot, preferredPluginsRoot};

  Future<List<LegacyInstalledPlugin>> _listLegacyInstalled() async {
    await _ensurePluginsRoot();
    _recoverLegacyUpgrades();
    final result = <LegacyInstalledPlugin>[];
    for (final root in _migrationRoots) {
      if (_diskType(root) != FileSystemEntityType.directory) continue;
      final local = <String, LegacyInstalledPlugin>{};
      for (final entity in Directory(root).listSync(followLinks: false)) {
        final id = p.basenameWithoutExtension(entity.path);
        if (p.extension(entity.path) != '.zip' || !_validLegacyId(id)) continue;
        final old = _inspectLegacyZip(root, id);
        if (old != null) local[id] = old;
      }
      try {
        final backups = _migrationBackupRoot(root);
        if (backups.existsSync()) {
          for (final pending in backups.listSync(followLinks: false)) {
            final name = p.basename(pending.path);
            if (!name.startsWith('pending-')) continue;
            final id = name.substring('pending-'.length);
            if (_validLegacyId(id)) {
              local[id] =
                  LegacyInstalledPlugin._(id, root, recoveryPending: true);
            }
          }
        }
      } on Exception {
        // The installed archive remains visible when the backup directory is unavailable.
      }
      result.addAll(local.values);
    }
    return result..sort((a, b) => a.id.compareTo(b.id));
  }

  PluginCatalogEntry? legacyUpgradeCandidate(LegacyInstalledPlugin old,
      Iterable<PluginCatalogEntry> catalog, String hostVersion) {
    if (!old.recognized || old.recoveryPending) return null;
    var epoch = 1;
    try {
      final metadata = _readLegacyFile(
          File(p.join(rootDirectory, 'package.json')), pluginManifestLimit);
      if (metadata != null) {
        final value = _legacyJson(metadata)['updateEpoch'];
        if (value is int) epoch = value;
      }
    } on Exception {
      return null;
    }
    final matches = catalog
        .where((entry) =>
            entry.id == old.id &&
            entry.author.toLowerCase() == old.author.toLowerCase() &&
            !entry.manifest.isTheme &&
            _matchesHost(entry.manifest, hostVersion, epoch))
        .toList()
      ..sort((a, b) => _compareNumericVersions(b.version, a.version));
    return matches.firstOrNull;
  }

  Future<LegacyPluginUpgrade> previewLegacyUpgrade(LegacyInstalledPlugin old,
      PluginCatalogEntry entry, String hostVersion) async {
    await _ensurePluginsRoot();
    if (legacyUpgradeCandidate(old, [entry], hostVersion) == null) {
      throw const PluginMarketException('没有同作者、适用当前鲸鲸的新协议包。');
    }
    final bundle = await downloadPackage(entry, hostVersion: hostVersion);
    if (!PluginMarketService._sameListing(entry.manifest, bundle.manifest) ||
        entry.manifestSha256 != bundle.manifestSha256) {
      throw const PluginMarketException('插件包清单与市场目录不一致。');
    }
    _verifyMigrationSource(old);
    final files = _readOldSettings(old);
    final settings = <String, dynamic>{};
    final manual = <String>[];
    var unreadable = false;
    if (files.isNotEmpty) {
      try {
        final original = _legacyJson(files.values.first);
        final schema = bundle.manifest.settingsSchema;
        final properties = schema?['properties'];
        for (final field in original.entries) {
          final spec = properties is Map ? properties[field.key] : null;
          if (spec is Map<String, dynamic> &&
              _settingsFieldCanMove(field.key, spec, field.value)) {
            try {
              validatePluginSettings(spec, field.value);
              settings[field.key] = field.value;
              continue;
            } on FormatException {
              // The original is still included in the backup.
            }
          }
          manual.add(field.key);
        }
        if (settings.isNotEmpty && schema != null) {
          try {
            validatePluginSettings(schema, settings);
          } on FormatException {
            manual.addAll(settings.keys);
            settings.clear();
          }
        }
      } on FormatException {
        unreadable = true;
      }
    }
    return LegacyPluginUpgrade._(old, bundle, settings,
        _migrationSettingsHash(files), manual, unreadable);
  }

  Future<InstalledPlugin> applyLegacyUpgrade(
      LegacyPluginUpgrade preview) async {
    await _ensurePluginsRoot();
    final old = preview.source;
    if ((await listInstalled()).length >= pluginMaxInstalled) {
      throw const PluginMarketException('最多只能安装 16 个新版插件。');
    }
    final backup = _migrationBackupRoot(old._root, create: true);
    _withMigrationLock(backup, () {
      final pending = Directory(p.join(backup.path, 'pending-${old.id}'));
      _recoverMigration(pending, old._root, old.id);
      _verifyMigrationSource(old);
      final settings = _readOldSettings(old);
      if (_migrationSettingsHash(settings) != preview._settingsHash) {
        throw const PluginMarketException('旧设置已变化，请重新预览。');
      }
      final zip = File(p.join(old._root, '${old.id}.zip'));
      final original = _readLegacyFile(zip, pluginPackageLimit)!;
      if (_legacyDigest(original) != old._hash) {
        throw const PluginMarketException('旧插件已变化，请重新预览。');
      }
      final live = Directory(p.join(old._root, old.id));
      final prepared = backup.createTempSync('upgrade-${old.id}-');
      final stage = Directory(p.join(prepared.path, 'new-install'));
      final bundle = preview._bundle;
      final snapshots = <String, Uint8List>{
        '${old.id}.zip': original,
        ...settings
      };
      final archive = Archive();
      for (final item in snapshots.entries) {
        archive.addFile(ArchiveFile.bytes(item.key, item.value));
      }
      final saved = File(p.join(prepared.path, 'backup.zip'));
      saved.writeAsBytesSync(ZipEncoder().encode(archive), flush: true);
      final verified =
          ZipDecoder().decodeBytes(saved.readAsBytesSync(), verify: true);
      if (verified.length != snapshots.length ||
          verified.any((entry) =>
              !snapshots.containsKey(entry.name) ||
              _legacyDigest(entry.content) !=
                  _legacyDigest(snapshots[entry.name]!))) {
        throw const PluginMarketException('旧插件备份校验失败。');
      }
      final stagedFiles = <String, List<int>>{
        'plugin.json': bundle.manifestBytes,
        bundle.manifest.entry: bundle.entryBytes,
        ...bundle.files,
        if (preview._settings.isNotEmpty)
          'settings.json': utf8.encode(jsonEncode(preview._settings)),
      };
      for (final item in stagedFiles.entries) {
        final file = File(p.join(stage.path, item.key));
        file.parent.createSync(recursive: true);
        file.writeAsBytesSync(item.value, flush: true);
      }
      Directory(p.join(stage.path, 'data')).createSync();
      File(p.join(prepared.path, 'new.zip'))
          .writeAsBytesSync(bundle.archiveBytes, flush: true);
      File(p.join(prepared.path, 'receipt.json')).writeAsStringSync(
          jsonEncode({
            'original': old._hash,
            'package': bundle.packageSha256,
            'manifest': bundle.manifestSha256,
            'folder': _diskType(live.path) == FileSystemEntityType.directory,
            'backup': p.basename(prepared.path),
          }),
          flush: true);
      prepared.renameSync(pending.path);
      try {
        // Publish the package last. Until then the new directory has no grant.
        zip.renameSync(p.join(pending.path, 'old.zip'));
        if (_diskType(live.path) == FileSystemEntityType.directory) {
          live.renameSync(p.join(pending.path, 'old-install'));
        }
        Directory(p.join(pending.path, 'new-install')).renameSync(live.path);
        File(p.join(pending.path, 'new.zip')).renameSync(zip.path);
      } catch (_) {
        try {
          _recoverMigration(pending, old._root, old.id);
        } catch (_) {
          throw const PluginMarketException('升级未完成。请刷新重试恢复，勿移动备份文件。');
        }
        throw const PluginMarketException('升级写入失败，旧插件已保留。');
      }
      // If archiving fails after publication, the receipt is retried on refresh.
      try {
        _recoverMigration(pending, old._root, old.id);
      } on Exception {
        // A committed installation is already usable.
      }
    });
    final bundle = preview._bundle;
    return InstalledPlugin(
      manifest: bundle.manifest,
      bundle: bundle,
      enabled: false,
      installDirectory: p.join(old._root, old.id),
    );
  }

  void _checkLegacyReplacement(String id) {
    for (final root in _migrationRoots) {
      if (_diskType(root) != FileSystemEntityType.directory) continue;
      if (_inspectLegacyZip(root, id) != null ||
          _diskType(p.join(root, '$id.zip')) == FileSystemEntityType.link ||
          _diskType(p.join(p.dirname(root), 'backups', 'plugin-pre-protocol',
                  'pending-$id')) !=
              _absent) {
        throw const PluginMarketException('此 ID 有旧版或未知插件，请在「已安装」查看。');
      }
    }
  }

  void _verifyMigrationSource(LegacyInstalledPlugin old) {
    if (!_migrationRoots.contains(old._root) ||
        !old.recognized ||
        _diskType(old._root) != FileSystemEntityType.directory ||
        _inspectLegacyZip(old._root, old.id)?._hash != old._hash ||
        _migrationRoots.any((root) =>
            root != old._root &&
            (_diskType(p.join(root, '${old.id}.zip')) != _absent ||
                _diskType(p.join(root, old.id)) != _absent))) {
      throw const PluginMarketException('安装位置冲突或旧插件已变化，请刷新后重试。');
    }
  }

  Map<String, Uint8List> _readOldSettings(LegacyInstalledPlugin old) {
    final folder = Directory(p.join(old._root, old.id));
    _ordinaryDirectory(folder);
    final files = <String, Uint8List>{};
    for (final name in [
      '${old.id}/settings.json',
      '${old.id}.flow-settings.json'
    ]) {
      final bytes =
          _readLegacyFile(File(p.join(old._root, name)), pluginSettingsLimit);
      if (bytes != null) files[name] = bytes;
    }
    return files;
  }

  Directory _migrationBackupRoot(String root, {bool create = false}) {
    final data = Directory(p.dirname(root));
    _ordinaryDirectory(data);
    final backups = Directory(p.join(data.path, 'backups'));
    _ordinaryDirectory(backups, create: create);
    final target = Directory(p.join(backups.path, 'plugin-pre-protocol'));
    _ordinaryDirectory(target, create: create);
    return target;
  }

  void _recoverLegacyUpgrades() {
    for (final root in _migrationRoots) {
      if (_diskType(root) != FileSystemEntityType.directory) continue;
      try {
        final backup = _migrationBackupRoot(root);
        if (_diskType(backup.path) == _absent) continue;
        final pending = backup.listSync(followLinks: false).where((entry) =>
            entry is Directory &&
            p.basename(entry.path).startsWith('pending-'));
        if (pending.isEmpty) continue;
        _withMigrationLock(backup, () {
          for (final entry in pending) {
            final id = p.basename(entry.path).substring('pending-'.length);
            if (!_validLegacyId(id)) continue;
            try {
              _recoverMigration(entry as Directory, root, id);
            } on Exception {
              // One unresolved upgrade must not block recovery of other plugin IDs.
            }
          }
        });
      } on FileSystemException {
        // A locked or unavailable backup stays on disk for the next refresh.
      } on PluginMarketException {
        // Ambiguous disk state must stay untouched; it blocks another install.
      } on FormatException {
        // Invalid recovery metadata must never move live files.
      }
    }
  }
}

void _withMigrationLock(Directory backup, void Function() run) {
  final file = File(p.join(backup.path, '.upgrade.lock'));
  if (!{_absent, FileSystemEntityType.file}.contains(_diskType(file.path))) {
    throw const PluginMarketException('插件升级锁必须是普通文件。');
  }
  final handle = file.openSync(mode: FileMode.append);
  try {
    handle.lockSync(FileLock.exclusive);
    run();
  } finally {
    handle.closeSync();
  }
}

void _recoverMigration(Directory pending, String root, String id) {
  if (_diskType(pending.path) == _absent) return;
  _ordinaryDirectory(pending);
  final savedReceipt =
      _readLegacyFile(File(p.join(pending.path, 'receipt.json')), 4096);
  if (savedReceipt == null) throw const FormatException('Missing receipt');
  final receipt = _legacyJson(savedReceipt);
  final backup = _textValue(receipt['backup']);
  final original = _textValue(receipt['original']);
  final package = _textValue(receipt['package']);
  final manifest = _textValue(receipt['manifest']);
  if (!backup.startsWith('upgrade-$id-') ||
      !RegExp(r'^[a-zA-Z0-9]+$')
          .hasMatch(backup.substring('upgrade-$id-'.length)) ||
      [original, package, manifest].any((value) => !_isSha256Hex(value)) ||
      receipt['folder'] is! bool) {
    throw const PluginMarketException('插件恢复记录无效，文件已保留。');
  }
  final destination = p.join(pending.parent.path, backup);
  final zip = File(p.join(root, '$id.zip'));
  final oldZip = File(p.join(pending.path, 'old.zip'));
  final newZip = File(p.join(pending.path, 'new.zip'));
  final live = Directory(p.join(root, id));
  final oldDir = Directory(p.join(pending.path, 'old-install'));
  final newDir = Directory(p.join(pending.path, 'new-install'));
  _ordinaryDirectory(live);
  _ordinaryDirectory(oldDir);
  _ordinaryDirectory(newDir);
  final liveZip = _readLegacyFile(zip, pluginPackageLimit);
  final liveHash = liveZip == null ? '' : _legacyDigest(liveZip);
  final savedZip = _readLegacyFile(oldZip, pluginPackageLimit);
  Never ambiguous() => throw const PluginMarketException('插件安装状态已变化，恢复文件已保留。');
  if (_diskType(destination) != _absent) ambiguous();
  if (savedZip != null) {
    if (_legacyDigest(savedZip) != original) ambiguous();
    if (_diskType(newZip.path) == _absent && liveHash == package) {
      pending.renameSync(destination);
      return;
    }
    if (liveZip != null ||
        _diskType(newZip.path) != FileSystemEntityType.file) {
      ambiguous();
    }
    if (_diskType(newDir.path) == _absent) {
      final liveManifest = _readLegacyFile(
          File(p.join(live.path, 'plugin.json')), pluginManifestLimit);
      if (liveManifest == null || _legacyDigest(liveManifest) != manifest) {
        ambiguous();
      }
      live.renameSync(newDir.path);
    }
    if (_diskType(oldDir.path) == FileSystemEntityType.directory) {
      if (_diskType(live.path) != _absent) ambiguous();
      oldDir.renameSync(live.path);
    }
    if ((_diskType(live.path) == FileSystemEntityType.directory) !=
        receipt['folder']) {
      ambiguous();
    }
    oldZip.renameSync(zip.path);
  } else if (liveHash != original) {
    ambiguous();
  }
  pending.renameSync(destination);
}
