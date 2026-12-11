/// CommonMark fenced-code rules shared by extraction and context packing.
library;

/// Returns the fence that [line] opens, or null when it opens none.
///
/// A fence is three or more backticks or tildes indented at most three spaces.
/// A backtick fence's info string cannot contain a backtick; such a line is an
/// inline code span, not a fence.
String? openingFence(String line) {
  final match = _opening.firstMatch(line);
  if (match == null) return null;
  final fence = match[1]!;
  if (fence.startsWith('`') && line.substring(match.end).contains('`')) {
    return null;
  }
  return fence;
}

/// Whether [line] closes a block opened by [fence].
bool closesFence(String line, String fence) {
  final match = _closing.firstMatch(line);
  if (match == null) return false;
  final run = match[1]!;
  return run[0] == fence[0] && run.length >= fence.length;
}

/// Appends a closing fence when [markdown] ends inside a fenced code block, so
/// that no later text can be captured by it.
String closeOpenFence(String markdown) {
  String? open;
  for (final line in markdown.split('\n')) {
    if (open == null) {
      open = openingFence(line);
    } else if (closesFence(line, open)) {
      open = null;
    }
  }
  if (open == null) return markdown;
  return markdown.endsWith('\n') ? '$markdown$open' : '$markdown\n$open';
}

final _opening = RegExp(r'^ {0,3}(`{3,}|~{3,})');
final _closing = RegExp(r'^ {0,3}(`{3,}|~{3,})[ \t]*$');
