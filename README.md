<p align="center">
  <img src="https://github.com/getcarne/carne/blob/main/.github/carne_logo.png" alt="Carne Logo" width="140px" height="140px"><br>
  image and graphics file formats for <a href="https://github.com/getcarne/carne">Carne</a> packages<br>
  Raster codecs (PNG, JPEG, WebP, BMP, TIFF, TGA, PNM, QOI, GIF, ICO) plus<br>
  PSD, AI, AEP and SVG: one hybrid package (Nim addon + JS wrapper)
</p>

<p align="center">
  <img src="https://github.com/getcarne/graphics/workflows/test/badge.svg" alt="Github Actions">
</p>

## Install

```bash
carne pkg install graphics
```

Or link a checkout while developing:

```bash
carne pkg develop /path/to/graphics
```

## Usage

```js
const { image, psd, ai, aep, svg } = require("pkg/graphics");

// Raster: decode anything, re-encode anywhere.
const meta = await image.info(bytes); // {format, mime, width, height}
const px = await image.decode(pngBytes); // {width, height, channels: 4, data}
const jpg = await image.convert(pngBytes, "jpeg", { quality: 80 });

// Photoshop: open once, render the composited stack.
const doc = psd.open("poster.psd");
const layers = await doc.layers(); // [{index, name, visible}]
const preview = await doc.composite("png"); // rendered, document-sized
doc.closeSync();

// Print/vector/project summaries.
const art = await ai.infoFile("artwork.ai"); // {kind, artboards, count, …}
const proj = await aep.infoFile("intro.aep"); // {comps, footage, …}
const vec = await svg.infoBytes('<svg …>…</svg>');
```

Every data method comes in two flavors: the plain method is async
and the `Sync`-suffixed twin runs inline. `psd.open()` / `openBytes()`
are sync-only; handles close with `close()` / `closeSync()`.

## API

### `image` (stateless, pure-Nim `image` package)

| fn | in | out |
|---|---|---|
| `info(data)` | Uint8Array\|string | `{format, mime, width, height}` |
| `decode(data)` | Uint8Array\|string | `{width, height, channels: 4, data: Uint8Array}` (RGBA8) |
| `encode(data, w, h[, format, opts])` | raw 8-bit pixels | Uint8Array |
| `convert(data[, format, opts])` | any supported format | Uint8Array |

`encode` infers channels from the byte length (`w*h` gray,
`w*h*2` gray+alpha, `w*h*3` rgb, `w*h*4` rgba). Output `format` is one
of `png` (default), `jpeg`, `webp`, `bmp`, `tga`, `tiff`, `pnm`, `qoi`,
`ico`. `opts`: `{quality: 1–100, lossless: bool (webp), subsample:
bool (jpeg), optimize: bool (jpeg)}`. Decoding covers every format the
upstream package reads (first frame wins for animated/multi-image);
encoding beyond this table throws loudly instead of guessing.

### `psd` (handle-based, `opengraphics`)

`open(path)` / `openBytes(data)` → `PsdDoc`. Methods: `info()` →
`{width, height, layerCount, hasComposite}`; `layers()` →
`[{index, name, visible}]`; `composite([format[, opts]])` →
Uint8Array (`png` default, also `jpeg`, `webp`; rendered from the full
layer stack, not the stored preview); `close()`.

### `ai` / `aep` / `svg` (stateless summaries)

- `ai.infoFile(path)` / `ai.infoBytes(data)` →
  `{kind, pdfVersion, artboards: [{index, width, height}], count,
  hasPrivateData}`. `ai.vectors(data)` → per-layer node counts plus
  upstream `warnings`; `ai.toSvg(data)` → SVG string.
- `aep.infoFile(path)` / `aep.infoBytes(data)` → `{formType,
  itemCount, comps: [{id, name, width, height, layers}], footage}`.
- `svg.infoFile(path)` / `svg.infoBytes(data)` → `{artboards, layers,
  nodeCount, warnings}`.

Vector results are summaries, not geometry: anything the parsers
approximate is listed in `warnings`, never dropped silently.

## Tests

```bash
carne test
```

Fixtures live in `tests/fixtures/` (a small PSD, AEP and AI).
The native addon builds with `carne build` (also run by CI via the
shared `test-pkg` workflow). `image` resolves from the clue registry,
`opengraphics` floats on `nimbase/opengraphics` main via a git URL in
`graphics.nimble` until its first registry publish; `carne` itself and
any other checkout-only dep come from `clue develop` links.

## License

MIT.
