const { test, expect } = require("std/test");
const { image } = require("../index.js");

// 2x2 RGBA: red, green, blue, white.
function rgbaFixture() {
  return new Uint8Array([
    255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 255,
  ]);
}

test("png round-trips pixels losslessly", async () => {
  const png = await image.encode(rgbaFixture(), 2, 2, "png");
  expect(png instanceof Uint8Array).toBe(true);
  expect(png.length > 0).toBe(true);
  const meta = await image.info(png);
  expect(meta.format).toBe("png");
  expect(meta.mime).toBe("image/png");
  expect(meta.width).toBe(2);
  expect(meta.height).toBe(2);
  const dec = await image.decode(png);
  expect(dec.width).toBe(2);
  expect(dec.height).toBe(2);
  expect(dec.channels).toBe(4);
  expect(Array.from(dec.data)).toEqual(Array.from(rgbaFixture()));
});

test("sync twins match async", () => {
  const png = image.encodeSync(rgbaFixture(), 2, 2, "png");
  const meta = image.infoSync(png);
  expect(meta.format).toBe("png");
  expect(meta.width).toBe(2);
  const dec = image.decodeSync(png);
  expect(Array.from(dec.data)).toEqual(Array.from(rgbaFixture()));
});

test("convert reaches jpeg, webp, bmp, tga, tiff, pnm, qoi, ico", async () => {
  const png = await image.encode(rgbaFixture(), 2, 2, "png");
  for (const fmt of ["jpeg", "webp", "bmp", "tga", "tiff", "pnm", "qoi"]) {
    const out = await image.convert(png, fmt);
    expect(out instanceof Uint8Array).toBe(true);
    expect(out.length > 0).toBe(true);
    const meta = await image.info(out);
    expect(meta.width).toBe(2);
    expect(meta.height).toBe(2);
  }
  const ico = await image.convert(png, "ico");
  expect(ico.length > 0).toBe(true);
});

test("lossy jpeg/webp honor quality", async () => {
  const png = await image.encode(rgbaFixture(), 2, 2, "png");
  const hi = await image.convert(png, "jpeg", { quality: 95 });
  const lo = await image.convert(png, "jpeg", { quality: 10 });
  expect(hi.length > 0).toBe(true);
  expect(lo.length > 0).toBe(true);
  const webpLossy = await image.convert(png, "webp", { quality: 50 });
  expect(webpLossy.length > 0).toBe(true);
  const webpLossless = await image.convert(png, "webp", { lossless: true });
  const dec = await image.decode(webpLossless);
  expect(Array.from(dec.data)).toEqual(Array.from(rgbaFixture()));
});

test("rgb and gray inputs infer channels", async () => {
  const rgb = new Uint8Array([255, 0, 0, 0, 255, 0, 0, 0, 255, 255, 255, 0]);
  const png = await image.encode(rgb, 2, 2, "png");
  const dec = await image.decode(png);
  expect(dec.channels).toBe(4);
  expect(dec.data[0]).toBe(255);
  expect(dec.data[3]).toBe(255);
  const gray = new Uint8Array([0, 85, 170, 255]);
  const gpng = await image.encode(gray, 2, 2, "png");
  const gdec = await image.decode(gpng);
  expect(gdec.data[0]).toBe(0);
  expect(gdec.data[4]).toBe(85);
});

test("bad shapes throw", async () => {
  let typeErr = null;
  try {
    await image.info(42);
  } catch (e) {
    typeErr = e;
  }
  expect(typeErr instanceof TypeError).toBe(true);

  let lenErr = null;
  try {
    await image.encode(new Uint8Array([1, 2, 3]), 2, 2, "png");
  } catch (e) {
    lenErr = e;
  }
  expect(lenErr !== null).toBe(true);

  let fmtErr = null;
  try {
    await image.convert(await image.encode(rgbaFixture(), 2, 2), "heif");
  } catch (e) {
    fmtErr = e;
  }
  expect(fmtErr !== null).toBe(true);

  let emptyErr = null;
  try {
    await image.info(new Uint8Array([]));
  } catch (e) {
    emptyErr = e;
  }
  expect(emptyErr !== null).toBe(true);
});
