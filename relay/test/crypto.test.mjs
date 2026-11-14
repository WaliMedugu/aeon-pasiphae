// Device-auth crypto: Android signs with DER ECDSA; the relay must verify it with WebCrypto.
import { test } from "node:test";
import assert from "node:assert/strict";
import { generateKeyPairSync, sign } from "node:crypto";
import { derToRaw, verifyDeviceSignature, safeEqual } from "../src/crypto.ts";
import { isAllowedRedirect } from "../src/env.ts";

const { privateKey, publicKey } = generateKeyPairSync("ec", { namedCurve: "P-256" });
const spki = publicKey.export({ type: "spki", format: "der" }).toString("base64");
const derSig = (msg) => sign("sha256", Buffer.from(msg), { key: privateKey, dsaEncoding: "der" }).toString("base64");

test("verifies a DER signature made like Android Keystore makes them", async () => {
  for (let i = 0; i < 20; i++) {
    const nonce = `nonce-${i}-${Math.random()}`;
    assert.equal(await verifyDeviceSignature(spki, nonce, derSig(nonce)), true);
  }
});

test("rejects a signature over a different nonce", async () => {
  assert.equal(await verifyDeviceSignature(spki, "nonce-a", derSig("nonce-b")), false);
});

test("rejects another device's key", async () => {
  const other = generateKeyPairSync("ec", { namedCurve: "P-256" }).publicKey.export({ type: "spki", format: "der" }).toString("base64");
  assert.equal(await verifyDeviceSignature(other, "n", derSig("n")), false);
});

test("rejects garbage without throwing", async () => {
  assert.equal(await verifyDeviceSignature(spki, "n", "AAAA"), false);
  assert.equal(await verifyDeviceSignature("not-a-key", "n", derSig("n")), false);
});

test("DER → raw is always 64 bytes", () => {
  for (let i = 0; i < 50; i++) {
    assert.equal(derToRaw(Buffer.from(derSig(`m${i}`), "base64")).length, 64);
  }
});

test("safeEqual", () => {
  assert.equal(safeEqual("abc", "abc"), true);
  assert.equal(safeEqual("abc", "abd"), false);
  assert.equal(safeEqual("abc", "abcd"), false);
});

test("only Claude and loopback redirects are allowed", () => {
  assert.equal(isAllowedRedirect("https://claude.ai/api/mcp/auth_callback"), true);
  assert.equal(isAllowedRedirect("https://claude.com/api/mcp/auth_callback"), true);
  assert.equal(isAllowedRedirect("http://localhost:53123/callback"), true);
  assert.equal(isAllowedRedirect("http://127.0.0.1:9999/cb"), true);
  assert.equal(isAllowedRedirect("https://claude.ai/evil"), false);
  assert.equal(isAllowedRedirect("https://evil.example/api/mcp/auth_callback"), false);
  assert.equal(isAllowedRedirect("http://claude.ai/api/mcp/auth_callback"), false);
  assert.equal(isAllowedRedirect("javascript:alert(1)"), false);
});
