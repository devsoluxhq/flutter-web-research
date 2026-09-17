import 'dart:io';

import 'package:web_research/web_research.dart';

Future<void> main(List<String> arguments) async {
  final key = Platform.environment['SERPER_API_KEY'];
  if (key == null || key.trim().isEmpty) {
    stderr.writeln('Set SERPER_API_KEY in the environment before running.');
    exitCode = 64;
    return;
  }
  final query = arguments.isEmpty
      ? 'Dart isolate cancellation'
      : arguments.join(' ');
  final engine = ResearchEngine.builder()
      .searchConfig(WebSearchConfig(providers: [SerperProvider(apiKey: key)]))
      .config(
        ResearchConfig(
          context: ContextOptions(
            maxCharacters: 24000,
            tokenBudget: TokenBudget(
              maxTokens: 6000,
              maxTokensPerSource: 1500,
              encoding: TokenEncoding.o200kBase,
            ),
          ),
        ),
      )
      .build();
  try {
    final report = await engine.research(query);
    stdout.writeln(report.context.text);
    for (final outcome in report.searchOutcomes.values) {
      stderr.writeln(
        '${outcome.provider}: ${outcome.status.name}, '
        '${outcome.resultCount} results'
        '${outcome.errorMessage == null ? '' : ', ${outcome.errorMessage}'}',
      );
    }
  } on ResearchException catch (error) {
    stderr.writeln('${error.code}: ${error.message}');
    exitCode = 1;
  } finally {
    await engine.close();
  }
}
