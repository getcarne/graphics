# graphics native addon: raster codecs plus graphics file formats.
#
# Two layers in one library, following the flatdb hybrid shape (flat
# native fns grouped into namespaces by index.js):
#
# - image: stateless raster ops over the pure-Nim `image` package
#   (decode any format, normalize to RGBA8, re-encode, convert).
#   Bytes cross as Uint8Array (in) / Uint8Array (out); metadata
#   crosses as JSON. Pixel buffers are always 8-bit RGBA on the way
#   out, RGB/RGBA/gray accepted on the way in (inferred from length).
# - psd: handle-based Adobe Photoshop access over `opengraphics`
#   (open once, query info/layers, render the composite, close).
#   Uses openPsdRead/readPsdBytes (heap, never mmap: a truncated file
#   must raise, not SIGBUS).
# - ai/aep/svg: stateless summaries over `opengraphics` (+ openparser
#   for SVG): detect + artboards, project inventory, vector stats, and
#   AI-vector to SVG export.
#
# All failures throw with the `fn:` prefix like std modules.

import std/[json, locks, sequtils, strutils, tables]

import carne/api/addon

import image/format
import image/dynamic
import image/buffer
import image/color
import image/error
import image/convert
import image/reader
import image/codecs/png
import image/codecs/jpeg
import image/codecs/webp
import image/codecs/bmp
import image/codecs/tga
import image/codecs/tiff
import image/codecs/pnm
import image/codecs/qoi
import image/codecs/ico
import opengraphics/psd/document
import opengraphics/psd/render
import opengraphics/ai/document as aidocument
import opengraphics/ai/content as aicontent
import opengraphics/aep/document as aepdocument
import opengraphics/vector/svg as vecsvg
import opengraphics/vector/svgexport as vecexport
import openparser/svg as svgparser

# -- registries ------------------------------------------------------

var gfxLock: Lock
var gfxLockState = 0

proc ensureGfxLock() =
  if gfxLockState != 2:
    if gfxLockState == 0:
      gfxLockState = 1
      initLock(gfxLock)
      gfxLockState = 2
    else:
      while gfxLockState != 2:
        cpuRelax()

var psdReg: Table[int, Document]
var nextGfxId = 1

proc takeGfxId(): int =
  result = nextGfxId
  inc nextGfxId

proc psdOf(h: int, fname: string): Document =
  if not psdReg.hasKey(h):
    raise newException(CatchableError, fname & ": unknown psd handle " & $h)
  psdReg[h]

# -- helpers ----------------------------------------------------------

proc bytesOf(data: string): seq[uint8] =
  result = newSeq[uint8](data.len)
  if data.len > 0:
    copyMem(addr result[0], unsafeAddr data[0], data.len)

proc strOfBytes(data: seq[uint8]): string =
  result = newString(data.len)
  if data.len > 0:
    copyMem(addr result[0], unsafeAddr data[0], data.len)

proc optStr(v: NimValue, key, dflt: string): string =
  let f = v.getOpt(key, NimValue(kind: nvkString, s: dflt))
  case f.kind
  of nvkString: f.s
  of nvkNull, nvkUndefined: dflt
  else: raise newException(CatchableError,
    "option \"" & key & "\" must be a string")

proc optInt(v: NimValue, key: string, dflt: int): int =
  let f = v.getOpt(key, NimValue(kind: nvkInt, i: dflt.int64))
  case f.kind
  of nvkInt: int(f.i)
  of nvkFloat: int(f.f)
  of nvkNull, nvkUndefined: dflt
  else: raise newException(CatchableError,
    "option \"" & key & "\" must be an integer")

proc optBool(v: NimValue, key: string, dflt: bool): bool =
  let f = v.getOpt(key, NimValue(kind: nvkBool, b: dflt))
  case f.kind
  of nvkBool: f.b
  of nvkNull, nvkUndefined: dflt
  else: raise newException(CatchableError,
    "option \"" & key & "\" must be a boolean")

proc fmtName(f: ImageFormat): string =
  case f
  of fmtPng: "png"
  of fmtJpeg: "jpeg"
  of fmtGif: "gif"
  of fmtWebP: "webp"
  of fmtPnm: "pnm"
  of fmtTiff: "tiff"
  of fmtTga: "tga"
  of fmtBmp: "bmp"
  of fmtIco: "ico"
  of fmtHdr: "hdr"
  of fmtOpenExr: "exr"
  of fmtFarbfeld: "farbfeld"
  of fmtAvif: "avif"
  of fmtQoi: "qoi"
  of fmtHeif: "heif"
  of fmtJp2: "jp2"
  of fmtJxs: "jxs"

proc parseOutFormat(s, fname: string): string =
  ## Canonical output format name, or a loud throw.
  case s.strip().toLowerAscii()
  of "png": "png"
  of "jpg", "jpeg": "jpeg"
  of "webp": "webp"
  of "bmp": "bmp"
  of "tga": "tga"
  of "tif", "tiff": "tiff"
  of "pnm", "ppm", "pgm", "pbm", "pam": "pnm"
  of "qoi": "qoi"
  of "ico": "ico"
  else: raise newException(CatchableError, fname &
    ": unsupported output format \"" & s &
    "\" (want png, jpeg, webp, bmp, tga, tiff, pnm, qoi or ico)")

proc dynamicOfPixels(data: string, w, h: int,
    fname: string): DynamicImage =
  ## Raw 8-bit pixels to a RGBA DynamicImage. Channels are inferred
  ## from the byte length (4 rgba, 3 rgb, 2 gray+alpha, 1 gray).
  if w <= 0 or h <= 0:
    raise newException(CatchableError,
      fname & ": width and height must be positive")
  let n = w * h
  var px = newSeq[color.Rgba[uint8]](n)
  if data.len == n * 4:
    for i in 0 ..< n:
      px[i] = color.Rgba[uint8](data: [byte(data[4 * i]), byte(data[4 * i + 1]),
        byte(data[4 * i + 2]), byte(data[4 * i + 3])])
  elif data.len == n * 3:
    for i in 0 ..< n:
      px[i] = color.Rgba[uint8](data: [byte(data[3 * i]), byte(data[3 * i + 1]),
        byte(data[3 * i + 2]), 255'u8])
  elif data.len == n * 2:
    for i in 0 ..< n:
      let g = byte(data[2 * i])
      px[i] = color.Rgba[uint8](data: [g, g, g, byte(data[2 * i + 1])])
  elif data.len == n:
    for i in 0 ..< n:
      let g = byte(data[i])
      px[i] = color.Rgba[uint8](data: [g, g, g, 255'u8])
  else:
    raise newException(CatchableError, fname &
      ": pixel data is " & $data.len & " bytes, want " & $n &
      " (gray), " & $(n * 2) & " (gray+alpha), " & $(n * 3) &
      " (rgb) or " & $(n * 4) & " (rgba) for " & $w & "x" & $h)
  let r = fromRaw(uint32(w), uint32(h), move(px))
  if not r.ok:
    raise newException(CatchableError,
      fname & ": pixel size mismatch for " & $w & "x" & $h)
  DynamicImage(kind: dkRgba8, rgba8: r.img)

proc bufOfImage(img: ImageBuf): DynamicImage =
  ## PSD composite surface to an image DynamicImage.
  var px = newSeq[color.Rgba[uint8]](img.width * img.height)
  for i, p in img.data:
    px[i] = color.Rgba[uint8](data: [p.r, p.g, p.b, p.a])
  let r = fromRaw(uint32(img.width), uint32(img.height), move(px))
  if not r.ok:
    raise newException(CatchableError, "pixel size mismatch (" &
      $img.width & "x" & $img.height & ")")
  DynamicImage(kind: dkRgba8, rgba8: r.img)

proc encodeDynamic(img: DynamicImage, format: string, opts: NimValue,
    fname: string): string =
  ## A DynamicImage to encoded bytes (returned as a Nim string).
  let quality = optInt(opts, "quality", 90)
  if quality < 1 or quality > 100:
    raise newException(CatchableError,
      fname & ": option \"quality\" must be 1..100")
  let lossless = optBool(opts, "lossless", format == "png")
  let subsample = optBool(opts, "subsample", true)
  let optimize = optBool(opts, "optimize", false)
  case format
  of "png":
    let e = encodePng(img)
    if not e.ok:
      raise newException(CatchableError,
        fname & ": png encode failed (" & e.err.msg & ")")
    strOfBytes(e.value)
  of "jpeg":
    let e = encodeJpeg(img, quality, subsample, optimize)
    if not e.ok:
      raise newException(CatchableError,
        fname & ": jpeg encode failed (" & e.err.msg & ")")
    strOfBytes(e.value)
  of "webp":
    if lossless:
      let e = encodeWebp(img)
      if not e.ok:
        raise newException(CatchableError,
          fname & ": webp encode failed (" & e.err.msg & ")")
      strOfBytes(e.value)
    else:
      let e = encodeWebpLossy(img.toRgba8(), quality)
      if not e.ok:
        raise newException(CatchableError,
          fname & ": webp encode failed (" & e.err.msg & ")")
      strOfBytes(e.value)
  of "bmp":
    strOfBytes(encodeBmpRgba8(img.toRgba8()))
  of "tga":
    strOfBytes(encodeTgaRgba8(img.toRgba8()))
  of "tiff":
    let e = encodeTiff(img)
    if not e.ok:
      raise newException(CatchableError,
        fname & ": tiff encode failed (" & e.err.msg & ")")
    strOfBytes(e.value)
  of "pnm":
    strOfBytes(encodePnmRgb8(img.toRgb8()))
  of "qoi":
    strOfBytes(encodeQoi(img.toRgba8()))
  of "ico":
    let e = encodeIco(@[img])
    if not e.ok:
      raise newException(CatchableError,
        fname & ": ico encode failed (" & e.err.msg & ")")
    strOfBytes(e.value)
  else:
    raise newException(CatchableError,
      fname & ": unsupported output format \"" & format & "\"")

proc decodeToDynamic(data: string, fname: string): DynamicImage =
  if data.len == 0:
    raise newException(CatchableError, fname & ": empty input")
  let r = decodeImage(bytesOf(data))
  if not r.ok:
    raise newException(CatchableError, fname & ": " & r.err.msg)
  r.value

proc countVecNodes(nodes: seq[VecNode]): int =
  for n in nodes:
    inc result
    if n.kind == vnkGroup:
      result += countVecNodes(n.children)

proc totalVecNodes(layers: seq[VecLayer]): int =
  for l in layers:
    result += countVecNodes(l.children)

# -- addon ------------------------------------------------------------

newAddon("graphics", "0.1.0"):
  exportObject:
    property version = "0.1.0"

    # -- image ------------------------------------------------------
    registerFn imageInfo(data: JSValueRef):
      ## imageInfo(data) -> {format, mime, width, height} (data: Uint8Array|string)
      const fname = "imageInfo"
      var bytes = ""
      if not readBytesParam(ctx, data, fname, "data", docBlock,
          exception, bytes):
        return nil
      try:
        let dyn = decodeToDynamic(bytes, fname)
        let (found, fmt) = guessFormat(bytesOf(bytes))
        let (w, h) = dyn.dimensions()
        returnJson(ctx, %*{"format": (if found: fmtName(fmt) else: "unknown"),
          "mime": (if found: toMimeType(fmt) else: "application/octet-stream"),
          "width": int(w), "height": int(h)}, fname, exception)
      except CatchableError as e:
        throwError(ctx, fname & ": " & e.msg, exception)
        nil

    registerFn imageDecode(data: JSValueRef):
      ## imageDecode(data) -> {width, height, channels, data} (rgba Uint8Array)
      const fname = "imageDecode"
      var bytes = ""
      if not readBytesParam(ctx, data, fname, "data", docBlock,
          exception, bytes):
        return nil
      try:
        let rgba = normalizeToRgba8(decodeToDynamic(bytes, fname))
        if not rgba.ok:
          raise newException(CatchableError, rgba.err.msg)
        let img = rgba.value
        var raw = newString(img.pixels.len * 4)
        for i, p in img.pixels:
          raw[4 * i] = char(p.data[0])
          raw[4 * i + 1] = char(p.data[1])
          raw[4 * i + 2] = char(p.data[2])
          raw[4 * i + 3] = char(p.data[3])
        let obj = newObject(ctx)
        if not setPropChecked(ctx, obj, "width", toJS(ctx, int(img.width)),
            fname, exception):
          return nil
        if not setPropChecked(ctx, obj, "height",
            toJS(ctx, int(img.height)), fname, exception):
          return nil
        if not setPropChecked(ctx, obj, "channels", toJS(ctx, 4),
            fname, exception):
          return nil
        var ex: JSValueRef = nil
        let arr = toJSUint8Copy(ctx, raw, fname, exception)
        if arr == nil:
          return nil
        setProp(ctx, obj, "data", arr, addr ex)
        if ex != nil:
          throwError(ctx, fname & ": could not convert result to JS",
            exception)
          return nil
        obj
      except CatchableError as e:
        throwError(ctx, fname & ": " & e.msg, exception)
        nil

    registerFn imageEncode(data: JSValueRef, width: int, height: int,
        format: default(string, "png"), opts ?: NimValue):
      ## imageEncode(data, width, height [, format, opts]) -> Uint8Array
      const fname = "imageEncode"
      var bytes = ""
      if not readBytesParam(ctx, data, fname, "data", docBlock,
          exception, bytes):
        return nil
      try:
        let fmt = parseOutFormat(format, fname)
        let img = dynamicOfPixels(bytes, int(width), int(height), fname)
        toJSUint8Copy(ctx, encodeDynamic(img, fmt, opts, fname), fname,
          exception)
      except CatchableError as e:
        throwError(ctx, fname & ": " & e.msg, exception)
        nil

    registerFn imageConvert(data: JSValueRef,
        format: default(string, "png"), opts ?: NimValue):
      ## imageConvert(data [, format, opts]) -> Uint8Array (first frame wins)
      const fname = "imageConvert"
      var bytes = ""
      if not readBytesParam(ctx, data, fname, "data", docBlock,
          exception, bytes):
        return nil
      try:
        let fmt = parseOutFormat(format, fname)
        toJSUint8Copy(ctx,
          encodeDynamic(decodeToDynamic(bytes, fname), fmt, opts, fname),
          fname, exception)
      except CatchableError as e:
        throwError(ctx, fname & ": " & e.msg, exception)
        nil

    # -- psd --------------------------------------------------------
    registerFn psdOpen(path: string):
      ## psdOpen(path) -> handle int
      const fname = "psdOpen"
      try:
        ensureGfxLock()
        let doc = openPsdRead(path)
        acquire(gfxLock)
        try:
          let id = takeGfxId()
          psdReg[id] = doc
          return toJS(ctx, id)
        finally:
          release(gfxLock)
      except CatchableError as e:
        throwError(ctx, fname & ": " & e.msg, exception)
        nil

    registerFn psdOpenBytes(data: JSValueRef):
      ## psdOpenBytes(data) -> handle int
      const fname = "psdOpenBytes"
      var bytes = ""
      if not readBytesParam(ctx, data, fname, "data", docBlock,
          exception, bytes):
        return nil
      try:
        ensureGfxLock()
        let doc = readPsdBytes(bytes)
        acquire(gfxLock)
        try:
          let id = takeGfxId()
          psdReg[id] = doc
          return toJS(ctx, id)
        finally:
          release(gfxLock)
      except CatchableError as e:
        throwError(ctx, fname & ": " & e.msg, exception)
        nil

    registerFn psdInfo(h: int):
      ## psdInfo(handle) -> {width, height, layerCount, hasComposite}
      const fname = "psdInfo"
      try:
        ensureGfxLock()
        var node: JsonNode
        acquire(gfxLock)
        try:
          let d = psdOf(h, fname)
          node = %*{"width": d.width, "height": d.height,
            "layerCount": d.layerCount, "hasComposite": d.hasComposite}
        finally:
          release(gfxLock)
        returnJson(ctx, node, fname, exception)
      except CatchableError as e:
        throwError(ctx, fname & ": " & e.msg, exception)
        nil

    registerFn psdLayers(h: int):
      ## psdLayers(handle) -> [{index, name, visible}]
      const fname = "psdLayers"
      try:
        ensureGfxLock()
        var arr = newJArray()
        acquire(gfxLock)
        try:
          let d = psdOf(h, fname)
          var i = 0
          for l in d.layers():
            arr.add(%*{"index": i, "name": l.name(),
              "visible": l.isVisible()})
            inc i
        finally:
          release(gfxLock)
        returnJson(ctx, arr, fname, exception)
      except CatchableError as e:
        throwError(ctx, fname & ": " & e.msg, exception)
        nil

    registerFn psdComposite(h: int, format: default(string, "png"),
        opts ?: NimValue):
      ## psdComposite(handle [, format, opts]) -> Uint8Array (rendered stack)
      const fname = "psdComposite"
      try:
        ensureGfxLock()
        var img: ImageBuf
        acquire(gfxLock)
        try:
          img = renderDocument(psdOf(h, fname))
        finally:
          release(gfxLock)
        if img.isEmpty():
          raise newException(CatchableError, "nothing to render")
        let fmt = parseOutFormat(format, fname)
        if fmt notin ["png", "jpeg", "webp"]:
          raise newException(CatchableError, fname &
            ": composite format must be png, jpeg or webp, got \"" &
            fmt & "\"")
        toJSUint8Copy(ctx,
          encodeDynamic(bufOfImage(img), fmt, opts, fname), fname,
          exception)
      except CatchableError as e:
        throwError(ctx, fname & ": " & e.msg, exception)
        nil

    registerFn psdClose(h: int):
      ## psdClose(handle)
      const fname = "psdClose"
      try:
        ensureGfxLock()
        acquire(gfxLock)
        try:
          discard psdOf(h, fname)
          psdReg.del(h)
        finally:
          release(gfxLock)
        JSValueMakeUndefined(ctx)
      except CatchableError as e:
        throwError(ctx, fname & ": " & e.msg, exception)
        nil

    # -- ai ---------------------------------------------------------
    registerFn aiInfoFile(path: string):
      ## aiInfoFile(path) -> {kind, pdfVersion, artboards, count, hasPrivateData}
      const fname = "aiInfoFile"
      try:
        let doc = aidocument.readAiBytes(readFile(path))
        var arts = newJArray()
        for a in doc.artboards:
          arts.add(%*{"index": a.index, "width": a.width,
            "height": a.height})
        returnJson(ctx, %*{"kind": $doc.kind,
          "pdfVersion": doc.pdfVersion, "artboards": arts,
          "count": doc.artboardCount(), "hasPrivateData": doc.hasPrivateData},
          fname, exception)
      except CatchableError as e:
        throwError(ctx, fname & ": " & e.msg, exception)
        nil

    registerFn aiInfoBytes(data: JSValueRef):
      ## aiInfoBytes(data) -> {kind, pdfVersion, artboards, count, hasPrivateData}
      const fname = "aiInfoBytes"
      var bytes = ""
      if not readBytesParam(ctx, data, fname, "data", docBlock,
          exception, bytes):
        return nil
      try:
        let doc = aidocument.readAiBytes(bytes)
        var arts = newJArray()
        for a in doc.artboards:
          arts.add(%*{"index": a.index, "width": a.width,
            "height": a.height})
        returnJson(ctx, %*{"kind": $doc.kind,
          "pdfVersion": doc.pdfVersion, "artboards": arts,
          "count": doc.artboardCount(), "hasPrivateData": doc.hasPrivateData},
          fname, exception)
      except CatchableError as e:
        throwError(ctx, fname & ": " & e.msg, exception)
        nil

    registerFn aiVectorsBytes(data: JSValueRef):
      ## aiVectorsBytes(data) -> {artboards, layers, nodeCount, warnings}
      const fname = "aiVectorsBytes"
      var bytes = ""
      if not readBytesParam(ctx, data, fname, "data", docBlock,
          exception, bytes):
        return nil
      try:
        let vec = aicontent.readAiVectors(bytes)
        var layers = newJArray()
        for l in vec.layers:
          layers.add(%*{"name": l.name, "visible": l.visible,
            "children": countVecNodes(l.children)})
        returnJson(ctx, %*{"artboards": vec.artboards.len,
          "layers": layers, "nodeCount": totalVecNodes(vec.layers),
          "warnings": vec.warnings}, fname, exception)
      except CatchableError as e:
        throwError(ctx, fname & ": " & e.msg, exception)
        nil

    registerFn aiToSvgBytes(data: JSValueRef):
      ## aiToSvgBytes(data) -> svg string (approximations in warnings are baked in)
      const fname = "aiToSvgBytes"
      var bytes = ""
      if not readBytesParam(ctx, data, fname, "data", docBlock,
          exception, bytes):
        return nil
      try:
        var vec = aicontent.readAiVectors(bytes)
        var svg = vecexport.exportSvg(vec)
        toJS(ctx, svgparser.toSvg(svg))
      except CatchableError as e:
        throwError(ctx, fname & ": " & e.msg, exception)
        nil

    # -- aep --------------------------------------------------------
    registerFn aepInfoFile(path: string):
      ## aepInfoFile(path) -> {formType, itemCount, comps, footage}
      const fname = "aepInfoFile"
      try:
        let doc = aepdocument.openAep(path)
        var comps = newJArray()
        for c in doc.comps:
          var layers = newJArray()
          for l in c.layers:
            layers.add(%*{"id": int(l.id), "name": l.name,
              "kind": $l.kind})
          comps.add(%*{"id": int(c.info.id), "name": c.info.name,
            "width": c.info.width, "height": c.info.height,
            "layers": layers})
        var footage = newJArray()
        for f in doc.footage:
          footage.add(%*{"id": int(f.id), "name": f.name,
            "width": f.width, "height": f.height})
        returnJson(ctx, %*{"formType": doc.formType,
          "itemCount": doc.itemCount, "comps": comps,
          "footage": footage}, fname, exception)
      except CatchableError as e:
        throwError(ctx, fname & ": " & e.msg, exception)
        nil

    registerFn aepInfoBytes(data: JSValueRef):
      ## aepInfoBytes(data) -> {formType, itemCount, comps, footage}
      const fname = "aepInfoBytes"
      var bytes = ""
      if not readBytesParam(ctx, data, fname, "data", docBlock,
          exception, bytes):
        return nil
      try:
        let doc = aepdocument.readAepBytes(bytes)
        var comps = newJArray()
        for c in doc.comps:
          var layers = newJArray()
          for l in c.layers:
            layers.add(%*{"id": int(l.id), "name": l.name,
              "kind": $l.kind})
          comps.add(%*{"id": int(c.info.id), "name": c.info.name,
            "width": c.info.width, "height": c.info.height,
            "layers": layers})
        var footage = newJArray()
        for f in doc.footage:
          footage.add(%*{"id": int(f.id), "name": f.name,
            "width": f.width, "height": f.height})
        returnJson(ctx, %*{"formType": doc.formType,
          "itemCount": doc.itemCount, "comps": comps,
          "footage": footage}, fname, exception)
      except CatchableError as e:
        throwError(ctx, fname & ": " & e.msg, exception)
        nil

    # -- svg --------------------------------------------------------
    registerFn svgInfoFile(path: string):
      ## svgInfoFile(path) -> {artboards, layers, nodeCount, warnings}
      const fname = "svgInfoFile"
      try:
        let vec = vecsvg.importSvg(svgparser.parseSvgFile(path))
        var layers = newJArray()
        for l in vec.layers:
          layers.add(%*{"name": l.name, "visible": l.visible,
            "children": countVecNodes(l.children)})
        returnJson(ctx, %*{"artboards": vec.artboards.len,
          "layers": layers, "nodeCount": totalVecNodes(vec.layers),
          "warnings": vec.warnings}, fname, exception)
      except CatchableError as e:
        throwError(ctx, fname & ": " & e.msg, exception)
        nil

    registerFn svgInfoBytes(data: JSValueRef):
      ## svgInfoBytes(data) -> {artboards, layers, nodeCount, warnings}
      const fname = "svgInfoBytes"
      var bytes = ""
      if not readBytesParam(ctx, data, fname, "data", docBlock,
          exception, bytes):
        return nil
      try:
        let vec = vecsvg.importSvg(svgparser.parseSvg(bytes))
        var layers = newJArray()
        for l in vec.layers:
          layers.add(%*{"name": l.name, "visible": l.visible,
            "children": countVecNodes(l.children)})
        returnJson(ctx, %*{"artboards": vec.artboards.len,
          "layers": layers, "nodeCount": totalVecNodes(vec.layers),
          "warnings": vec.warnings}, fname, exception)
      except CatchableError as e:
        throwError(ctx, fname & ": " & e.msg, exception)
        nil
