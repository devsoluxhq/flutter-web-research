@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:web_research/src/cancellation.dart';
import 'package:web_research/src/config.dart';
import 'package:web_research/src/errors.dart';
import 'package:web_research/src/platform/transport_io.dart';
import 'package:web_research/src/platform/url_policy.dart';
import 'package:web_research/src/transport.dart';

Matcher code(String expected) =>
    isA<ResearchException>().having((error) => error.code, 'code', expected);

void main() {
  group('public URL policy', () {
    for (final value in [
      'http://127.0.0.1/',
      'http://127.1/',
      'http://2130706433/',
      'http://0x7f000001/',
      'http://0177.0.0.1/',
      'http://169.254.169.254/latest/meta-data/',
      'http://192.168.1.1/',
      'http://100.64.0.1/',
      'http://[::1]/',
      'http://[::ffff:127.0.0.1]/',
      'http://[2002:7f00:1::]/',
      'http://[2001:db8::1]/',
      'http://[3fff::1]/',
      'http://localhost./',
      'http://machine.local/',
      'http://name:secret@example.com/',
      'file:///tmp/secret',
      'http://example.com:99999999999999999999/',
    ]) {
      test('rejects $value', () {
        expect(
          () => validatePublicUri(Uri.parse(value)),
          throwsA(code('network_policy')),
        );
      });
    }

    test('permits normal public URLs and explicit private-network opt-in', () {
      for (final value in [
        'https://example.com/path?q=1#section',
        'https://8.8.8.8/',
        'https://[2606:4700:4700::1111]/',
      ]) {
        expect(() => validatePublicUri(Uri.parse(value)), returnsNormally);
      }
      expect(
        () => validatePublicUri(
          Uri.parse('http://127.0.0.1/'),
          allowPrivateNetworks: true,
        ),
        returnsNormally,
      );
      expect(
        () => validatePublicUri(
          Uri.parse('http://user:pass@127.0.0.1/'),
          allowPrivateNetworks: true,
        ),
        throwsA(code('network_policy')),
      );
    });

    test(
      'address policy validates exact byte shape and transition addresses',
      () {
        expect(isPublicAddressBytes([8, 8, 8, 8]), isTrue);
        expect(isPublicAddressBytes([8, 8, 8]), isFalse);
        expect(isPublicAddressBytes([300, 8, 8, 8]), isFalse);
        expect(
          isPublicAddressBytes(Uri.parseIPv6Address('::ffff:8.8.8.8')),
          isTrue,
        );
        expect(
          isPublicAddressBytes(Uri.parseIPv6Address('64:ff9b::808:808')),
          isFalse,
        );
      },
    );
  });

  group('native transport', () {
    late HttpServer server;
    late NativeResearchTransport transport;
    late Uri base;

    setUp(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      base = Uri.parse('http://127.0.0.1:${server.port}/');
      transport = NativeResearchTransport(
        ResearchConfig(allowPrivateNetworks: true),
      );
    });

    tearDown(() async {
      await transport.close();
      await server.close(force: true);
    });

    test(
      'shares a client and preserves headers and query parameters',
      () async {
        final connections = <int>{};
        server.listen((request) async {
          connections.add(request.connectionInfo!.remotePort);
          request.response.headers.contentType = ContentType.text;
          request.response.write(
            '${request.uri.query}|${request.headers.value('x-research-test')}',
          );
          await request.response.close();
        });
        for (var i = 0; i < 2; i++) {
          final result = await transport.send(
            TransportRequest(
              url: base.resolve('?key=one&key=two#fragment'),
              headers: {'x-research-test': 'present'},
            ),
            cancellationToken: CancellationToken(),
          );
          expect(result.url.fragment, isEmpty);
          expect(utf8.decode(result.body), 'key=one&key=two|present');
        }
        expect(connections, hasLength(1));
      },
    );

    test('DNS rejects any private answer before socket connection', () async {
      var hits = 0;
      server.listen((request) {
        hits++;
        unawaited(request.response.close());
      });
      final guarded = NativeResearchTransport(
        ResearchConfig(),
        lookup: (_) async => [
          InternetAddress('8.8.8.8'),
          InternetAddress.loopbackIPv4,
        ],
      );
      addTearDown(guarded.close);
      await expectLater(
        guarded.send(
          TransportRequest(
            url: Uri.parse('http://public.example:${server.port}/'),
          ),
          cancellationToken: CancellationToken(),
        ),
        throwsA(code('network_policy')),
      );
      expect(hits, 0);
    });

    test(
      'connects to the checked address without a second DNS lookup',
      () async {
        var lookups = 0;
        server.listen((request) async {
          request.response.write(request.headers.value('host'));
          await request.response.close();
        });
        final pinned = NativeResearchTransport(
          ResearchConfig(allowPrivateNetworks: true),
          lookup: (_) async {
            lookups++;
            return [InternetAddress.loopbackIPv4];
          },
        );
        addTearDown(pinned.close);
        final result = await pinned.send(
          TransportRequest(
            url: Uri.parse('http://nonexistent.example:${server.port}/'),
          ),
          cancellationToken: CancellationToken(),
        );
        expect(lookups, 1);
        expect(utf8.decode(result.body), 'nonexistent.example:${server.port}');
      },
    );

    test('streamed body limit rejects before the server sends EOF', () async {
      final didFlush = Completer<void>();
      server.listen((request) async {
        request.response.bufferOutput = false;
        request.response.add(List.filled(2048, 65));
        try {
          await request.response.flush();
        } on Object {
          // Rejection is allowed to close the connection during flush.
        }
        if (!didFlush.isCompleted) didFlush.complete();
      });
      await expectLater(
        transport.send(
          TransportRequest(url: base, maxBytes: 1024),
          cancellationToken: CancellationToken(),
        ),
        throwsA(code('body_limit')),
      );
      await didFlush.future;
    });

    test('body limit also applies after gzip decompression', () async {
      server.listen((request) async {
        request.response.headers.set('content-encoding', 'gzip');
        request.response.add(gzip.encode(List.filled(4096, 65)));
        await request.response.close();
      });
      await expectLater(
        transport.send(
          TransportRequest(url: base, maxBytes: 1024),
          cancellationToken: CancellationToken(),
        ),
        throwsA(code('body_limit')),
      );
    });

    test('redirect loop never exceeds the configured five hops', () async {
      var hits = 0;
      server.listen((request) async {
        hits++;
        request.response.statusCode = 302;
        request.response.headers.set('location', '/next');
        await request.response.close();
      });
      await expectLater(
        transport.send(
          TransportRequest(url: base),
          cancellationToken: CancellationToken(),
        ),
        throwsA(code('redirect_limit')),
      );
      expect(hits, 6); // Initial request plus five permitted hops.
    });

    test('redirect credentials are rejected before the next request', () async {
      var hits = 0;
      server.listen((request) async {
        hits++;
        request.response.statusCode = 302;
        request.response.headers.set(
          'location',
          'http://user:pass@127.0.0.1:${server.port}/',
        );
        await request.response.close();
      });
      await expectLater(
        transport.send(
          TransportRequest(url: base),
          cancellationToken: CancellationToken(),
        ),
        throwsA(code('network_policy')),
      );
      expect(hits, 1);
    });

    test(
      'cancellation aborts one request while another can complete',
      () async {
        final slowSeen = Completer<void>();
        server.listen((request) async {
          if (request.uri.path == '/slow') {
            slowSeen.complete();
            return;
          }
          request.response.write('healthy');
          await request.response.close();
        });
        final token = CancellationToken();
        final slow = transport.send(
          TransportRequest(url: base.resolve('/slow')),
          cancellationToken: token,
        );
        final assertion = expectLater(
          slow,
          throwsA(isA<ResearchCancelledException>()),
        );
        await slowSeen.future;
        token.cancel();
        await assertion;
        final healthy = await transport.send(
          TransportRequest(url: base.resolve('/healthy')),
          cancellationToken: CancellationToken(),
        );
        expect(utf8.decode(healthy.body), 'healthy');
      },
    );

    test(
      'cancellation during DNS prevents subsequent socket creation',
      () async {
        final lookupStarted = Completer<void>();
        final lookupResult = Completer<List<InternetAddress>>();
        var hits = 0;
        server.listen((request) {
          hits++;
          unawaited(request.response.close());
        });
        final delayed = NativeResearchTransport(
          ResearchConfig(allowPrivateNetworks: true),
          lookup: (_) {
            lookupStarted.complete();
            return lookupResult.future;
          },
        );
        addTearDown(delayed.close);
        final token = CancellationToken();
        final result = delayed.send(
          TransportRequest(
            url: Uri.parse('http://public.example:${server.port}/'),
          ),
          cancellationToken: token,
        );
        final assertion = expectLater(
          result,
          throwsA(isA<ResearchCancelledException>()),
        );
        await lookupStarted.future;
        token.cancel();
        await assertion;
        lookupResult.complete([InternetAddress.loopbackIPv4]);
        await Future<void>.delayed(Duration.zero);
        expect(hits, 0);
      },
    );

    test('cancellation closes TCP during a stalled TLS handshake', () async {
      final tlsServer = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final startedTls = Completer<void>();
      final closedTcp = Completer<void>();
      final sockets = <Socket>[];
      tlsServer.listen((socket) {
        sockets.add(socket);
        socket.listen(
          (bytes) {
            // TLS handshake record; plaintext HTTP would start with GET/POST.
            expect(bytes.first, 0x16);
            if (!startedTls.isCompleted) startedTls.complete();
          },
          onDone: () {
            if (!closedTcp.isCompleted) closedTcp.complete();
          },
        );
      });
      addTearDown(() async {
        for (final socket in sockets) {
          socket.destroy();
        }
        await tlsServer.close();
      });
      final token = CancellationToken();
      final result = transport.send(
        TransportRequest(
          url: Uri.parse('https://127.0.0.1:${tlsServer.port}/'),
        ),
        cancellationToken: token,
      );
      final assertion = expectLater(
        result,
        throwsA(isA<ResearchCancelledException>()),
      );
      await startedTls.future;
      token.cancel();
      await assertion;
      await closedTcp.future.timeout(const Duration(seconds: 2));
    });

    test(
      'HTTPS uses pinned DNS while validating the original TLS hostname',
      () async {
        final serverContext = SecurityContext()
          ..useCertificateChainBytes(utf8.encode(_testCertificate))
          ..usePrivateKeyBytes(utf8.encode(_testPrivateKey));
        final tlsServer = await HttpServer.bindSecure(
          InternetAddress.loopbackIPv4,
          0,
          serverContext,
        );
        addTearDown(() => tlsServer.close(force: true));
        tlsServer.listen((request) async {
          final count = await request.fold<int>(
            0,
            (sum, data) => sum + data.length,
          );
          request.response.write('encrypted:$count');
          await request.response.close();
        }, onError: (Object _) {});
        final clientContext = SecurityContext(withTrustedRoots: false)
          ..setTrustedCertificatesBytes(utf8.encode(_testCertificate));
        final secure = NativeResearchTransport(
          ResearchConfig(allowPrivateNetworks: true),
          lookup: (_) async => [InternetAddress.loopbackIPv4],
          securityContext: clientContext,
        );
        addTearDown(secure.close);
        for (var i = 0; i < 2; i++) {
          final result = await secure.send(
            TransportRequest(
              url: Uri.parse('https://secure.example:${tlsServer.port}/'),
              method: 'POST',
              body: List.filled(256 * 1024, 65),
            ),
            cancellationToken: CancellationToken(),
          );
          expect(result.status, 200);
          expect(utf8.decode(result.body), 'encrypted:${256 * 1024}');
        }
        await expectLater(
          secure.send(
            TransportRequest(
              url: Uri.parse('https://wrong.example:${tlsServer.port}/'),
            ),
            cancellationToken: CancellationToken(),
          ),
          throwsA(code('network_error')),
        );
        final untrusted = NativeResearchTransport(
          ResearchConfig(allowPrivateNetworks: true),
          lookup: (_) async => [InternetAddress.loopbackIPv4],
        );
        addTearDown(untrusted.close);
        await expectLater(
          untrusted.send(
            TransportRequest(
              url: Uri.parse('https://secure.example:${tlsServer.port}/'),
            ),
            cancellationToken: CancellationToken(),
          ),
          throwsA(code('network_error')),
        );
      },
    );

    test('large streamed request bodies preserve all bytes', () async {
      server.listen((request) async {
        final count = await request.fold<int>(
          0,
          (sum, data) => sum + data.length,
        );
        request.response.write(count);
        await request.response.close();
      });
      final result = await transport.send(
        TransportRequest(
          url: base,
          method: 'POST',
          body: List.filled(512 * 1024, 65),
        ),
        cancellationToken: CancellationToken(),
      );
      expect(utf8.decode(result.body), '${512 * 1024}');
    });

    test(
      'public HTTPS verifies the certificate and fetches an actual page',
      () async {
        final publicTransport = NativeResearchTransport(ResearchConfig());
        addTearDown(publicTransport.close);
        final result = await publicTransport.send(
          TransportRequest(url: Uri.parse('https://example.com/')),
          cancellationToken: CancellationToken(),
        );
        expect(result.status, 200);
        expect(utf8.decode(result.body), contains('Example Domain'));
      },
      skip: Platform.environment['WEB_RESEARCH_LIVE_TESTS'] != '1',
    );

    test('deadline aborts a response that never sends headers', () async {
      server.listen((_) {});
      await expectLater(
        transport.send(
          TransportRequest(
            url: base,
            timeout: const Duration(milliseconds: 50),
          ),
          cancellationToken: CancellationToken(),
        ),
        throwsA(isA<TimeoutException>()),
      );
    });

    test(
      'closing the transport cancels active requests and rejects new ones',
      () async {
        final seen = Completer<void>();
        server.listen((_) => seen.complete());
        final pending = transport.send(
          TransportRequest(url: base),
          cancellationToken: CancellationToken(),
        );
        final assertion = expectLater(
          pending,
          throwsA(code('transport_closed')),
        );
        await seen.future;
        await transport.close();
        await assertion;
        await expectLater(
          transport.send(
            TransportRequest(url: base),
            cancellationToken: CancellationToken(),
          ),
          throwsA(code('transport_closed')),
        );
      },
    );
  });
}

// Locally generated test-only key/certificate; never used outside this fixture.
// macOS evaluates TLS server certificates with the platform trust service, which
// requires the serverAuth extended key usage and at most 825 days of validity.
// Valid until 2029-03-15. Regenerate with:
//   openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes \
//     -keyout key.pem -out cert.pem -days 825 -subj /CN=secure.example \
//     -addext "basicConstraints=critical,CA:TRUE" \
//     -addext "subjectAltName=DNS:secure.example" \
//     -addext "extendedKeyUsage=serverAuth"
const _testCertificate = '''
-----BEGIN CERTIFICATE-----
MIIBljCCATygAwIBAgIUc3QxNkIUQOsSMEwUzo6MshA5A34wCgYIKoZIzj0EAwIw
GTEXMBUGA1UEAwwOc2VjdXJlLmV4YW1wbGUwHhcNMjYxMjExMTIxODA5WhcNMjkw
MzE1MTIxODA5WjAZMRcwFQYDVQQDDA5zZWN1cmUuZXhhbXBsZTBZMBMGByqGSM49
AgEGCCqGSM49AwEHA0IABL2GJ/PW1NGTIVBM5EZFGakFryx7F6XCFmTYAzjECudJ
m+FQwhW5GBZgRxP7J56g9koy+1sb16U2hQFSeOatNXKjYjBgMB0GA1UdDgQWBBR8
4KOCBOhSAP+VnHp8S1YSF9TRDjAPBgNVHRMBAf8EBTADAQH/MBkGA1UdEQQSMBCC
DnNlY3VyZS5leGFtcGxlMBMGA1UdJQQMMAoGCCsGAQUFBwMBMAoGCCqGSM49BAMC
A0gAMEUCIG+JbyftnHjbdJYcMGi8jLFuQUdcB09n9b2JLn0Z6XqoAiEA89viHwj7
DhVvLkrGCjxHk4GnazSeYDXCF6aroS7Jdmc=
-----END CERTIFICATE-----
''';
const _testPrivateKey = '''
-----BEGIN PRIVATE KEY-----
MIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQgYgwk8icGs+Qxozu/
Oav+tr9U/rLesKQPfbrhjftfuQuhRANCAAS9hifz1tTRkyFQTORGRRmpBa8sexel
whZk2AM4xArnSZvhUMIVuRgWYEcT+yeeoPZKMvtbG9elNoUBUnjmrTVy
-----END PRIVATE KEY-----
''';
