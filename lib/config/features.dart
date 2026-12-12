/// Switches for work that is built but not yet shipped.
///
/// A flag here hides the ways *into* a feature, not the feature itself. The
/// screens and services behind it stay in the tree, keep compiling and keep
/// their tests running, so turning the flag back on is the whole of the work
/// needed to ship it.
class Features {
  Features._();

  /// The on-device AI tools: "Ask AI" (summarise and question a document) and
  /// the local model manager.
  ///
  /// Enabled for document and standalone chats. Existing files require
  /// a reviewed tool request before the assistant can save edits.
  static const bool ai = true;
}
