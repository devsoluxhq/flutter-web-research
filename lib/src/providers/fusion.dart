import '../config.dart';
import '../errors.dart';
import '../models.dart';
import '../wire.dart';

/// Fuses provider ranks while preserving semantic query parameters.
///
/// Each provider contributes at most one vote per URL. Fragments are removed;
/// query order, repeated parameters, scheme, and trailing slashes are retained.
/// RRF uses `weight / (rrfK + rank)`; weighted fusion uses `weight / rank`.
/// Weights larger than one are uniformly scaled to prevent numeric overflow.
List<SearchHit> fuseResults(
  Map<String, List<SearchHit>> groups, {
  FusionStrategy strategy = FusionStrategy.rrf,
  Map<String, double> weights = const {},
  int limit = 8,
  double rrfK = 60,
}) {
  if (limit < 0 || limit > 8) {
    throw ArgumentError.value(limit, 'limit', 'Expected 0..8');
  }
  if (!rrfK.isFinite ||
      rrfK <= 0 ||
      weights.values.any((weight) => !weight.isFinite || weight < 0)) {
    throw ArgumentError(
      'Weights must be finite/nonnegative and rrfK positive.',
    );
  }
  if (limit == 0) return const [];
  final providers = groups.keys.toList()..sort();
  var weightScale = 1.0;
  for (final provider in providers) {
    final weight = weights[provider] ?? 1.0;
    if (weight > weightScale) weightScale = weight;
  }
  final candidates = <String, _Candidate>{};
  for (final provider in providers) {
    final weight = (weights[provider] ?? 1.0) / weightScale;
    if (weight == 0) continue;
    final bestForProvider = <String, (SearchHit, int)>{};
    final hits = groups[provider] ?? const <SearchHit>[];
    for (var index = 0; index < hits.length; index++) {
      final hit = hits[index];
      if (!_validDestination(hit.url)) continue;
      final url = hit.url.removeFragment().toString();
      final rank = hit.rank > 0 ? hit.rank : index + 1;
      final previous = bestForProvider[url];
      if (previous == null ||
          rank < previous.$2 ||
          (rank == previous.$2 && _metadataOrder(hit, previous.$1) < 0)) {
        bestForProvider[url] = (hit, rank);
      }
    }
    for (final entry in bestForProvider.entries) {
      final (hit, rank) = entry.value;
      final contribution = switch (strategy) {
        FusionStrategy.rrf => weight / (rrfK + rank),
        FusionStrategy.weighted => weight / rank,
      };
      final candidate = candidates.putIfAbsent(
        entry.key,
        () => _Candidate(hit, provider),
      );
      candidate.score += contribution;
      candidate.sources.add(provider);
      candidate.sources.addAll(hit.sources);
      if (contribution > candidate.bestContribution ||
          (contribution == candidate.bestContribution &&
              provider.compareTo(candidate.provider) < 0)) {
        candidate.hit = hit;
        candidate.provider = provider;
        candidate.bestContribution = contribution;
      }
    }
  }
  final sorted = candidates.entries.toList()
    ..sort((a, b) {
      final byScore = b.value.score.compareTo(a.value.score);
      return byScore != 0 ? byScore : a.key.compareTo(b.key);
    });
  final output = <SearchHit>[];
  for (final entry in sorted.take(limit)) {
    final candidate = entry.value;
    final sources = candidate.sources.toList()..sort();
    output.add(
      SearchHit(
        url: Uri.parse(entry.key),
        title: candidate.hit.title,
        snippet: candidate.hit.snippet,
        provider: candidate.provider,
        rank: output.length + 1,
        score: candidate.score,
        sources: sources,
      ),
    );
  }
  return List<SearchHit>.unmodifiable(output);
}

/// Transferable worker entry point used for the search fusion stage.
Map<String, Object?> fuseSearchJob(Map<String, Object?> job) {
  final groups = <String, List<SearchHit>>{};
  for (final entry in wireMap(job['groups'], 'provider groups').entries) {
    groups[entry.key] = [
      for (final value in wireList(entry.value, 'provider hits'))
        SearchHit.fromJson(wireMap(value, 'search hit')),
    ];
  }
  final weights = job['weights'] == null
      ? <String, double>{}
      : wireMap(job['weights'], 'provider weights').map(
          (key, value) => MapEntry(key, wireDouble(value, 'provider weight')),
        );
  final strategy = switch (job['strategy']) {
    null || 'rrf' => FusionStrategy.rrf,
    'weighted' => FusionStrategy.weighted,
    _ => throw const ResearchException(
      'invalid_payload',
      'Unknown result fusion strategy.',
    ),
  };
  final result = fuseResults(
    groups,
    strategy: strategy,
    weights: weights,
    limit: job['limit'] == null ? 8 : wireInt(job['limit'], 'result limit'),
    rrfK: job['rrfK'] == null ? 60 : wireDouble(job['rrfK'], 'RRF k'),
  );
  return <String, Object?>{
    'hits': [for (final hit in result) hit.toJson()],
  };
}

bool _validDestination(Uri uri) =>
    (uri.scheme == 'http' || uri.scheme == 'https') &&
    uri.host.isNotEmpty &&
    uri.userInfo.isEmpty &&
    !uri.authority.contains('@') &&
    uri.toString().length <= 8192;

int _metadataOrder(SearchHit left, SearchHit right) {
  final title = left.title.compareTo(right.title);
  if (title != 0) return title;
  return left.snippet.compareTo(right.snippet);
}

final class _Candidate {
  _Candidate(this.hit, this.provider);
  SearchHit hit;
  String provider;
  double score = 0;
  double bestContribution = -1;
  final Set<String> sources = {};
}
