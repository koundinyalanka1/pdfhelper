/// Switches for work that is built but not yet shipped.
///
/// A flag here hides the ways *into* a feature, not the feature itself. The
/// screens and services behind it stay in the tree, keep compiling and keep
/// their tests running, so turning the flag back on is the whole of the work
/// needed to ship it.
class Features {
  Features._();

  /// The on-device AI tools: the assistant's chat, "Ask AI" (summarise and
  /// question a document) and the local model manager.
  ///
  /// Enabled for document and standalone chats. Existing files require
  /// a reviewed tool request before the assistant can save edits.
  ///
  /// On since 2026-11-29, when the Gemma 4 E2B assistant landed. Set it to
  /// `false` to hide the AI again; the code behind it stays, compiles and
  /// keeps its tests. The entry points are the floating buttons over every
  /// tab (`home_screen.dart`, placed by `convert_screen.dart` on Scan) and
  /// on the document screens (the PDF viewer and the Word, sheet, slide and
  /// text editors), and the items in `tools_screen.dart`,
  /// `library_screen.dart` and `pdf_viewer_screen.dart`. Each is guarded by
  /// this flag and nothing else.
  static const bool ai = true;
}
