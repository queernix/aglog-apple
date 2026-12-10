# Vendored contract — aglog Desktop API spec + conformance fixtures

**Source of truth:** the [`aglog` core repository](https://github.com/upenn/aglog) (canonical; PRs land there)
(AGPL-3.0; wire contract + fixtures are copied, not linked — GPL-3.0 client repo, no build-time
dependence on the core repo).

| Item | Value |
|---|---|
| Pinned commit | `aglog` @ **9caf56f** (`9caf56f70defc744b2b0984bd5023e456cb5b5e6`) |
| Vendored from | `aglog:spec/desktop-app.md`, `aglog:spec/fixtures/v1/` (copied verbatim 2026-12-10) |
| Fixture count | 23 (22 JSON + 1 markdown golden) |
| Protection upstream | the core repo's fixture drift tripwire fails its suite if server responses drift from these bytes |
| Protection here | every fixture-decoding test in `Tests/` decodes **only** the copies in `Vendor/aglog-spec/` |

Client tests resolve this directory relative to the test source file
(`Tests/FixtureLoader.swift` → `../../Vendor/aglog-spec/fixtures/v1`), so the vendored
copies are the single local conformance gate and nothing at build/test time touches the
core repository checkout.

**Bump procedure:** when the core repo's spec §8 changelog grows, re-copy
`spec/desktop-app.md` + `spec/fixtures/v1/` from the new pin, update the table above,
update the checksums below (`shasum -a 256`), and **re-run the full client test suite** —
fixture-semantic changes (e.g. migration-003's cluster.json: 10 -> 8 clusters) invalidate
decoding/aggregation assertions, and only the suite run catches them (a bump once shipped
18 stale assertions green-blind).

## Checksum manifest (sha256)

```
a9f8a8d2fe3d1300b722391a7b0cdbc84b0528545207cb58b7977752b1f024fc  fixtures/v1/cluster.json
d05f6e6f3147d65f834bb0c76514edce9f054d2f84319b1db89b239732b58d34  fixtures/v1/doc-model-usage-2.json
2dbcea206d1309a04c673fb816fc70c5a346304845f9940658ffbc5d84e28ca1  fixtures/v1/doc-model-usage-backfill.json
c2ec90e31846a2258ed7da91c5d19a63aae4d84f1ce7f2258a12e9ff57fc3937  fixtures/v1/doc-model-usage.json
9c0d3917a36113318afeba35d61d05fd6dec5e504ae5afa6c12db9ab88834d75  fixtures/v1/doc-provider-backfill.json
0f4af2f8517ecb58abaf2cb89c218fd4969498edbdf7f07e33dcb4c1022ca447  fixtures/v1/doc.json
0ca152d7ddba99e0bacef9981db210f1107b248f74b88004d064aae3c27654cb  fixtures/v1/error-bad-request.json
13b78ec4376e6d62942f0acb2e182c3db9b69fb0d9e3b6d179953bd64d95de7f  fixtures/v1/error-invalid-subject.json
11cd803a302e317fdebe2eac7fd826c138c09a67b6e76499e9bda5b9ad9c67bf  fixtures/v1/error-not-found.json
78d631824c60209b306ad027df4101611cf90bacbaabefdadaf4220a8c190091  fixtures/v1/error-predicate-not-allowed.json
4dfcae6e70b56b9b180eae5d670923d9270a41f66c13c5d8d18b5d3d461e6bfc  fixtures/v1/error-unauthorized.json
95bfd32de99b764aa89fda7532877fba3de3ed8a6ab36ca3e520ce4f2411ce3d  fixtures/v1/graph-days-window.json
05ee36caa80ba420e33e2ddd50325bd129528a629b1050f85a9693e5b8d0192c  fixtures/v1/graph-empty.json
75fd1ca057fea4136a1bd4128d312576316b53a375e5084b381f0fbb685196eb  fixtures/v1/graph-project-shared.json
d9a9beec4f11e408011b605c9d1ef3380d8a1401310587291ebda977af7c1dcb  fixtures/v1/graph.json
7f32aa5ac220197f5c6215ab47ae1217e15d25b7117e88d21f606ac0860a5d7a  fixtures/v1/knowledge.json
630085695834bfc32c0e6d17b85a62cf023305d660ba461a87941a9977fccd94  fixtures/v1/link.json
e7596d27ba8c43211d80894407b1c645d563ef1452205b7e4fe2649d98acae55  fixtures/v1/meta.json
c4ece37f41ba50ef860c03314592bc9ef55a90940a8a99f9ff5703aed41ac71f  fixtures/v1/projects.json
1f8c8d3abd1ff6907183a13a3426ac9488399e8db81b5fa81b52b18da41214d1  fixtures/v1/review.json
35611dda3c6a1477c5d6adc49e1eeb72632e3af32305a175bc31a41410fa16a6  fixtures/v1/revisions.json
f331c6f88a4bd1c0b9508a9d6b8f3149d1f5bd2daa8e522ff016439a1d103aac  fixtures/v1/timeline.json
d76fc7471c9e1730ecaf380ee16eecc52e5e31c8ad41580a3671fedf2613b41d  fixtures/v1/workstream.md
32612ee29290d471f93a8db0607f62fad9f532dff05c0c0d98043c8434db2255  desktop-app.md
```
