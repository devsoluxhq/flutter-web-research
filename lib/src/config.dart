import 'providers.dart';
import 'wire.dart';

enum FusionStrategy { rrf, weighted }

enum TokenEncoding { cl100kBase, o200kBase }

final class SearchOptions {
  const SearchOptions({
    this.limit = 8,
    this.language,
    this.region,
    this.safeSearch,
  });
  final int limit;
  final String? language;
  final String? region;
  final bool? safeSearch;
}

final class ExtractionOptions {
  ExtractionOptions({
    this.maxHtmlBytes = 2 * 1024 * 1024,
    this.maxElements = 20000,
    this.maxDepth = 64,
    this.maxMarkdownBytes = 512 * 1024,
    List<String> excludeSelectors = const [],
  }) : excludeSelectors = List.unmodifiable(excludeSelectors) {
    _range(maxHtmlBytes, 1, 2 * 1024 * 1024, 'maxHtmlBytes');
    _range(maxElements, 1, 20000, 'maxElements');
    _range(maxDepth, 1, 64, 'maxDepth');
    _range(maxMarkdownBytes, 1, 512 * 1024, 'maxMarkdownBytes');
    _range(excludeSelectors.length, 0, 64, 'excludeSelectors');
    if (excludeSelectors.any((selector) => selector.length > 2048)) {
      throw ArgumentError('CSS selectors must be at most 2048 characters');
    }
  }
  final int maxHtmlBytes, maxElements, maxDepth, maxMarkdownBytes;
  final List<String> excludeSelectors;
  Map<String, Object?> toJson() => {
    'maxHtmlBytes': maxHtmlBytes,
    'maxElements': maxElements,
    'maxDepth': maxDepth,
    'maxMarkdownBytes': maxMarkdownBytes,
    'excludeSelectors': excludeSelectors,
  };
  factory ExtractionOptions.fromJson(Map<String, Object?> json) =>
      ExtractionOptions(
        maxHtmlBytes: wireInt(json['maxHtmlBytes']),
        maxElements: wireInt(json['maxElements']),
        maxDepth: wireInt(json['maxDepth']),
        maxMarkdownBytes: wireInt(json['maxMarkdownBytes']),
        excludeSelectors: [
          for (final v in wireList(json['excludeSelectors'])) wireString(v),
        ],
      );
}

final class RankingOptions {
  RankingOptions({
    this.minScore = 0.05,
    this.nearDuplicateThreshold = 0.90,
    this.maxLinkDensity = 0.98,
    this.maxRepetitionRatio = 0.98,
    Map<String, double> sourcePriorities = const {},
  }) : sourcePriorities = Map.unmodifiable(sourcePriorities) {
    for (final value in [
      minScore,
      nearDuplicateThreshold,
      maxLinkDensity,
      maxRepetitionRatio,
      ...sourcePriorities.values,
    ]) {
      if (!value.isFinite || value < 0 || value > 1) {
        throw ArgumentError(
          'Ranking values must be finite and between zero and one',
        );
      }
    }
  }
  final double minScore,
      nearDuplicateThreshold,
      maxLinkDensity,
      maxRepetitionRatio;
  final Map<String, double> sourcePriorities;
  Map<String, Object?> toJson() => {
    'minScore': minScore,
    'nearDuplicateThreshold': nearDuplicateThreshold,
    'maxLinkDensity': maxLinkDensity,
    'maxRepetitionRatio': maxRepetitionRatio,
    'sourcePriorities': sourcePriorities,
  };
  factory RankingOptions.fromJson(Map<String, Object?> json) => RankingOptions(
    minScore: wireDouble(json['minScore']),
    nearDuplicateThreshold: wireDouble(json['nearDuplicateThreshold']),
    maxLinkDensity: wireDouble(json['maxLinkDensity']),
    maxRepetitionRatio: wireDouble(json['maxRepetitionRatio']),
    sourcePriorities: wireMap(
      json['sourcePriorities'],
    ).map((k, v) => MapEntry(k, wireDouble(v))),
  );
}

final class TokenBudget {
  TokenBudget({
    this.maxTokens = 8000,
    this.maxTokensPerSource = 2000,
    this.encoding = TokenEncoding.cl100kBase,
  }) {
    _range(maxTokens, 0, 128000, 'maxTokens');
    _range(maxTokensPerSource, 0, 128000, 'maxTokensPerSource');
  }
  final int maxTokens, maxTokensPerSource;
  final TokenEncoding encoding;
  Map<String, Object?> toJson() => {
    'maxTokens': maxTokens,
    'maxTokensPerSource': maxTokensPerSource,
    'encoding': encoding.name,
  };
  factory TokenBudget.fromJson(Map<String, Object?> json) => TokenBudget(
    maxTokens: wireInt(json['maxTokens']),
    maxTokensPerSource: wireInt(json['maxTokensPerSource']),
    encoding: switch (json['encoding']) {
      'cl100kBase' => TokenEncoding.cl100kBase,
      'o200kBase' => TokenEncoding.o200kBase,
      _ => throw const FormatException('Unsupported token encoding'),
    },
  );
}

final class ContextOptions {
  ContextOptions({
    this.maxCharacters = 32000,
    this.maxCharactersPerSource = 8000,
    this.maxSources = 8,
    this.tokenBudget,
  }) {
    _range(maxCharacters, 0, 512000, 'maxCharacters');
    _range(maxCharactersPerSource, 0, 512000, 'maxCharactersPerSource');
    _range(maxSources, 0, 8, 'maxSources');
  }
  final int maxCharacters, maxCharactersPerSource, maxSources;
  final TokenBudget? tokenBudget;
  Map<String, Object?> toJson() => {
    'maxCharacters': maxCharacters,
    'maxCharactersPerSource': maxCharactersPerSource,
    'maxSources': maxSources,
    'tokenBudget': tokenBudget?.toJson(),
  };
  factory ContextOptions.fromJson(Map<String, Object?> json) => ContextOptions(
    maxCharacters: wireInt(json['maxCharacters']),
    maxCharactersPerSource: wireInt(json['maxCharactersPerSource']),
    maxSources: wireInt(json['maxSources']),
    tokenBudget: json['tokenBudget'] == null
        ? null
        : TokenBudget.fromJson(wireMap(json['tokenBudget'])),
  );
}

/// Immutable admission, network, and CPU limits owned by one engine.
final class ResearchConfig {
  ResearchConfig({
    this.maxPages = 8,
    this.fetchConcurrency = 4,
    this.cpuConcurrency = 2,
    this.maxConcurrentResearch = 2,
    this.requestTimeout = const Duration(seconds: 20),
    this.researchTimeout = const Duration(seconds: 90),
    this.maxResponseBytes = 2 * 1024 * 1024,
    this.maxRedirects = 5,
    this.userAgent = 'web_research/0.1.0',
    this.allowPrivateNetworks = false,
    this.allowBrowserManagedNetwork = false,
    this.webWorkerUri,
    ExtractionOptions? extraction,
    RankingOptions? ranking,
    ContextOptions? context,
    Map<String, String> headers = const {},
  }) : extraction = extraction ?? ExtractionOptions(),
       ranking = ranking ?? RankingOptions(),
       context = context ?? ContextOptions(),
       headers = Map.unmodifiable(headers) {
    _range(maxPages, 1, 8, 'maxPages');
    _range(fetchConcurrency, 1, 4, 'fetchConcurrency');
    _range(cpuConcurrency, 1, 2, 'cpuConcurrency');
    _range(maxConcurrentResearch, 1, 2, 'maxConcurrentResearch');
    _range(maxResponseBytes, 1, 2 * 1024 * 1024, 'maxResponseBytes');
    _range(maxRedirects, 0, 5, 'maxRedirects');
    if (headers.length > 64 ||
        headers.entries.any(
          (e) =>
              e.key.isEmpty ||
              e.key.length > 128 ||
              e.value.length > 8192 ||
              e.key.contains('\r') ||
              e.key.contains('\n') ||
              e.value.contains('\r') ||
              e.value.contains('\n'),
        )) {
      throw ArgumentError('Invalid or oversized default request headers');
    }
    if (requestTimeout <= Duration.zero ||
        requestTimeout > const Duration(seconds: 20)) {
      throw ArgumentError(
        'requestTimeout must be positive and at most 20 seconds',
      );
    }
    if (researchTimeout <= Duration.zero ||
        researchTimeout > const Duration(minutes: 5)) {
      throw ArgumentError(
        'researchTimeout must be positive and at most 5 minutes',
      );
    }
    if (userAgent.isEmpty ||
        userAgent.length > 512 ||
        userAgent.contains('\r') ||
        userAgent.contains('\n')) {
      throw ArgumentError('Invalid user agent');
    }
  }
  final int maxPages, fetchConcurrency, cpuConcurrency, maxConcurrentResearch;
  final int maxResponseBytes, maxRedirects;
  final Duration requestTimeout, researchTimeout;
  final String userAgent;
  final bool allowPrivateNetworks, allowBrowserManagedNetwork;
  final Uri? webWorkerUri;
  final ExtractionOptions extraction;
  final RankingOptions ranking;
  final ContextOptions context;
  final Map<String, String> headers;
}

final class WebSearchConfig {
  WebSearchConfig({
    List<SearchProvider> providers = const [],
    this.fusionStrategy = FusionStrategy.rrf,
    Map<String, double> weights = const {},
    this.rrfK = 60,
    this.maxConcurrentProviders = 4,
  }) : providers = List.unmodifiable(providers),
       weights = Map.unmodifiable(weights) {
    _range(providers.length, 0, 8, 'providers');
    if (providers.any(
      (provider) => provider.id.trim().isEmpty || provider.id.length > 128,
    )) {
      throw ArgumentError('Provider IDs must contain 1..128 characters');
    }
    if (weights.length > 8 || weights.keys.any((key) => key.length > 128)) {
      throw ArgumentError(
        'At most 8 bounded provider weight keys are accepted',
      );
    }
    _range(maxConcurrentProviders, 1, 4, 'maxConcurrentProviders');
    if (providers.map((p) => p.id).toSet().length != providers.length) {
      throw ArgumentError('Provider IDs must be unique');
    }
    if (!rrfK.isFinite ||
        rrfK <= 0 ||
        weights.values.any((v) => !v.isFinite || v < 0)) {
      throw ArgumentError(
        'Provider weights must be finite/nonnegative and rrfK positive',
      );
    }
  }
  final List<SearchProvider> providers;
  final FusionStrategy fusionStrategy;
  final Map<String, double> weights;
  final double rrfK;
  final int maxConcurrentProviders;
}

final class ResearchOptions {
  ResearchOptions({
    this.search = const SearchOptions(),
    List<String>? providerIds,
  }) : providerIds = providerIds == null
           ? null
           : List.unmodifiable(providerIds);
  final SearchOptions search;
  final List<String>? providerIds;
}

void _range(int value, int minimum, int maximum, String name) {
  if (value < minimum || value > maximum) {
    throw ArgumentError.value(value, name, 'Expected $minimum..$maximum');
  }
}
