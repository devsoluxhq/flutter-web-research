import 'wire.dart';

/// A provider result before retrieval and evidence scoring.
final class SearchHit {
  SearchHit({
    required this.url,
    required this.title,
    required this.snippet,
    required this.provider,
    required this.rank,
    this.score,
    List<String> sources = const [],
  }) : sources = List.unmodifiable(sources);
  final Uri url;
  final String title, snippet, provider;
  final int rank;
  final double? score;
  final List<String> sources;
  Map<String, Object?> toJson() => {
    'url': url.toString(),
    'title': title,
    'snippet': snippet,
    'provider': provider,
    'rank': rank,
    'score': score,
    'sources': sources,
  };
  factory SearchHit.fromJson(Map<String, Object?> json) => SearchHit(
    url: wireUri(json['url']),
    title: wireString(json['title']),
    snippet: wireString(json['snippet']),
    provider: wireString(json['provider']),
    rank: wireInt(json['rank']),
    score: json['score'] == null ? null : wireDouble(json['score']),
    sources: [
      for (final v in wireList(json['sources'] ?? const [])) wireString(v),
    ],
  );
}

/// Extracted content and unverified publisher metadata.
final class ExtractedPage {
  ExtractedPage({
    required this.url,
    required this.title,
    required this.markdown,
    required this.text,
    required this.linkDensity,
    List<String> warnings = const [],
    this.author,
    this.publishedAt,
    this.modifiedAt,
    this.language,
    this.fetchedAt,
  }) : warnings = List.unmodifiable(warnings);
  final Uri url;
  final String title, markdown, text;
  final double linkDensity;
  final List<String> warnings;
  final String? author, publishedAt, modifiedAt, language;
  final DateTime? fetchedAt;
  Map<String, Object?> toJson() => {
    'url': url.toString(),
    'title': title,
    'markdown': markdown,
    'text': text,
    'linkDensity': linkDensity,
    'warnings': warnings,
    'author': author,
    'publishedAt': publishedAt,
    'modifiedAt': modifiedAt,
    'language': language,
    'fetchedAt': fetchedAt?.toUtc().toIso8601String(),
  };
  factory ExtractedPage.fromJson(Map<String, Object?> json) => ExtractedPage(
    url: wireUri(json['url']),
    title: wireString(json['title']),
    markdown: wireString(json['markdown']),
    text: wireString(json['text']),
    linkDensity: wireDouble(json['linkDensity']),
    warnings: [for (final v in wireList(json['warnings'])) wireString(v)],
    author: wireOptionalString(json['author']),
    publishedAt: wireOptionalString(json['publishedAt']),
    modifiedAt: wireOptionalString(json['modifiedAt']),
    language: wireOptionalString(json['language']),
    fetchedAt: wireDate(json['fetchedAt']),
  );
}

/// Inputs to the documented lexical relevance formula, each in [0, 1].
final class ScoreBreakdown {
  const ScoreBreakdown({
    required this.bodyCoverage,
    required this.titleCoverage,
    required this.linkDensity,
    required this.repetitionRatio,
    required this.sourcePriority,
  });
  final double bodyCoverage,
      titleCoverage,
      linkDensity,
      repetitionRatio,
      sourcePriority;
  Map<String, Object?> toJson() => {
    'bodyCoverage': bodyCoverage,
    'titleCoverage': titleCoverage,
    'linkDensity': linkDensity,
    'repetitionRatio': repetitionRatio,
    'sourcePriority': sourcePriority,
  };
  factory ScoreBreakdown.fromJson(Map<String, Object?> json) => ScoreBreakdown(
    bodyCoverage: wireDouble(json['bodyCoverage']),
    titleCoverage: wireDouble(json['titleCoverage']),
    linkDensity: wireDouble(json['linkDensity']),
    repetitionRatio: wireDouble(json['repetitionRatio']),
    sourcePriority: wireDouble(json['sourcePriority']),
  );
}

final class RankedSource {
  RankedSource({
    required this.page,
    required this.score,
    required this.scores,
    List<Uri> exactCopies = const [],
    this.similarTo,
  }) : exactCopies = List.unmodifiable(exactCopies);
  final ExtractedPage page;
  final double score;
  final ScoreBreakdown scores;

  /// URLs with exactly equal extracted Markdown (hash plus equality check).
  final List<Uri> exactCopies;

  /// Higher-ranked near copy. Preserved for inspection, omitted from context.
  final Uri? similarTo;
  Map<String, Object?> toJson() => {
    'page': page.toJson(),
    'score': score,
    'scores': scores.toJson(),
    'exactCopies': [for (final uri in exactCopies) uri.toString()],
    'similarTo': similarTo?.toString(),
  };
  factory RankedSource.fromJson(Map<String, Object?> json) => RankedSource(
    page: ExtractedPage.fromJson(wireMap(json['page'])),
    score: wireDouble(json['score']),
    scores: ScoreBreakdown.fromJson(wireMap(json['scores'])),
    exactCopies: [for (final v in wireList(json['exactCopies'])) wireUri(v)],
    similarTo: json['similarTo'] == null ? null : wireUri(json['similarTo']),
  );
}

final class ResearchContext {
  ResearchContext({
    required this.text,
    List<Uri> selectedUrls = const [],
    required this.chars,
    this.tokens,
    this.truncated = false,
    this.omittedBlocks = 0,
    this.omittedSources = 0,
  }) : selectedUrls = List.unmodifiable(selectedUrls);
  final String text;
  final List<Uri> selectedUrls;

  /// Unicode scalar values, including attribution and source separators.
  final int chars;

  /// Exact BPE count when a token budget is enabled; otherwise null.
  final int? tokens;
  final bool truncated;
  final int omittedBlocks, omittedSources;
  Map<String, Object?> toJson() => {
    'text': text,
    'selectedUrls': [for (final uri in selectedUrls) uri.toString()],
    'chars': chars,
    'tokens': tokens,
    'truncated': truncated,
    'omittedBlocks': omittedBlocks,
    'omittedSources': omittedSources,
  };
  factory ResearchContext.fromJson(Map<String, Object?> json) =>
      ResearchContext(
        text: wireString(json['text']),
        selectedUrls: [
          for (final v in wireList(json['selectedUrls'])) wireUri(v),
        ],
        chars: wireInt(json['chars']),
        tokens: json['tokens'] == null ? null : wireInt(json['tokens']),
        truncated: wireBool(json['truncated']),
        omittedBlocks: wireInt(json['omittedBlocks']),
        omittedSources: wireInt(json['omittedSources']),
      );
}

final class PageFailure {
  const PageFailure({
    required this.url,
    required this.stage,
    required this.code,
    required this.message,
  });
  final Uri url;
  final String stage, code, message;
  Map<String, Object?> toJson() => {
    'url': url.toString(),
    'stage': stage,
    'code': code,
    'message': message,
  };
  factory PageFailure.fromJson(Map<String, Object?> json) => PageFailure(
    url: wireUri(json['url']),
    stage: wireString(json['stage']),
    code: wireString(json['code']),
    message: wireString(json['message']),
  );
}

enum ProviderStatus { success, error, retired, unavailable }

final class ProviderDiagnostic {
  const ProviderDiagnostic({
    required this.provider,
    required this.status,
    this.resultCount = 0,
    this.errorCode,
    this.errorMessage,
  });
  final String provider;
  final ProviderStatus status;
  final int resultCount;
  final String? errorCode, errorMessage;
  Map<String, Object?> toJson() => {
    'provider': provider,
    'status': status.name,
    'resultCount': resultCount,
    'errorCode': errorCode,
    'errorMessage': errorMessage,
  };
}

final class ResearchReport {
  ResearchReport({
    required this.query,
    required this.context,
    required List<RankedSource> sources,
    required List<PageFailure> failures,
    required Map<String, ProviderDiagnostic> searchOutcomes,
  }) : sources = List.unmodifiable(sources),
       failures = List.unmodifiable(failures),
       searchOutcomes = Map.unmodifiable(searchOutcomes);
  final String query;
  final ResearchContext context;
  final List<RankedSource> sources;
  final List<PageFailure> failures;
  final Map<String, ProviderDiagnostic> searchOutcomes;
  Map<String, Object?> toJson() => {
    'query': query,
    'context': context.toJson(),
    'sources': [for (final source in sources) source.toJson()],
    'failures': [for (final failure in failures) failure.toJson()],
    'searchOutcomes': searchOutcomes.map(
      (key, value) => MapEntry(key, value.toJson()),
    ),
  };
}
