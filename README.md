# Mlem Network Inspector

[Русский](README.ru.md)

Mlem Network Inspector is a native macOS utility for network diagnostics, connectivity testing, performance measurement and comparison of connection profiles. It runs locally on Apple Silicon and uses the existing network configuration.

## Install and build

The Apple Silicon build targets macOS 15 or later. Open **Mlem Network Inspector.app** from the Release directory, or open the DMG and drag the app into Applications. The local build has an ad hoc code signature. Distribution with an Apple Developer ID and Apple notarization requires the owner's signing credentials.

Build with Xcode 26.6 or later. The Xcode project is included. XcodeGen is only needed if you edit `project.yml` and need to regenerate the project.

```sh
open MlemNetworkInspector.xcodeproj
scripts/build.sh debug
scripts/build.sh test
scripts/build.sh release
scripts/build.sh dmg
```

The Release app and optional DMG are written to `build/Release/`. GitHub Actions runs unit and integration tests and checks the Release build on a hosted Intel Mac. Use the workflow’s `ui_tests` option to also run XCUITest on Apple Silicon. Locally, `scripts/build.sh test` runs all suites.

## Run checks

- **Overview** shows the current path, active profile, optional public IP information, service status and the latest speed result. **Mlem** makes one request per enabled endpoint. **Blep** repeats checks and measures DNS and TCP separately for IPv4 and IPv6 when the system has no explicit proxy. It offers an optional bandwidth test. **Derp** repeats checks for one minute to six hours and records transitions.
- **Services** lists 43 built-in services in six categories. Search, filter and sort the catalog. Review the exact host and path before starting. Edit methods, expected HTTP codes, redirects and timeouts, or import and export a versioned JSON catalog. An endpoint can return an HTTP response while the service limits access to specific features. By default, unexpected 401, 403 and 429 responses are partial results.
- **Speed Test** measures completed downloads and uploads to Cloudflare by default. Change the server in Settings. The download URL must accept a `bytes` query parameter and return that exact body length, including zero. The upload URL must accept a binary POST with a small response. Each run uses a time budget and a planned HTTPS payload budget. Protocol overhead, retries by the OS and response bytes already in flight can add to wire traffic. Loaded HTTP TTFB is reported only when a latency sample completes during a transfer. For an address you are authorized to ping, optionally collect five ICMP echo samples. Echo loss describes replies to that target. Packet-based measurements always use the system connection and are skipped for explicit proxy profiles or system proxy settings.
- **Diagnostics** shows interfaces, addresses, MTU, DNS configuration and routes from macOS. An optional, separately confirmed TXT query asks Akamai which recursive resolver reached its DNS authority. The observation applies to that query. Public IP lookups report the addresses that reached the configured providers, which can differ from the Mac's local addresses.
- **Connection Profiles** stores different expectations, catalog and monitoring settings. System transport uses macOS preferences. HTTP CONNECT, HTTPS CONNECT and SOCKS5 use per-session settings. The app does not set routes or system proxy preferences. Optional recognition selects a unique match using the same transport and observed parameters.
- **Comparison** selects comparable completed runs in a date range. Mark a baseline in **History** or compare the latest result against the preceding run. Endpoint timing deltas use common request settings. Speed deltas require the same endpoints, limits and completed sample sizes.
- **History** stores checks, speed results, interface snapshots and network events in SQLite. Use date, profile and service filters, then export stable JSON or CSV, or a human-readable report in the selected language. Redaction is on by default.
- **Settings** selects English, Russian or the supported system language, controls data retention and endpoint permissions, and offers an optional login item. Enable background monitoring in a profile, then use the menu bar item with the main window closed. Monitoring only runs while the app is running and macOS is awake.

## Interpret measurements

HTTP timings are based on URLSession transaction metrics. The displayed DNS, TCP, TLS and TTFB timings describe the final transaction, and total elapsed time includes followed redirects. Cached, reused and HTTP/3 connections may omit phases. HTTP/3 does not receive a TCP time. A capped GET retains its HTTP outcome while omitting full-response timing and size. Missing values are shown as N/A. A successful endpoint check does not verify authentication, app APIs, streaming, multiplayer or every regional edge server.

The local routing view shows system state and cannot attribute a request to a specific interface or intermediate hop. Address-family probes test the first observed address for each family and describe that address and port only. Configuration, DNS and geo providers can give partial evidence. Interface names and MTUs are system observations, and city and provider information are estimates. Resource usage depends on the number of enabled endpoints and test modes.

## Privacy and licensing

The app does not require an account or a backend. Keychain stores any saved proxy credentials. History stays on this Mac unless exported. Public data providers can observe source addresses and request metadata. IP lookups, geolocation, automated monitoring and login launches are opt-in. See the [privacy policy](PRIVACY.md) and [security reporting instructions](SECURITY.md).

This repository is private. The owner may elect to publish it under MIT later. No public distribution licence is granted with the private source.

[Development and contribution notes](CONTRIBUTING.md)
