# Vendored contract — aglog Desktop API spec + conformance fixtures

**Source of truth:** the [`aglog` core repository](https://github.com/upenn/aglog) (canonical; PRs land there)
(AGPL-3.0; wire contract + fixtures are copied, not linked — GPL-3.0 client repo, no build-time
dependence on the core repo).

| Item | Value |
|---|---|
| Pinned commit | `aglog` @ **6b64f18** (`6b64f1861aef371a0836beb8230a567e1563bfa2`) |
| Vendored from | `aglog:spec/desktop-app.md`, `aglog:spec/fixtures/v1/` (copied verbatim 2026-12-08) |
| Fixture count | 16 (15 JSON + 1 markdown golden) |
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
fcb055d47ba661d95534f5e8b87214a28a19a4c37b4258c819f83dce6b86497f  fixtures/v1/cluster.json
0f4af2f8517ecb58abaf2cb89c218fd4969498edbdf7f07e33dcb4c1022ca447  fixtures/v1/doc.json
0ca152d7ddba99e0bacef9981db210f1107b248f74b88004d064aae3c27654cb  fixtures/v1/error-bad-request.json
11cd803a302e317fdebe2eac7fd826c138c09a67b6e76499e9bda5b9ad9c67bf  fixtures/v1/error-not-found.json
4b0928c973fe6f43f563a31643e58af45f6685dd386961f2bb558b6372902103  fixtures/v1/error-predicate-not-allowed.json
4dfcae6e70b56b9b180eae5d670923d9270a41f66c13c5d8d18b5d3d461e6bfc  fixtures/v1/error-unauthorized.json
05ee36caa80ba420e33e2ddd50325bd129528a629b1050f85a9693e5b8d0192c  fixtures/v1/graph-empty.json
b7954453469e2aa2b5b57e3c979322b7387f871e8fa4ff6249aba01ea290ef07  fixtures/v1/graph.json
42b09c0b76e7911b47b775b622eb4b1a192400e52bae3161c515c9b7384f1627  fixtures/v1/knowledge.json
630085695834bfc32c0e6d17b85a62cf023305d660ba461a87941a9977fccd94  fixtures/v1/link.json
e7596d27ba8c43211d80894407b1c645d563ef1452205b7e4fe2649d98acae55  fixtures/v1/meta.json
648b99facd413f8ff7d783e89b680e8e8d818935d583b7034459f59d604a0a0f  fixtures/v1/projects.json
7a752b4a9e5e4880648289a7cf014d5a72eb6673ddda67c724072adf49455b5f  fixtures/v1/review.json
35611dda3c6a1477c5d6adc49e1eeb72632e3af32305a175bc31a41410fa16a6  fixtures/v1/revisions.json
3dd5d75671e7a158c3077609aa813dc49c6de00ca93514b6b507d4cbcc081913  fixtures/v1/timeline.json
7adabe91cbd4f28eff19905682bab5a0a3f721648d42f5af2241db97f2a74751  fixtures/v1/workstream.md
dad5080d6ee51d2990735bb45862a8cb498a8446f6da9ac6adda68043dcda2e7  desktop-app.md
```
