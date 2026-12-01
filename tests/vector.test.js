const { test, expect } = require("std/test");
const os = require("std/os");
const { ai, aep, svg } = require("../index.js");

const AI_FIXTURE = "tests/fixtures/sample.ai";
const AEP_FIXTURE = "tests/fixtures/sample.aep";

test("ai info detects kind and artboards", async () => {
  const info = await ai.infoFile(AI_FIXTURE);
  expect(typeof info.kind).toBe("string");
  expect(info.count > 0).toBe(true);
  expect(info.artboards.length).toBe(info.count);
  expect(info.artboards[0].width > 0).toBe(true);
  const bytes = os.readFileBytes(AI_FIXTURE);
  const fromBytes = await ai.infoBytes(bytes);
  expect(fromBytes.kind).toBe(info.kind);
  expect(fromBytes.count).toBe(info.count);
});

test("ai vectors summarize layers and svg export parses", async () => {
  const bytes = os.readFileBytes(AI_FIXTURE);
  const vec = await ai.vectors(bytes);
  expect(vec.artboards > 0).toBe(true);
  expect(vec.layers.length > 0).toBe(true);
  expect(vec.nodeCount > 0).toBe(true);
  const text = await ai.toSvg(bytes);
  expect(typeof text).toBe("string");
  expect(text.includes("<svg")).toBe(true);
  const back = await svg.infoBytes(text);
  expect(back.layers.length > 0).toBe(true);
});

test("ai sync twins match async", () => {
  const info = ai.infoFileSync(AI_FIXTURE);
  expect(info.count).toBe(ai.infoBytesSync(os.readFileBytes(AI_FIXTURE)).count);
});

test("aep info lists comps and footage", async () => {
  const info = await aep.infoFile(AEP_FIXTURE);
  expect(typeof info.formType).toBe("string");
  expect(info.itemCount > 0).toBe(true);
  expect(info.comps.length > 0).toBe(true);
  expect(typeof info.comps[0].name).toBe("string");
  const fromBytes = await aep.infoBytes(os.readFileBytes(AEP_FIXTURE));
  expect(fromBytes.itemCount).toBe(info.itemCount);
  expect(fromBytes.comps.length).toBe(info.comps.length);
});

test("svg info parses inline documents", async () => {
  const doc = `<svg xmlns="http://www.w3.org/2000/svg" width="100" height="50">` +
    `<rect x="10" y="10" width="80" height="30" fill="red"/></svg>`;
  const info = await svg.infoBytes(doc);
  expect(info.layers.length > 0).toBe(true);
  expect(info.nodeCount > 0).toBe(true);
  expect(svg.infoBytesSync(doc).nodeCount).toBe(info.nodeCount);
});

test("ai/aep/svg reject garbage", async () => {
  for (const fn of [
    () => ai.infoBytes(new Uint8Array([1, 2, 3, 4])),
    () => aep.infoBytes(new Uint8Array([1, 2, 3, 4])),
    () => svg.infoBytes("<not xml"),
  ]) {
    let err = null;
    try {
      await fn();
    } catch (e) {
      err = e;
    }
    expect(err !== null).toBe(true);
  }
});
