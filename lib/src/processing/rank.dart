import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:web_research/tokenizer.dart';

import '../config.dart';
import '../models.dart';

/// Scores evidence and removes byte-identical Markdown documents.
///
/// This synchronous function belongs in a processing worker. It is lexical
/// relevance scoring, not a claim that a page is factually correct. Near copies
/// remain available because even a small textual change may reverse a claim.
List<RankedSource> rankPages(
  String query,
  List<ExtractedPage> pages,
  RankingOptions options,
) {
  final queryWords = _words(query).toSet();
  final candidates = <RankedSource>[];
  for (final page in pages) {
    if (page.text.trim().isEmpty || page.markdown.trim().isEmpty) continue;
    final words = _words(page.text);
    final bodyCoverage = _coverage(queryWords, words.toSet());
    final titleCoverage = _coverage(queryWords, _words(page.title).toSet());
    final linkDensity = _unit(page.linkDensity);
    final repetitionRatio = _repetition(words);
    final sourcePriority = _unit(
      options.sourcePriorities[page.url.host.toLowerCase()] ?? 0.5,
    );
    if (linkDensity > options.maxLinkDensity ||
        repetitionRatio > options.maxRepetitionRatio) {
      continue;
    }
    final score = _unit(
      (0.75 * bodyCoverage + 0.20 * titleCoverage + 0.05 * sourcePriority) *
          (1 - 0.65 * linkDensity) *
          (1 - 0.60 * repetitionRatio),
    );
    if (score < options.minScore) continue;
    candidates.add(
      RankedSource(
        page: page,
        score: score,
        scores: ScoreBreakdown(
          bodyCoverage: bodyCoverage,
          titleCoverage: titleCoverage,
          linkDensity: linkDensity,
          repetitionRatio: repetitionRatio,
          sourcePriority: sourcePriority,
        ),
        exactCopies: const [],
      ),
    );
  }
  candidates.sort((a, b) {
    final scoreOrder = b.score.compareTo(a.score);
    if (scoreOrder != 0) return scoreOrder;
    final urlOrder = a.page.url.toString().compareTo(b.page.url.toString());
    if (urlOrder != 0) return urlOrder;
    return a.page.markdown.compareTo(b.page.markdown);
  });

  final selected = <RankedSource>[];
  final fingerprints = <String, List<int>>{};
  final shingles = <Set<String>>[];
  for (final candidate in candidates) {
    final markdown = candidate.page.markdown;
    final fingerprint = sha256.convert(utf8.encode(markdown)).toString();
    int? exactIndex;
    for (final index in fingerprints[fingerprint] ?? const <int>[]) {
      // The hash accelerates lookup; equality remains an actual content check.
      if (selected[index].page.markdown == markdown) {
        exactIndex = index;
        break;
      }
    }
    if (exactIndex != null) {
      final original = selected[exactIndex];
      final aliases = {...original.exactCopies};
      if (candidate.page.url != original.page.url) {
        aliases.add(candidate.page.url);
      }
      final sortedAliases = aliases.toList()
        ..sort((a, b) => a.toString().compareTo(b.toString()));
      selected[exactIndex] = RankedSource(
        page: original.page,
        score: original.score,
        scores: original.scores,
        exactCopies: sortedAliases,
        similarTo: original.similarTo,
      );
      continue;
    }

    final candidateShingles = _shingles(_words(candidate.page.text));
    Uri? similarTo;
    if (candidateShingles.isNotEmpty) {
      for (var index = 0; index < selected.length; index++) {
        if (_jaccard(candidateShingles, shingles[index]) >=
            options.nearDuplicateThreshold) {
          similarTo = selected[index].page.url;
          break;
        }
      }
    }
    fingerprints.putIfAbsent(fingerprint, () => []).add(selected.length);
    selected.add(
      RankedSource(
        page: candidate.page,
        score: candidate.score,
        scores: candidate.scores,
        exactCopies: const [],
        similarTo: similarTo,
      ),
    );
    shingles.add(candidateShingles);
  }
  return List.unmodifiable(selected);
}

List<String> _words(String text) => RegExp(r'[\p{L}\p{N}]+', unicode: true)
    .allMatches(text.toLowerCase())
    .map((match) => match[0] ?? '')
    .where((word) => word.isNotEmpty)
    .toList();

double _coverage(Set<String> query, Set<String> text) =>
    query.isEmpty ? 0 : query.where(text.contains).length / query.length;

double _unit(double value) =>
    value.isFinite ? value.clamp(0.0, 1.0).toDouble() : 0;

Set<String> _shingles(List<String> words) => {
  for (var index = 0; index + 5 <= words.length; index++)
    words.sublist(index, index + 5).join(' '),
};

double _repetition(List<String> words) =>
    words.length < 5 ? 0 : 1 - _shingles(words).length / (words.length - 4);

double _jaccard(Set<String> a, Set<String> b) {
  if (a.isEmpty || b.isEmpty) return 0;
  final intersection = a.length <= b.length
      ? a.where(b.contains).length
      : b.where(a.contains).length;
  return intersection / (a.length + b.length - intersection);
}

/// Packs complete Markdown blocks, including all attribution in both budgets.
///
/// Characters are Unicode scalar values (`String.runes`), not UTF-16 units.
/// Oversized blocks are omitted, never sliced through a fence, table, or list.
/// If reference links/footnotes are present, the document is kept atomic so that
/// definitions cannot be separated from their references.
/// Near copies remain in the report but only one member of a similarity group
/// is included in context. If its first member cannot fit, a later member can.
ResearchContext packContext(
  List<RankedSource> sources,
  ContextOptions options,
) {
  final budget = options.tokenBudget;
  TiktokenEncoder? tokenizer;
  TiktokenEncoder encoderFor(TokenEncoding encoding) =>
      tokenizer ??= Tiktoken.getEncoder(switch (encoding) {
        TokenEncoding.cl100kBase => TiktokenEncodingType.cl100k_base,
        TokenEncoding.o200kBase => TiktokenEncodingType.o200k_base,
      });
  final selectedUrls = <Uri>[];
  final selectedGroups = <Uri>{};
  final groupParents = <Uri, Uri>{
    for (final source in sources)
      if (source.similarTo case final Uri parent) source.page.url: parent,
  };
  Uri groupOf(Uri url) {
    var current = url;
    final visited = <Uri>{};
    while (visited.add(current)) {
      final next = groupParents[current];
      if (next == null) return current;
      current = next;
    }
    // Public callers may supply arbitrary RankedSource data. A cycle has a
    // deterministic representative and never creates an unbounded traversal.
    final cycle = visited.toList()
      ..sort((a, b) => a.toString().compareTo(b.toString()));
    return cycle.first;
  }

  final documents = <String>[];
  var omittedBlocks = 0;
  var omittedSources = 0;
  var assembled = '';
  for (final source in sources) {
    final blocks = _markdownBlocks(source.page.markdown);
    final group = groupOf(source.page.url);
    if (selectedUrls.length >= options.maxSources ||
        selectedGroups.contains(group)) {
      omittedBlocks += blocks.length;
      omittedSources++;
      continue;
    }
    final heading =
        '## Source ${selectedUrls.length + 1}: '
        '${_label(source.page.title)}\n\n'
        'URL: <${_safeUrl(source.page.url)}>';
    final accepted = <String>[];
    var documentCharacters = heading.runes.length;
    final prefix = assembled.isEmpty ? '' : '$assembled\n\n---\n\n';
    final prefixCharacters = prefix.runes.length;
    for (final block in blocks) {
      final nextCharacters = documentCharacters + 2 + block.runes.length;
      if (nextCharacters > options.maxCharactersPerSource ||
          prefixCharacters + nextCharacters > options.maxCharacters ||
          (budget != null &&
              encoderFor(budget.encoding)
                      .encodeOrdinary('$heading\n\n$block')
                      .length >
                  budget.maxTokensPerSource)) {
        omittedBlocks++;
        continue;
      }
      accepted.add(block);
      documentCharacters = nextCharacters;
    }

    String assemble(int count) =>
        count == 0 ? '' : '$heading\n\n${accepted.take(count).join('\n\n')}';

    var kept = accepted.length;
    if (budget != null && kept > 0) {
      final encoder = encoderFor(budget.encoding);
      bool fits(int count) {
        if (count == 0) return true;
        final document = assemble(count);
        return encoder.encodeOrdinary(document).length <=
                budget.maxTokensPerSource &&
            encoder.encodeOrdinary('$prefix$document').length <=
                budget.maxTokens;
      }

      // Search complete prefixes instead of re-encoding an ever-growing whole
      // context after every short paragraph. Exact candidate counts determine
      // acceptance; BPE boundary merging can make this conservative, but can
      // never make an accepted context exceed its token allowance.
      if (!fits(kept)) {
        var lower = 0;
        var upper = kept - 1;
        while (lower < upper) {
          final middle = (lower + upper + 1) ~/ 2;
          if (fits(middle)) {
            lower = middle;
          } else {
            upper = middle - 1;
          }
        }
        kept = lower;
      }
      omittedBlocks += accepted.length - kept;
    }
    if (kept == 0) {
      omittedSources++;
      continue;
    }
    final document = assemble(kept);
    documents.add(document);
    selectedUrls.add(source.page.url);
    selectedGroups.add(group);
    assembled = documents.join('\n\n---\n\n');
  }
  return ResearchContext(
    text: assembled,
    selectedUrls: selectedUrls,
    chars: assembled.runes.length,
    tokens: budget == null
        ? null
        : assembled.isEmpty
        ? 0
        : encoderFor(budget.encoding).encodeOrdinary(assembled).length,
    truncated: omittedBlocks > 0 || omittedSources > 0,
    omittedBlocks: omittedBlocks,
    omittedSources: omittedSources,
  );
}

String _safeUrl(Uri uri) => uri
    .toString()
    .replaceAll('<', '%3C')
    .replaceAll('>', '%3E')
    .replaceAll('\n', '%0A')
    .replaceAll('\r', '%0D');

String _label(String title) {
  final oneLine = title.replaceAll(RegExp(r'\s+'), ' ').trim();
  final characters = oneLine.runes.take(161).toList();
  final short = characters.length > 160
      ? '${String.fromCharCodes(characters.take(160))}…'
      : oneLine;
  if (short.isEmpty) return 'Untitled';
  return short.replaceAllMapped(
    RegExp(r'[\\`*_{}\[\]<>()#+.!|~-]'),
    (match) => '\\${match[0]}',
  );
}

List<String> _markdownBlocks(String markdown) {
  final normalized = markdown.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  if (normalized.trim().isEmpty) return const [];
  if (RegExp(r'^ {0,3}\[[^\]\n]+\]:', multiLine: true).hasMatch(normalized)) {
    return [normalized.trimRight()];
  }
  final lines = normalized.split('\n');
  final blocks = <String>[];
  var index = 0;
  while (index < lines.length) {
    if (lines[index].trim().isEmpty) {
      index++;
      continue;
    }
    final start = index;
    final fence = _openingFence(lines[index]);
    if (fence != null) {
      index++;
      while (index < lines.length) {
        final closing = lines[index];
        index++;
        if (_closesFence(closing, fence)) {
          break;
        }
      }
    } else if (_isList(lines[index])) {
      index++;
      while (index < lines.length) {
        final line = lines[index];
        if (line.trim().isEmpty) {
          var next = index + 1;
          while (next < lines.length && lines[next].trim().isEmpty) {
            next++;
          }
          if (next == lines.length ||
              (!_isList(lines[next]) && !_isIndented(lines[next]))) {
            break;
          }
        }
        index++;
      }
    } else if (_isQuote(lines[index])) {
      index++;
      // Unmarked nonblank lines can be lazy blockquote continuations.
      while (index < lines.length && lines[index].trim().isNotEmpty) {
        index++;
      }
    } else if (_isIndented(lines[index])) {
      index++;
      while (index < lines.length &&
          (_isIndented(lines[index]) || lines[index].trim().isEmpty)) {
        index++;
      }
    } else {
      index++;
      while (index < lines.length && lines[index].trim().isNotEmpty) {
        // Adjacent ordinary lines stay together: this also preserves complete
        // pipe tables and setext headings without needing lossy re-rendering.
        if (_openingFence(lines[index]) != null ||
            _isList(lines[index]) ||
            _isQuote(lines[index])) {
          break;
        }
        index++;
      }
    }
    blocks.add(lines.sublist(start, index).join('\n').trimRight());
  }
  // A heading must not consume budget without the evidence that follows it.
  final grouped = <String>[];
  var pendingHeadings = '';
  for (final block in blocks) {
    if (RegExp(r'^ {0,3}#{1,6}(?:\s|$)').hasMatch(block) &&
        !block.contains('\n')) {
      pendingHeadings = pendingHeadings.isEmpty
          ? block
          : '$pendingHeadings\n\n$block';
    } else {
      grouped.add(
        pendingHeadings.isEmpty ? block : '$pendingHeadings\n\n$block',
      );
      pendingHeadings = '';
    }
  }
  if (pendingHeadings.isNotEmpty) grouped.add(pendingHeadings);
  return grouped;
}

String? _openingFence(String line) {
  final match = RegExp(r'^ {0,3}(`{3,}|~{3,})').firstMatch(line);
  return match?[1];
}

bool _isList(String line) =>
    RegExp(r'^ {0,3}(?:[-+*]|[0-9]{1,9}[.)])\s').hasMatch(line);

bool _isQuote(String line) => RegExp(r'^ {0,3}>').hasMatch(line);

bool _isIndented(String line) => line.startsWith('  ') || line.startsWith('\t');

bool _closesFence(String line, String fence) {
  var offset = 0;
  while (offset < line.length && line[offset] == ' ' && offset < 4) {
    offset++;
  }
  if (offset > 3) return false;
  final closing = line.substring(offset).trimRight();
  return closing.length >= fence.length &&
      closing.split('').every((character) => character == fence[0]);
}
