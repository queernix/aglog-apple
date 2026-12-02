# Vendored contract — aglog Desktop API spec + conformance fixtures

**Source of truth:** the [`aglog` core repository](https://github.com/queernix/aglog)
(AGPL-3.0; wire contract + fixtures are copied, not linked — GPL-3.0 client repo, no build-time
dependence on the core repo).

| Item | Value |
|---|---|
| Pinned commit | `aglog` @ **aa67070** (`aa67070aec3adbff3895f248e5594560613cb8be`) |
| Vendored from | `aglog:spec/desktop-app.md`, `aglog:spec/fixtures/v1/` (copied verbatim 2026-12-02) |
| Fixture count | 14 (13 JSON + 1 markdown golden) |
| Protection upstream | the core repo's fixture drift tripwire fails its suite if server responses drift from these bytes |
| Protection here | every fixture-decoding test in `Tests/` decodes **only** the copies in `Vendor/aglog-spec/` |

Client tests resolve this directory relative to the test source file
(`Tests/FixtureLoader.swift` → `../../Vendor/aglog-spec/fixtures/v1`), so the vendored
copies are the single local conformance gate and nothing at build/test time touches the
core repository checkout.

**Bump procedure:** when the core repo's spec §8 changelog grows, re-copy
`spec/desktop-app.md` + `spec/fixtures/v1/` from the new pin, update the table above,
and update the checksums below (`shasum -a 256`).

## Checksum manifest (sha256)

```
7685ee664d71bf50fce97dbfb9d57991cad61e3d3466bd2a7d02a327c3bb9add  fixtures/v1/cluster.json
0f4af2f8517ecb58abaf2cb89c218fd4969498edbdf7f07e33dcb4c1022ca447  fixtures/v1/doc.json
0ca152d7ddba99e0bacef9981db210f1107b248f74b88004d064aae3c27654cb  fixtures/v1/error-bad-request.json
11cd803a302e317fdebe2eac7fd826c138c09a67b6e76499e9bda5b9ad9c67bf  fixtures/v1/error-not-found.json
a1342cadce5ecd6feba88401dd36f1dee2ec46d31fbc347ae2cbb36dc48223f2  fixtures/v1/error-predicate-not-allowed.json
4dfcae6e70b56b9b180eae5d670923d9270a41f66c13c5d8d18b5d3d461e6bfc  fixtures/v1/error-unauthorized.json
05ee36caa80ba420e33e2ddd50325bd129528a629b1050f85a9693e5b8d0192c  fixtures/v1/graph-empty.json
563e7447cc94a10483d0ac39d1a7e32b5e3d11357005440d1a88b9a06ad5736c  fixtures/v1/graph.json
630085695834bfc32c0e6d17b85a62cf023305d660ba461a87941a9977fccd94  fixtures/v1/link.json
11cf9db8abac05133698ed70dc061b6e2d81207fcdd38e820713ed7838b3a386  fixtures/v1/meta.json
fc89ca759ccfe5e0c4fbf0275b27dece0bf02200cfb0b3c4e2b127c5237dd819  fixtures/v1/projects.json
7a752b4a9e5e4880648289a7cf014d5a72eb6673ddda67c724072adf49455b5f  fixtures/v1/review.json
dfa1071745ce6cb6a2cb1dd3fe97673f8f31fcae7089c2b1ed790c2ce9701bc5  fixtures/v1/timeline.json
7adabe91cbd4f28eff19905682bab5a0a3f721648d42f5af2241db97f2a74751  fixtures/v1/workstream.md
b0505c6d1022200721b721f8b091bd5b93ec0d13e51692aad0850f1faebfa896  desktop-app.md
```
