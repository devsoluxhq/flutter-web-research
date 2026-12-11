import 'dart:async';

import 'cancellation.dart';
import 'config.dart';
import 'cpu.dart';
import 'errors.dart';
import 'models.dart';
import 'platform/url_policy.dart';
import 'providers/html.dart';
import 'transport.dart';
import 'wire.dart';

/// Owns HTTP connections, admission queues, CPU workers, and cancellation scopes.
/// Call [close] when its application/service owner is disposed.
final class ResearchEngine {
  ResearchEngine._(
    this.config,
    this.searchConfig,
    ResearchTransport transport,
    this._cpu,
  ) : _network = _LimitedTransport(transport, config),
      _admission = _Gate(config.maxConcurrentResearch, maxQueued: 16),
      _providers = _Gate(searchConfig.maxConcurrentProviders);

  static ResearchEngineBuilder builder() => ResearchEngineBuilder();
  final ResearchConfig config;
  final WebSearchConfig searchConfig;
  final _LimitedTransport _network;
  final CpuExecutor _cpu;
  final _Gate _admission, _providers;
  final Map<CancellationToken, Completer<void>> _operations = {};
  bool _closed = false;
  Future<void>? _closing;

  Future<ResearchReport> research(
    String query, {
    ResearchOptions? options,
    CancellationToken? cancellationToken,
  }) => _run(query, options ?? ResearchOptions(), null, cancellationToken);

  Future<ResearchReport> researchUrls(
    String query,
    List<Uri> urls, {
    CancellationToken? cancellationToken,
  }) => _run(query, ResearchOptions(), urls, cancellationToken);

  ResearchOperation<ResearchReport> startResearch(
    String query, {
    ResearchOptions? options,
  }) {
    final token = CancellationToken();
    return ResearchOperation(
      research(query, options: options, cancellationToken: token),
      token,
    );
  }

  ResearchOperation<ResearchReport> startResearchUrls(
    String query,
    List<Uri> urls,
  ) {
    final token = CancellationToken();
    return ResearchOperation(
      researchUrls(query, urls, cancellationToken: token),
      token,
    );
  }

  /// Starts on listen. Cancelling the subscription signals the entire operation.
  Stream<ResearchReport> researchStream(
    String query, {
    ResearchOptions? options,
  }) {
    final token = CancellationToken();
    late final StreamController<ResearchReport> controller;
    controller = StreamController<ResearchReport>(
      onListen: () {
        unawaited(
          research(query, options: options, cancellationToken: token)
              .then<void>(
                (report) {
                  if (!token.isCancelled) controller.add(report);
                },
                onError: (Object error, StackTrace stack) {
                  if (!token.isCancelled) controller.addError(error, stack);
                },
              )
              .whenComplete(() => unawaited(controller.close())),
        );
      },
      onCancel: () => token.cancel('Research stream subscription cancelled'),
    );
    return controller.stream;
  }

  Future<ResearchReport> _run(
    String input,
    ResearchOptions options,
    List<Uri>? requestedUrls,
    CancellationToken? parent,
  ) async {
    if (_closed) {
      throw const ResearchException(
        'engine_closed',
        'The research engine is closed',
      );
    }
    parent?.throwIfCancelled();
    final query = input.trim();
    if (query.isEmpty || query.length > 4096) {
      throw const ResearchException(
        'invalid_query',
        'Query must contain 1–4096 UTF-16 code units',
      );
    }
    if (options.search.limit < 1 || options.search.limit > 8) {
      throw ArgumentError.value(
        options.search.limit,
        'search.limit',
        'Expected 1..8',
      );
    }
    if (requestedUrls != null && requestedUrls.length > 1024) {
      throw ArgumentError(
        'At most 1024 input URLs can be considered; only the first 8 unique URLs are fetched',
      );
    }
    // Snapshot before the first await so a caller cannot mutate an active job.
    final urls = requestedUrls == null ? null : List<Uri>.of(requestedUrls);
    final token = CancellationToken();
    final done = Completer<void>();
    _operations[token] = done;
    final registration = parent?.onCancel(() => token.cancel(parent.reason));
    var timedOut = false;
    final deadline = Timer(config.researchTimeout, () {
      timedOut = true;
      token.cancel('Research deadline exceeded');
    });
    _Permit? permit;
    try {
      permit = await _admission.acquire(token);
      token.throwIfCancelled();
      final diagnostics = <String, ProviderDiagnostic>{};
      final targets = urls ?? await _search(query, options, diagnostics, token);
      token.throwIfCancelled();
      return await _process(query, targets, diagnostics, token);
    } on ResearchCancelledException {
      if (timedOut) {
        throw ResearchException(
          'research_timeout',
          'Research exceeded ${config.researchTimeout.inSeconds} seconds',
        );
      }
      rethrow;
    } finally {
      permit?.release();
      deadline.cancel();
      registration?.dispose();
      _operations.remove(token);
      done.complete();
    }
  }

  Future<List<Uri>> _search(
    String query,
    ResearchOptions options,
    Map<String, ProviderDiagnostic> diagnostics,
    CancellationToken token,
  ) async {
    final wanted = options.providerIds?.toSet();
    if (wanted != null) {
      final known = searchConfig.providers
          .map((provider) => provider.id)
          .toSet();
      if (wanted.difference(known).isNotEmpty) {
        throw const ResearchException(
          'unknown_provider',
          'A selected provider is not registered',
        );
      }
    }
    final providers = searchConfig.providers
        .where((provider) => wanted == null || wanted.contains(provider.id))
        .toList();
    if (providers.isEmpty) {
      throw const ResearchException(
        'no_providers',
        'Register at least one search provider or use researchUrls',
      );
    }
    final outcomes = await Future.wait(
      providers.map((provider) async {
        final permit = await _providers.acquire(token);
        final child = CancellationToken();
        final registration = token.onCancel(() => child.cancel(token.reason));
        var timedOut = false;
        final deadline = Timer(config.requestTimeout, () {
          timedOut = true;
          child.cancel('Search provider deadline exceeded');
        });
        try {
          child.throwIfCancelled();
          final returnedHits = await _cancelAware(
            provider.search(
              query,
              options: options.search,
              transport: _network,
              cpu: _cpu,
              cancellationToken: child,
            ),
            child,
          );
          // Limit custom-provider data before constructing transferable wire maps.
          if (returnedHits.length > 100) {
            throw const ResearchException(
              'provider_limit',
              'Provider returned more than 100 results',
            );
          }
          final hits = List<SearchHit>.unmodifiable(returnedHits);
          for (final hit in hits) {
            final score = hit.score;
            if (!{'http', 'https'}.contains(hit.url.scheme) ||
                hit.url.host.isEmpty ||
                hit.url.userInfo.isNotEmpty ||
                hit.url.authority.contains('@') ||
                (score != null && !score.isFinite)) {
              throw const ResearchException(
                'provider_payload',
                'Provider returned an invalid URL or nonfinite score',
              );
            }
            if (hit.title.length > 8192 ||
                hit.snippet.length > 16384 ||
                hit.url.toString().length > 8192 ||
                hit.sources.length > 8 ||
                hit.provider.length > 128 ||
                hit.sources.any((id) => id.length > 128)) {
              throw const ResearchException(
                'provider_limit',
                'Provider result metadata exceeded its bounds',
              );
            }
          }
          return (
            provider.id,
            hits,
            ProviderDiagnostic(
              provider: provider.id,
              status: ProviderStatus.success,
              resultCount: hits.length,
            ),
          );
        } on Object catch (error) {
          token.throwIfCancelled();
          final (code, message) = timedOut
              ? ('provider_timeout', 'Search provider deadline exceeded')
              : _errorDetails(error);
          return (
            provider.id,
            <SearchHit>[],
            ProviderDiagnostic(
              provider: provider.id,
              status: code == 'provider_retired'
                  ? ProviderStatus.retired
                  : ProviderStatus.error,
              errorCode: code,
              errorMessage: message,
            ),
          );
        } finally {
          deadline.cancel();
          registration.dispose();
          permit.release();
        }
      }),
    );
    token.throwIfCancelled();
    final groups = <String, Object?>{};
    for (final (id, hits, diagnostic) in outcomes) {
      diagnostics[id] = diagnostic;
      groups[id] = [for (final hit in hits) hit.toJson()];
    }
    final fused = await _executeCpu({
      'operation': 'fuse',
      'groups': groups,
      'strategy': searchConfig.fusionStrategy.name,
      'weights': searchConfig.weights,
      'rrfK': searchConfig.rrfK,
      'limit': config.maxPages,
    }, cancellationToken: token);
    return [
      for (final value in wireList(fused['hits']))
        SearchHit.fromJson(wireMap(value)).url,
    ];
  }

  Future<ResearchReport> _process(
    String query,
    List<Uri> input,
    Map<String, ProviderDiagnostic> diagnostics,
    CancellationToken token,
  ) async {
    final urls = <Uri>[];
    final seen = <Uri>{};
    for (final uri in input) {
      final normalized = uri.removeFragment();
      if (seen.add(normalized)) urls.add(normalized);
      if (urls.length == config.maxPages) break;
    }
    final failures = <PageFailure>[];
    // All network work finishes before extraction; the shared gate admits at
    // most four requests across every concurrent research and search provider.
    final fetched = await Future.wait(
      urls.map((uri) async {
        try {
          final response = await _network.send(
            TransportRequest(
              url: uri,
              headers: {
                'accept':
                    'text/html, application/xhtml+xml;q=0.9, text/plain;q=0.5',
                'user-agent': config.userAgent,
                ...config.headers,
              },
              timeout: config.requestTimeout,
              maxBytes: config.maxResponseBytes,
              maxRedirects: config.maxRedirects,
            ),
            cancellationToken: token,
          );
          token.throwIfCancelled();
          if (response.status < 200 || response.status >= 300) {
            throw ResearchException(
              'http_status',
              'Page returned HTTP ${response.status}',
            );
          }
          final type = response.headers['content-type'] ?? 'text/html';
          final mediaType = type.split(';').first.trim().toLowerCase();
          if (!{
            'text/html',
            'application/xhtml+xml',
            'text/plain',
          }.contains(mediaType)) {
            throw ResearchException(
              'unsupported_content',
              'Unsupported content type: $mediaType',
            );
          }
          return (
            response: response,
            contentType: type,
            fetchedAt: DateTime.now().toUtc(),
          );
        } on Object catch (error) {
          token.throwIfCancelled();
          final (code, message) = _errorDetails(error);
          failures.add(
            PageFailure(url: uri, stage: 'fetch', code: code, message: message),
          );
          return null;
        }
      }),
    );
    token.throwIfCancelled();
    final pages = await Future.wait(
      fetched
          .whereType<
            ({
              TransportResponse response,
              String contentType,
              DateTime fetchedAt,
            })
          >()
          .map((item) async {
            try {
              final result = await _executeCpu({
                'operation': 'extract',
                'url': item.response.url.toString(),
                'body': item.response.body,
                'contentType': item.contentType,
                'options': config.extraction.toJson(),
                'fetchedAt': item.fetchedAt.toIso8601String(),
              }, cancellationToken: token);
              token.throwIfCancelled();
              return ExtractedPage.fromJson(wireMap(result['page']));
            } on Object catch (error) {
              token.throwIfCancelled();
              final (code, message) = _errorDetails(error);
              failures.add(
                PageFailure(
                  url: item.response.url,
                  stage: 'extract',
                  code: code,
                  message: message,
                ),
              );
              return null;
            }
          }),
    );
    token.throwIfCancelled();
    final result = await _executeCpu({
      'operation': 'rank_pack',
      'query': query,
      'pages': [
        for (final page in pages.whereType<ExtractedPage>()) page.toJson(),
      ],
      'ranking': config.ranking.toJson(),
      'context': config.context.toJson(),
    }, cancellationToken: token);
    token.throwIfCancelled();
    failures.sort((a, b) {
      final urlOrder = a.url.toString().compareTo(b.url.toString());
      return urlOrder != 0 ? urlOrder : a.stage.compareTo(b.stage);
    });
    return ResearchReport(
      query: query,
      context: ResearchContext.fromJson(wireMap(result['context'])),
      sources: [
        for (final value in wireList(result['sources']))
          RankedSource.fromJson(wireMap(value)),
      ],
      failures: failures,
      searchOutcomes: diagnostics,
    );
  }

  Future<Map<String, Object?>> _executeCpu(
    Map<String, Object?> job, {
    required CancellationToken cancellationToken,
  }) => _cancelAware(
    _cpu.execute(job, cancellationToken: cancellationToken),
    cancellationToken,
  );

  Future<void> close() => _closing ??= _close();
  Future<void> _close() async {
    _closed = true;
    final pending = _operations.values.map((done) => done.future).toList();
    for (final token in _operations.keys.toList()) {
      token.cancel('Research engine closed');
    }
    try {
      await Future.wait([
        Future<void>.sync(_network.close),
        Future<void>.sync(_cpu.close),
      ]).timeout(
        config.requestTimeout,
        onTimeout: () => throw const ResearchException(
          'close_timeout',
          'The transport or CPU executor did not close within requestTimeout.',
        ),
      );
    } finally {
      await Future.wait(pending);
    }
  }
}

/// Builds exactly one engine and transfers ownership of injected resources.
final class ResearchEngineBuilder {
  ResearchConfig? _config;
  WebSearchConfig? _search;
  ResearchTransport? _transport;
  CpuExecutor? _cpu;
  bool _built = false;
  ResearchEngineBuilder config(ResearchConfig value) {
    _config = value;
    return this;
  }

  ResearchEngineBuilder searchConfig(WebSearchConfig value) {
    _search = value;
    return this;
  }

  ResearchEngineBuilder transport(ResearchTransport value) {
    _transport = value;
    return this;
  }

  ResearchEngineBuilder cpuExecutor(CpuExecutor value) {
    _cpu = value;
    return this;
  }

  ResearchEngine build() {
    if (_built) throw StateError('A builder can build only one engine');
    final configuration = _config ?? ResearchConfig();
    final search =
        _search ?? WebSearchConfig(providers: [DuckDuckGoProvider()]);
    // Validate browser worker configuration before creating network resources.
    final cpu =
        _cpu ??
        createDefaultCpuExecutor(
          maxWorkers: configuration.cpuConcurrency,
          webWorkerUri: configuration.webWorkerUri,
        );
    final transport = _transport ?? createDefaultTransport(configuration);
    _built = true;
    return ResearchEngine._(configuration, search, transport, cpu);
  }
}

final class _LimitedTransport implements ResearchTransport {
  _LimitedTransport(this.inner, this.config)
    : gate = _Gate(config.fetchConcurrency);
  final ResearchTransport inner;
  final ResearchConfig config;
  final _Gate gate;
  @override
  Future<TransportResponse> send(
    TransportRequest request, {
    required CancellationToken cancellationToken,
  }) async {
    cancellationToken.throwIfCancelled();
    validatePublicUri(
      request.url,
      allowPrivateNetworks: config.allowPrivateNetworks,
    );
    final child = CancellationToken();
    final registration = cancellationToken.onCancel(
      () => child.cancel(cancellationToken.reason),
    );
    final timeout = request.timeout < config.requestTimeout
        ? request.timeout
        : config.requestTimeout;
    var timedOut = false;
    final timer = Timer(timeout, () {
      timedOut = true;
      child.cancel('HTTP deadline exceeded');
    });
    _Permit? permit;
    try {
      permit = await gate.acquire(child);
      child.throwIfCancelled();
      final response = await _cancelAware(
        inner.send(
          TransportRequest(
            url: request.url,
            method: request.method,
            headers: request.headers,
            body: request.body,
            timeout: timeout,
            maxBytes: request.maxBytes < config.maxResponseBytes
                ? request.maxBytes
                : config.maxResponseBytes,
            maxRedirects: request.maxRedirects < config.maxRedirects
                ? request.maxRedirects
                : config.maxRedirects,
          ),
          cancellationToken: child,
        ),
        child,
      );
      child.throwIfCancelled();
      validatePublicUri(
        response.url,
        allowPrivateNetworks: config.allowPrivateNetworks,
      );
      if (response.body.length > config.maxResponseBytes ||
          response.body.length > request.maxBytes) {
        throw const ResearchException(
          'body_limit',
          'Transport response exceeded the byte limit',
        );
      }
      return response;
    } on ResearchCancelledException {
      cancellationToken.throwIfCancelled();
      if (timedOut) throw TimeoutException('HTTP deadline exceeded', timeout);
      rethrow;
    } finally {
      permit?.release();
      timer.cancel();
      registration.dispose();
    }
  }

  @override
  Future<void> close() => inner.close();
}

final class _Gate {
  _Gate(this.limit, {this.maxQueued = 64});
  final int limit, maxQueued;
  int _active = 0;
  final _queue = <_Waiter>{};
  Future<_Permit> acquire(CancellationToken token) async {
    token.throwIfCancelled();
    if (_active < limit) {
      _active++;
      return _Permit(_release);
    }
    if (_queue.length >= maxQueued) {
      throw const ResearchException(
        'engine_busy',
        'The bounded operation queue is full',
      );
    }
    final waiter = _Waiter();
    _queue.add(waiter);
    final registration = token.onCancel(() {
      if (_queue.remove(waiter)) {
        waiter.result.completeError(ResearchCancelledException(token.reason));
      }
    });
    try {
      return await waiter.result.future;
    } finally {
      registration.dispose();
    }
  }

  void _release() {
    if (_queue.isEmpty) {
      _active--;
      return;
    }
    final waiter = _queue.first;
    _queue.remove(waiter);
    waiter.result.complete(_Permit(_release));
  }
}

final class _Waiter {
  final result = Completer<_Permit>();
}

final class _Permit {
  _Permit(this._release);
  void Function()? _release;
  void release() {
    _release?.call();
    _release = null;
  }
}

Future<T> _cancelAware<T>(Future<T> future, CancellationToken token) async {
  final result = Completer<T>();
  final registration = token.onCancel(() {
    if (!result.isCompleted) {
      result.completeError(ResearchCancelledException(token.reason));
    }
  });
  unawaited(
    future.then<void>(
      (value) {
        if (!result.isCompleted) result.complete(value);
      },
      onError: (Object error, StackTrace stack) {
        if (!result.isCompleted) result.completeError(error, stack);
      },
    ),
  );
  try {
    return await result.future;
  } finally {
    registration.dispose();
  }
}

(String, String) _errorDetails(Object error) => switch (error) {
  ResearchException(:final code, :final message) => (code, message),
  TimeoutException() => ('timeout', 'The request deadline was exceeded'),
  _ => ('processing_error', 'The operation failed while processing its input'),
};
