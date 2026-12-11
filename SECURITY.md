# Security policy

## Supported versions

Security fixes are made for the latest released version of `web_research`.

| Version | Supported |
| --- | --- |
| 1.0.x | Yes |

## Reporting a vulnerability

Please do not report security vulnerabilities in public issues, pull requests,
or discussions.

Report them privately through GitHub's
[private vulnerability reporting](https://github.com/devsoluxhq/flutter-web-research/security/advisories/new)
for this repository. Include:

- the affected version and platform (native or Web, and the runtime),
- a description of the issue and its impact,
- steps or a minimal program to reproduce it.

A private report is visible only to you and the repository maintainers until an
advisory is published.

## Scope

In scope are defects in this package, for example bypasses of the URL,
address, redirect, or response-size policies, unbounded resource use, unsafe
handling of untrusted page content, or problems in the compiled Web Worker.

The security of search providers, fetched websites, browser CORS policy, and the
integrating application is outside this package's control. The package treats
fetched page content as untrusted data; applications must also treat the
generated context as untrusted input to their models.
