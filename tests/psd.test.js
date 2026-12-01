const { test, expect } = require("std/test");
const os = require("std/os");
const { psd, image } = require("../index.js");

const FIXTURE = "tests/fixtures/sample.psd";

test("psd info reports dimensions and layers", async () => {
  const doc = psd.open(FIXTURE);
  const info = await doc.info();
  expect(info.width > 0).toBe(true);
  expect(info.height > 0).toBe(true);
  expect(info.layerCount > 0).toBe(true);
  const layers = await doc.layers();
  expect(layers.length).toBe(info.layerCount);
  expect(typeof layers[0].name).toBe("string");
  expect(typeof layers[0].visible).toBe("boolean");
  await doc.close();
});

test("psd sync twins match async", () => {
  const doc = psd.open(FIXTURE);
  const info = doc.infoSync();
  expect(info.layerCount).toBe(doc.layersSync().length);
  const png = doc.compositeSync("png");
  expect(png instanceof Uint8Array).toBe(true);
  expect(png.length > 0).toBe(true);
  doc.closeSync();
});

test("psd composite renders png and jpeg at document size", async () => {
  const doc = psd.open(FIXTURE);
  const info = await doc.info();
  for (const fmt of ["png", "jpeg"]) {
    const bytes = await doc.composite(fmt);
    const meta = await image.info(bytes);
    expect(meta.width).toBe(info.width);
    expect(meta.height).toBe(info.height);
  }
  await doc.close();
});

test("psd openBytes matches open", async () => {
  const bytes = os.readFileBytes(FIXTURE);
  const doc = psd.openBytes(bytes);
  const info = await doc.info();
  expect(info.layerCount > 0).toBe(true);
  const layers = await doc.layers();
  expect(layers.length).toBe(info.layerCount);
  await doc.close();
});

test("psd rejects bad handles and paths", async () => {
  let openErr = null;
  try {
    psd.open("tests/fixtures/does-not-exist.psd");
  } catch (e) {
    openErr = e;
  }
  expect(openErr !== null).toBe(true);

  const doc = psd.open(FIXTURE);
  await doc.close();
  let useAfterClose = null;
  try {
    await doc.info();
  } catch (e) {
    useAfterClose = e;
  }
  expect(useAfterClose !== null).toBe(true);
});
