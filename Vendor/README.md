# Vendored contract — aglog Desktop API spec + conformance fixtures

**Source of truth:** the [`aglog` core repository](https://github.com/queernix/aglog)
(AGPL-3.0; wire contract + fixtures are copied, not linked — GPL-3.0 client repo, no build-time
dependence on the core repo).

| Item | Value |
|---|---|
| Pinned commit | `aglog` @ **d225d05** (`d225d05afc267beebf83d3a66686932152c290a8`) |
| Vendored from | `aglog:spec/desktop-app.md`, `aglog:spec/fixtures/v1/` (copied verbatim 2026-12-03) |
| Fixture count | 15 (14 JSON + 1 markdown golden) |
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
a1342cadce5ecd6feba88401dd36f1dee2ec46d31fbc347ae2cbb36dc48223f2  fixtures/v1/error-predicate-not-allowed.json
4dfcae6e70b56b9b180eae5d670923d9270a41f66c13c5d8d18b5d3d461e6bfc  fixtures/v1/error-unauthorized.json
05ee36caa80ba420e33e2ddd50325bd129528a629b1050f85a9693e5b8d0192c  fixtures/v1/graph-empty.json
563e7447cc94a10483d0ac39d1a7e32b5e3d11357005440d1a88b9a06ad5736c  fixtures/v1/graph.json
630085695834bfc32c0e6d17b85a62cf023305d660ba461a87941a9977fccd94  fixtures/v1/link.json
e7596d27ba8c43211d80894407b1c645d563ef1452205b7e4fe2649d98acae55  fixtures/v1/meta.json
fc89ca759ccfe5e0c4fbf0275b27dece0bf02200cfb0b3c4e2b127c5237dd819  fixtures/v1/projects.json
7a752b4a9e5e4880648289a7cf014d5a72eb6673ddda67c724072adf49455b5f  fixtures/v1/review.json
35611dda3c6a1477c5d6adc49e1eeb72632e3af32305a175bc31a41410fa16a6  fixtures/v1/revisions.json
dfa1071745ce6cb6a2cb1dd3fe97673f8f31fcae7089c2b1ed790c2ce9701bc5  fixtures/v1/timeline.json
7adabe91cbd4f28eff19905682bab5a0a3f721648d42f5af2241db97f2a74751  fixtures/v1/workstream.md
3a7da15476d41c96d293165c1893e54c35fbdc67d43fa1afc2fdfef35155f229  desktop-app.md
```
