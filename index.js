/**
 * graphics — raster codecs plus graphics file formats.
 *
 * Native engine in `./native/graphics.nim`, grouped here into
 * namespaces. The loader resolves `./native/graphics` to the
 * platform prebuilt (`native/graphics.<os>-<arch>.addon`).
 *
 * - `image`: stateless raster ops (info/decode/encode/convert).
 *   Pixel buffers are 8-bit RGBA on the way out; RGB/RGBA/gray on
 *   the way in (channels inferred from the byte length). Bytes cross
 *   as Uint8Array; `data` also accepts strings (UTF-8 bytes).
 * - `psd`: handle-based Photoshop access. `open()`/`openBytes()` are
 *   sync-only and return a `PsdDoc` instance; every other method has
 *   an async plain twin and a `Sync`-suffixed inline twin.
 * - `ai` / `aep` / `svg`: stateless file summaries. Each has a
 *   `*File(path)` twin (reads from disk) and a `*Bytes(data)` twin
 *   (Uint8Array|string), both in async + Sync flavors.
 *
 * Scalar type checking lives at the native boundary (wrong types
 * throw TypeError), so this file only adapts shapes.
 *
 * @example
 * const { image, psd } = require("pkg/graphics");
 * const meta = await image.info(bytes); // {format, mime, width, height}
 * const doc = psd.open("poster.psd");
 * const png = await doc.composite("png");
 * doc.closeSync();
 */
const native = require("./native/graphics");

function optsOf(opts) {
  return opts === undefined ? undefined : opts;
}

function u8Of(data, what) {
  if (typeof data === "string" || data instanceof Uint8Array) return data;
  throw new TypeError(`${what}: data must be a Uint8Array or string`);
}

// -- image ---------------------------------------------------------

const image = {
  async info(data) {
    return native.imageInfo(u8Of(data, "info"));
  },
  infoSync(data) {
    return native.imageInfo(u8Of(data, "info"));
  },
  async decode(data) {
    return native.imageDecode(u8Of(data, "decode"));
  },
  decodeSync(data) {
    return native.imageDecode(u8Of(data, "decode"));
  },
  async encode(data, width, height, format = "png", opts) {
    return native.imageEncode(
      u8Of(data, "encode"),
      width,
      height,
      format,
      optsOf(opts),
    );
  },
  encodeSync(data, width, height, format = "png", opts) {
    return native.imageEncode(
      u8Of(data, "encode"),
      width,
      height,
      format,
      optsOf(opts),
    );
  },
  async convert(data, format = "png", opts) {
    return native.imageConvert(u8Of(data, "convert"), format, optsOf(opts));
  },
  convertSync(data, format = "png", opts) {
    return native.imageConvert(u8Of(data, "convert"), format, optsOf(opts));
  },
};

// -- psd -----------------------------------------------------------

class PsdDoc {
  constructor(handle) {
    this._h = handle;
  }
  async info() {
    return native.psdInfo(this._h);
  }
  infoSync() {
    return native.psdInfo(this._h);
  }
  async layers() {
    return native.psdLayers(this._h);
  }
  layersSync() {
    return native.psdLayers(this._h);
  }
  async composite(format = "png", opts) {
    return native.psdComposite(this._h, format, optsOf(opts));
  }
  compositeSync(format = "png", opts) {
    return native.psdComposite(this._h, format, optsOf(opts));
  }
  async close() {
    return native.psdClose(this._h);
  }
  closeSync() {
    return native.psdClose(this._h);
  }
}

const psd = {
  open(path) {
    return new PsdDoc(native.psdOpen(path));
  },
  openBytes(data) {
    return new PsdDoc(native.psdOpenBytes(u8Of(data, "openBytes")));
  },
};

// -- ai ------------------------------------------------------------

const ai = {
  async infoFile(path) {
    return native.aiInfoFile(path);
  },
  infoFileSync(path) {
    return native.aiInfoFile(path);
  },
  async infoBytes(data) {
    return native.aiInfoBytes(u8Of(data, "infoBytes"));
  },
  infoBytesSync(data) {
    return native.aiInfoBytes(u8Of(data, "infoBytes"));
  },
  async vectors(data) {
    return native.aiVectorsBytes(u8Of(data, "vectors"));
  },
  vectorsSync(data) {
    return native.aiVectorsBytes(u8Of(data, "vectors"));
  },
  async toSvg(data) {
    return native.aiToSvgBytes(u8Of(data, "toSvg"));
  },
  toSvgSync(data) {
    return native.aiToSvgBytes(u8Of(data, "toSvg"));
  },
};

// -- aep -----------------------------------------------------------

const aep = {
  async infoFile(path) {
    return native.aepInfoFile(path);
  },
  infoFileSync(path) {
    return native.aepInfoFile(path);
  },
  async infoBytes(data) {
    return native.aepInfoBytes(u8Of(data, "infoBytes"));
  },
  infoBytesSync(data) {
    return native.aepInfoBytes(u8Of(data, "infoBytes"));
  },
};

// -- svg -----------------------------------------------------------

const svg = {
  async infoFile(path) {
    return native.svgInfoFile(path);
  },
  infoFileSync(path) {
    return native.svgInfoFile(path);
  },
  async infoBytes(data) {
    return native.svgInfoBytes(u8Of(data, "infoBytes"));
  },
  infoBytesSync(data) {
    return native.svgInfoBytes(u8Of(data, "infoBytes"));
  },
};

module.exports = { image, psd, ai, aep, svg };
module.exports.version = native.version;
