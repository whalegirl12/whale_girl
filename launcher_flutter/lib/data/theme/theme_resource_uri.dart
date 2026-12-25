import 'package:path/path.dart' as p;

/// Resolve assets beside the entry document, including on foreign host paths.
Uri themeDocumentBaseUri(String entryPath, {required bool windows}) {
  final context = p.Context(style: windows ? p.Style.windows : p.Style.posix);
  return Uri.directory(context.dirname(entryPath), windows: windows);
}
