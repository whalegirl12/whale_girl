import 'dart:convert';
import 'package:flutter/foundation.dart';

/// The subscription belongs to the visible document, not the kernel process.
class ThemeRuntimeSubscription {
  ThemeRuntimeSubscription(
      {required this.source,
      required this.readStatus,
      required this.emit,
      this.readSettings,
      this.emitSettings,
      this.readNavigation,
      this.emitNavigation,
      this.readStorageChange,
      this.emitStorageChange});

  final Listenable source;
  final Map<String, Object?> Function() readStatus;
  final void Function(Map<String, Object?>) emit;
  final Map<String, Object?> Function()? readSettings;
  final void Function(Map<String, Object?>)? emitSettings;
  final Map<String, Object?> Function()? readNavigation;
  final void Function(Map<String, Object?>)? emitNavigation;
  final Map<String, Object?>? Function()? readStorageChange;
  final void Function(Map<String, Object?>)? emitStorageChange;
  bool _listening = false;
  String? _last;
  String? _lastSettings;
  String? _lastNavigation;
  String? _lastStorageChange;

  void start() {
    if (_listening) return;
    _listening = true;
    _last = null;
    _lastSettings = null;
    _lastNavigation = null;
    _lastStorageChange = null;
    source.addListener(_changed);
    _changed();
  }

  void _changed() {
    if (!_listening) return;
    final response = readStatus();
    if (response['ok'] != true) {
      stop();
      return;
    }
    final result = response['result'];
    if (result is! Map<String, Object?>) return;
    _changedSettings();
    _changedNavigation();
    _changedStorage();
    final fingerprint = jsonEncode(result);
    if (fingerprint == _last) return;
    _last = fingerprint;
    emit(Map<String, Object?>.unmodifiable(result));
  }

  void _changedSettings() {
    if (!_listening || readSettings == null || emitSettings == null) return;
    final response = readSettings!();
    if (response['ok'] != true) return;
    final result = response['result'];
    if (result is! Map<String, Object?>) return;
    final fingerprint = jsonEncode(result);
    if (fingerprint == _lastSettings) return;
    _lastSettings = fingerprint;
    emitSettings!(Map<String, Object?>.unmodifiable(result));
  }

  void _changedStorage() {
    if (!_listening || readStorageChange == null || emitStorageChange == null) {
      return;
    }
    final change = readStorageChange!();
    if (change == null) return;
    final fingerprint = jsonEncode(change);
    if (fingerprint == _lastStorageChange) return;
    _lastStorageChange = fingerprint;
    emitStorageChange!(Map<String, Object?>.unmodifiable(change));
  }

  void _changedNavigation() {
    if (!_listening || readNavigation == null || emitNavigation == null) return;
    final response = readNavigation!();
    if (response['ok'] != true) return;
    final result = response['result'];
    if (result is! Map<String, Object?>) return;
    final fingerprint = jsonEncode(result);
    if (fingerprint == _lastNavigation) return;
    _lastNavigation = fingerprint;
    emitNavigation!(Map<String, Object?>.unmodifiable(result));
  }

  void stop() {
    if (!_listening) return;
    _listening = false;
    source.removeListener(_changed);
    _last = null;
    _lastSettings = null;
    _lastNavigation = null;
    _lastStorageChange = null;
  }
}
