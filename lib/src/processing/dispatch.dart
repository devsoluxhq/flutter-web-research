import '../config.dart';
import '../errors.dart';
import '../models.dart';
import '../providers/fusion.dart';
import '../providers/parse.dart';
import '../wire.dart';
import 'extract.dart';
import 'rank.dart';

/// Synchronous CPU entry point, invoked only inside owned background workers.
Map<String, Object?> dispatchCpuJob(Map<String, Object?> job) {
  switch (job['operation']) {
    case 'extract':
      final page = extractResponse(
        wireBytes(job['body']),
        wireString(job['contentType']),
        wireUri(job['url']),
        ExtractionOptions.fromJson(wireMap(job['options'])),
      );
      return {
        'page': {...page.toJson(), 'fetchedAt': job['fetchedAt']},
      };
    case 'parse_search':
      return parseSearchJob(job);
    case 'fuse':
      return fuseSearchJob(job);
    case 'rank_pack':
      final pages = [
        for (final value in wireList(job['pages']))
          ExtractedPage.fromJson(wireMap(value)),
      ];
      final ranked = rankPages(
        wireString(job['query']),
        pages,
        RankingOptions.fromJson(wireMap(job['ranking'])),
      );
      final context = packContext(
        ranked,
        ContextOptions.fromJson(wireMap(job['context'])),
      );
      return {
        'sources': [for (final source in ranked) source.toJson()],
        'context': context.toJson(),
      };
    default:
      throw const ResearchException(
        'invalid_operation',
        'Unknown CPU operation',
      );
  }
}
