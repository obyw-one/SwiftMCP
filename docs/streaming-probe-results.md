# Streaming probe — measured results (exploration wave WS, 2026-12-18)

The probe answers one question by test rather than by argument: **which HTTP/SSE client hands
bytes to its caller as they arrive, and which one holds them until the response is complete.**

`ProbeServer` is a SwiftNIO HTTP/1.1 server that emits N `text/event-stream` events, one every
200 ms, and records the instant each write was flushed. Each candidate client reads that stream
and records when each event arrived. `StreamClassifier` compares the two:

> **streamed** when the client's FIRST event arrived before the server sent its LAST one;
> **buffered** otherwise.

`StreamProbeReport` refuses to render while any candidate of the roster is unmeasured, so a gap
cannot pass as a result (T-S3). A client that failed is reported as a failure, never as one that
buffered.

Reproduce: `swift run StreamingProbeCLI` (macOS), and the `.woodpecker/build-linux.yml` steps
(Linux). Gate: `kagami test --scope SwiftMCPStreamingProbe --strict`.

## The numbers

Eight events, 200 ms apart, over plain HTTP on loopback.

**macOS 26.0, Swift 6.4.2, arm64** — `swift run StreamingProbeCLI`, 2026-12-18:

| candidate | verdict | first arrival | last send | margin | events |
|---|---|---|---|---|---|
| Foundation URLSession (delegate) | streamed | 22.9 ms | 1423.7 ms | 1400.8 ms | 8 |
| AsyncHTTPClient | streamed | 7.9 ms | 1407.6 ms | 1399.6 ms | 8 |
| SwiftNIO NIOHTTP1 | streamed | 1.4 ms | 1403.3 ms | 1401.9 ms | 8 |

**Linux, container `swift:6.3-jammy`, Swift 6.3.3, aarch64-unknown-linux-gnu** — 2026-12-18:

| candidate | verdict | first arrival | last send | margin | events |
|---|---|---|---|---|---|
| Foundation URLSession (delegate) | streamed | 7.3 ms | 1414.7 ms | 1407.5 ms | 8 |
| AsyncHTTPClient | streamed | 4.8 ms | 1411.1 ms | 1406.3 ms | 8 |
| SwiftNIO NIOHTTP1 | streamed | 6.2 ms | 1411.3 ms | 1405.1 ms | 8 |

The probe's four tests (T-S1..T-S4) also ran green on that Linux container:
`Test run with 4 tests in 1 suite passed after 0.762 seconds`, Target Platform
`aarch64-unknown-linux-gnu`.

**Read the verdict column, not the first-arrival column.** First arrival moves by tens of
milliseconds between runs of the same binary — an earlier Linux run of the same probe put
Foundation's first event at 39.6 ms and this one at 7.3 ms, which is start-up noise on a 200 ms
schedule. What is stable across every run is the margin: ~1.4 s of the server still sending
after the client's first event, for all three, on both platforms. No candidate is close to the
buffered side of the line, and the few milliseconds between them rank nothing.

**How the Linux run was made, stated because it differs from the pipeline.** The sources, tests
and `.woodpecker/` were copied into the container and built against a manifest carrying only the
probe's own public dependencies (swift-nio, async-http-client, CoreKit). The repository's own
manifest cannot resolve in a container at all — see S7/precondition below — so this is what
could be measured today, and it measures the same source files through the same code path, not a
re-implementation. The host is Apple Silicon, so the container is `linux/arm64`; the fleet's CI
agent label is `linux/amd64` and that architecture is **unmeasured**.

## The questions this wave was asked

### S4 — which Linux HTTP/SSE client really streams

**Answered, and the premise was false.** All three candidates stream, on both platforms. The
doubt BR-T0-04 is built around — that swift-corelibs-foundation's `URLSession` on Linux has no
`bytes(for:)` and might therefore not stream at all — does not hold for the delegate path: the
first event reached the caller 7.3 ms in, while the server went on sending for another 1.4 s.

What the numbers do NOT settle, and what the choice should turn on instead:

1. **Dependency cost, measured.** Adding `async-http-client` took this package's `Package.resolved`
   from **18 pins to 32**. The 14 new ones are async-http-client, swift-algorithms,
   swift-async-algorithms, swift-certificates, swift-configuration, swift-distributed-tracing,
   swift-http-structured-headers, swift-http-types, swift-nio-extras, swift-nio-http2,
   swift-nio-transport-services, swift-numerics, swift-service-context, swift-service-lifecycle.
   SwiftPM resolves a package's whole graph whatever target a consumer builds, so every consumer
   of SwiftMCP — AIKit, and through it Tier0 — pays this. swift-nio itself costs nothing new: it
   was already in the graph through nats.swift.
2. **Back-pressure.** The delegate path PUSHES: `didReceive data` cannot say "not yet".
   AsyncHTTPClient's body is an `AsyncSequence` the caller pulls. For an SSE stream of small
   events this does not show up in the numbers; for a large body it is the difference between a
   bounded and an unbounded buffer.
3. **What else a client owes.** TLS, redirects, connection reuse and HTTP/2 come with
   AsyncHTTPClient and with `URLSession`; the bare `NIOHTTP1` pipeline measured here is the
   least of a client — the probe writes its request head by hand — so its numbers buy nothing
   that a real transport could keep.

**Recommendation for BR-T0-04 (not ratified).** Build the Linux client on the
**FoundationNetworking `URLSession` delegate**, and collapse `SwiftMCPHTTPClientApple` and
`SwiftMCPHTTPClientNIO` into ONE implementation behind the `MCPHTTPTransport` seam, guarded by
`#if canImport(FoundationNetworking)`. The two-implementation design exists only because Linux
streaming was in doubt; the measurement removes the doubt, and one implementation means one
conformance suite with nothing to keep in step. Take AsyncHTTPClient instead if W4 needs
pull-based back-pressure or HTTP/2 — and then the 14 pins are a decision that was made, not one
that arrived with a probe.

**Consequence for this probe target either way:** `StreamingProbe` is not a product and nothing
ships it, but its `async-http-client` dependency is paid by every consumer. When W4 picks a
client, either delete the probe target with that dependency, or move it into its own nested
package so re-measuring stays possible at no cost to consumers.

### S5 — does swift-nio build and run on the Linux and Windows toolchains

**Linux: yes, measured.** NIOCore, NIOPosix, NIOHTTP1 and AsyncHTTPClient all built from source
in `swift:6.3-jammy` (185 s cold) and the NIO server and client above ran there.

**Windows: unverified.** swift-nio carries Windows support in tree (`Sources/CNIOWindows` is in
the checkout), but no Windows toolchain exists on this machine or on the CI host (S6), so nothing
was compiled. The measurement that would settle it is the first green run of a
`platform: windows/amd64` job.

### S6 — can the CI host run a Windows compile job

**No, measured by precedent.** `shikki-io/ShellKit .woodpecker/windows-build.yml` is dormant
because no agent labelled `platform: windows/amd64` is registered (backlog afb8cd83); it has
never run. Its header also records the trap worth keeping: Woodpecker lints the whole config set,
so one unrunnable workflow rejected every ShellKit pipeline from #2 to #11 and took the valid
Linux gate down with it. **No `build-windows.yml` is added by this wave** — a Windows job arrives
with its agent.

### S7 — does kagami run on Linux CI

**Its source does; there is nothing to install.** `shikki-io/shi-qa` carries
`.woodpecker/test.yml`, which builds `kagami` and runs its suite on `swift:6.3-jammy` (spec
4965545a Wave 3, BR-KL-09), and the package avoids Darwin-only code for exactly this reason. But
**no shi-qa release publishes a binary** — v1.8.0, v1.6.0 and v1.5.0 all carry zero assets — so a
job here would have to build kagami from source on every run.

**Named exception, recorded as BR-T0-11 allows:** `.woodpecker/build-linux.yml` runs the probe
suite with `swift test --filter StreamingProbeTests`. The macOS gate
`kagami test --scope SwiftMCPStreamingProbe --strict` stays the recorded evidence.

### S8 — does AIKit's `AIKit` product compile for tvOS and visionOS

**Not measurable yet, and the obstacle is a manifest, not a compiler.** AIKit's `Package.swift`
declares `platforms: [.macOS(.v14), .iOS(.v17)]`. A consumer package that declares tvOS or
visionOS and depends on AIKit is refused at resolution, before any source is read, so the
question cannot be answered from outside AIKit's own branch — it is W2's first commit, and this
wave cannot pre-empt it. The simulator SDKs the consumer build needs ARE installed on the
operator's machine (`appletvsimulator27.2`, `xros27.2`), so nothing but the declaration blocks it.

## The precondition this wave found, which belongs to W1

**This package cannot resolve on Linux without a credential.** In `swift:6.3-jammy`, every
dependency of `Package.swift` resolves anonymously except `shikki-io/shikki-plugin-api`, which is
private:

```
error: 'shikki-plugin-api': Failed to clone repository https://github.com/shikki-io/shikki-plugin-api.git:
    fatal: could not read Username for 'https://github.com': terminal prompts disabled
```

SwiftPM resolves the whole package graph whatever target is asked for, so no `build-linux.yml`
step can run until either the agent carries a netrc for that repository or the dependency is
conditioned away. kagami's own Linux pipeline keeps the opposite property deliberately — "the
root manifest names public repositories only", BR-KL-01 — and this repository does not. The
pipeline file ships with both preconditions named in its header; closing them is W1's work, not
the probe's.
