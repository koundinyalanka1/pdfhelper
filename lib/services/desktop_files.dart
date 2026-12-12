import 'dart:io';

import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../models/doc_kind.dart';
import '../utils/file_naming.dart';
import '../utils/format_utils.dart';
import 'recent_files_service.dart';

/// Enabled by the desktop entry point. Mobile and embedded editors keep their
/// existing storage and publication policies.
class DesktopFiles {
  DesktopFiles({FileSelectorPlatform? selector})
    : _selector = selector ?? FileSelectorPlatform.instance;

  final FileSelectorPlatform _selector;
  static DesktopFiles? active;
  static bool get supported =>
      Platform.isLinux || Platform.isWindows || Platform.isMacOS;

  static const channel = MethodChannel('com.yourmateapps.pdfhelper/desktop');

  // File managers may deliver a local path or a file URI. Never interpret a
  // network URL as a file. A Windows drive letter is not a URI scheme.
  static String? localPath(String argument) {
    if (argument.isEmpty ||
        argument.startsWith('-') ||
        argument.startsWith(r'\\') ||
        argument.startsWith('//') ||
        argument.contains('\u0000')) {
      return null;
    }
    if (RegExp(r'^[a-zA-Z]:[\\/]').hasMatch(argument)) return argument;
    if (!RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*:').hasMatch(argument)) {
      return File(argument).absolute.path;
    }
    final uri = Uri.tryParse(argument);
    if (uri == null ||
        !uri.isScheme('file') ||
        uri.authority.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        !uri.hasAbsolutePath) {
      return null;
    }
    try {
      final path = uri.toFilePath();
      return path.contains('\u0000') ||
              path.startsWith('//') ||
              path.startsWith(r'\\')
          ? null
          : path;
    } on UnsupportedError {
      return null;
    } on FormatException {
      return null;
    }
  }

  Future<String?> folder() =>
      _selector.getDirectoryPathWithOptions(const FileDialogOptions());

  Future<String?> open({List<String>? extensions}) async =>
      (await _selector.openFile(
        acceptedTypeGroups: extensions == null
            ? null
            : [XTypeGroup(label: 'Documents', extensions: extensions)],
      ))?.path;

  Future<List<String>> openMany({List<String>? extensions}) async {
    final files = await _selector.openFiles(
      acceptedTypeGroups: extensions == null
          ? null
          : [XTypeGroup(label: 'Documents', extensions: extensions)],
    );
    return [for (final file in files) file.path];
  }

  // Intermediate tool output belongs to the app, never to the desktop
  // user's Documents folder. Mobile keeps its durable working directory.
  static Future<Directory> workingDirectory() async {
    if (active == null) return getApplicationDocumentsDirectory();
    final cache = await getApplicationCacheDirectory();
    return Directory('${cache.path}/PdfTools').create(recursive: true);
  }

  /// Split jobs use one folder chooser, even for hundreds of pages.
  Future<List<String>> exportPdfs(List<String> files) async {
    if (files.isEmpty) return [];
    if (files.length == 1) {
      final saved = await export(
        files.single,
        documentDisplayName(files.single),
      );
      return saved == null ? [] : [saved];
    }
    final directory = await folder();
    if (directory == null) return [];
    final saved = <String>[];
    for (final source in files) {
      final path = await uniqueFilePath(directory, documentDisplayName(source));
      await copyNew(source, path);
      saved.add(path);
    }
    await RecentFilesService.markOpened(saved.first);
    return saved;
  }

  // The Rust engines verify a temporary sibling before renaming it. A
  // macOS save panel can grant access to just one file. Ask explicitly
  // for its containing folder only when creating a sibling is denied.
  static Future<bool> allowAtomicSave(String path) async {
    if (!Platform.isMacOS) return true;
    final parent = File(path).parent;
    try {
      final probe = await parent.createTemp('.dochelper-');
      await probe.delete();
      return true;
    } on FileSystemException {
      return await channel.invokeMethod<bool>('allowFolder', parent.path) ==
          true;
    }
  }

  /// A new document, conversion or explicit copy must never replace an
  /// existing file, including a symlink, even if the user reused its name.
  Future<String?> newPath(String suggestedName) async {
    final ext = DocKind.extensionOf(suggestedName);
    final destination = await _selector.getSaveLocation(
      options: SaveDialogOptions(suggestedName: suggestedName),
      acceptedTypeGroups: ext.isEmpty
          ? null
          : [
              XTypeGroup(label: ext.toUpperCase(), extensions: [ext]),
            ],
    );
    if (destination == null) return null;
    var path = destination.path;
    if (ext.isNotEmpty && DocKind.extensionOf(path).isEmpty) path += '.$ext';
    if (ext.isNotEmpty && DocKind.extensionOf(path) != ext) {
      throw DesktopSaveException('Choose a name ending in .$ext.');
    }
    if (await FileSystemEntity.type(path, followLinks: false) !=
        FileSystemEntityType.notFound) {
      throw const DesktopSaveException(
        'That name is already in use. Choose a new name.',
      );
    }
    return path;
  }

  /// Only an original that is writable in its native format may be edited
  /// in place. Once a converted copy is saved, keep editing that copy.
  Future<String?> editTarget(
    String source, {
    String? convertTo,
    bool isNew = false,
  }) async {
    final name = documentDisplayName(source);
    if (convertTo != null) {
      return newPath('${DocKind.titleOf(name)}.$convertTo');
    }
    if (!isNew && await File(source).exists()) {
      try {
        final handle = await File(source).open(mode: FileMode.append);
        await handle.close();
        return source;
      } on FileSystemException {
        // Offer a new location for a read-only original.
      }
    }
    return newPath(name);
  }

  Future<String?> export(String source, String name) async {
    final path = await newPath(name);
    if (path == null) return null;
    await copyNew(source, path);
    await RecentFilesService.markOpened(path);
    return path;
  }

  /// Stream exports without loading a second copy of a large PDF into Dart.
  static Future<void> copyNew(String source, String path) async {
    final dest = await File(path).create(exclusive: true);
    try {
      final output = dest.openWrite();
      try {
        await output.addStream(File(source).openRead());
        await output.flush();
      } finally {
        await output.close();
      }
      if (await dest.length() != await File(source).length()) {
        throw const FileSystemException('Incomplete export');
      }
    } catch (_) {
      await dest.delete();
      rethrow;
    }
  }
}

class DesktopSaveException implements Exception {
  const DesktopSaveException(this.message);
  final String message;
  @override
  String toString() => message;
}
