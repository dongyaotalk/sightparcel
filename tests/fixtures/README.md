# Original test patterns

The [generator](generate.py), [specification](patterns.json) and generated patterns are original SightParcel work under the [MIT license](../../LICENSE). No downloaded images, fonts, models, personal screens or reference-project assets are involved.

From the checkout root, run this twice with a system temporary directory outside the checkout.

```sh
python3 tests/fixtures/generate.py
python3 tests/fixtures/generate.py
python3 -m unittest discover -s scripts/tests -p test_generate_fixtures.py
```

Each invocation prints a new private temporary directory containing seven PNGs and `manifest.json`. The caller owns cleanup. The manifest records the exact spec, seed, runtime versions, lengths, encoded SHA-256 and SHA-256 over top-to-bottom tightly packed RGBA8 without PNG filter bytes. No paths or timestamps enter the manifest. Do not commit output.

## What to check

- For 1920×1080 and 3840×2160, view the appropriate grid at 1:1. Eight RGB bars have white one-pixel rules every 32 pixels. Hold frame 0 for a static run. Alternate frames 0 and 1 at a recorded cadence for changing content. Check the black/white upper-left marker and record the expected frame externally. A two-state marker alone cannot establish cross-display synchronization.
- The gradient covers all 256 alpha values, with zero RGB at zero alpha. Compare raw source bytes before compositing. A screenshot of the composited image needs a known background and a separate expected result.
- For the 160×96 simulated source at desktop origin (−160, −48), a clockwise turn maps local (u,v) to (95−v,u). The 96×160 portrait encodes u and v in red and green. This exercises coordinate math without moving a real display.
- The 256×4096 strip repeats every 64 rows, with distinctive rows at multiples of 509. Expect multiple possible overlaps inside a repeated band. Test rejection or disambiguation using the distinctive rows.

## Reproduction record

Seed `20261229`. Two runs with Python 3.12.6 and zlib 1.2.12 produced identical files including the manifest. Python 3.14.11 with zlib 1.2.12 reproduced the pixel digests. Compare decoded pixels across environments. Compressed bytes can differ with zlib. The independent test reader checks chunk order, CRCs, dimensions, filter zero, pixel samples and the fixed digests. It handles only these synthetic files.

| Image | RGBA SHA-256 | PNG SHA-256 on Python 3.12.6 |
| --- | --- | --- |
| `gradient.png` | `b00bb4cdfcfde29bd782249b65d75e80e430f08425236fa81d37b04c3fca5881` | `3f6c14438b7249c4281c80a9fc86880effeebd9028b4fbaf334f4903e06c5cab` |
| `grid-1080p-0.png` | `0495395a3a1b7f57c819f79aa59102c3f835bcca0845f279ce5213cf55e2384f` | `6aa3fd33b7e33e7890489944a4f435531d2dbbeb2473754095fa7e011561cb0f` |
| `grid-1080p-1.png` | `dc32e9b582bb9ad8b8f2db1ebf3f4fcbc6948287b58b41e5430d53f485999395` | `52fca2b9fcb5599e75bee70ba609b2092b29396acccf92b3c095cb9f3f6d409c` |
| `grid-4k-0.png` | `c020a60d990c6836d3564db0a3ecee68f5433c06b1b3150a99b59d04d6b45b10` | `1d7e3d0d71f39c678ef11014cc624bddafe07197c017b890ee4f02ab1bf366c6` |
| `grid-4k-1.png` | `9b9d036a27ebdf7d1e6910f3d1c96d4a5c9b47896a0add5363c83efe00b8312b` | `51b93294084e472559b75d4917e16339a7a77134ea6b432c26ded818fac662e9` |
| `portrait.png` | `4d73255fdd03025e87f86ba3bc04b78a5d703510adf522b12dc03319aab5cbab` | `540745fefad26824ce36912e9e7459ae515b3eec446272a24544af568b21334b` |
| `repeated-rows.png` | `8dea17a7c78ccf76f3e0d7f2208a8684e39bfef57dd7e4f3b50388f900eac4ec` | `821acc4f938c17a045467e82e2532bff3bd917ef43173149cc43a1885ce0a2ff` |
