// Device authentication: the phone keeps a P-256 key inside Android Keystore and
// signs a fresh nonce on every connect. Android emits DER signatures; WebCrypto
// wants raw r||s (IEEE P1363), so we convert.

export function b64ToBytes(b64: string): Uint8Array {
  const bin = atob(b64.replace(/-/g, "+").replace(/_/g, "/"));
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

export function randomHex(bytes = 16): string {
  const b = crypto.getRandomValues(new Uint8Array(bytes));
  return [...b].map((x) => x.toString(16).padStart(2, "0")).join("");
}

/** DER ECDSA signature (SEQUENCE { INTEGER r, INTEGER s }) → 64-byte r||s for P-256. */
export function derToRaw(der: Uint8Array, size = 32): Uint8Array {
  let i = 0;
  if (der[i++] !== 0x30) throw new Error("not a DER sequence");
  let len = der[i++];
  if (len & 0x80) i += len & 0x7f; // long-form length (never for P-256, but be safe)
  const readInt = (): Uint8Array => {
    if (der[i++] !== 0x02) throw new Error("expected DER integer");
    const n = der[i++];
    let v = der.slice(i, i + n);
    i += n;
    while (v.length > size && v[0] === 0) v = v.slice(1); // strip sign padding
    if (v.length > size) throw new Error("integer too long");
    const out = new Uint8Array(size);
    out.set(v, size - v.length);
    return out;
  };
  const r = readInt();
  const s = readInt();
  const raw = new Uint8Array(size * 2);
  raw.set(r, 0);
  raw.set(s, size);
  return raw;
}

export async function verifyDeviceSignature(spkiB64: string, message: string, derSigB64: string): Promise<boolean> {
  try {
    const key = await crypto.subtle.importKey("spki", b64ToBytes(spkiB64), { name: "ECDSA", namedCurve: "P-256" }, false, [
      "verify",
    ]);
    return await crypto.subtle.verify(
      { name: "ECDSA", hash: "SHA-256" },
      key,
      derToRaw(b64ToBytes(derSigB64)),
      new TextEncoder().encode(message),
    );
  } catch {
    return false;
  }
}

/** Constant-time string comparison for secrets. */
export function safeEqual(a: string, b: string): boolean {
  const x = new TextEncoder().encode(a);
  const y = new TextEncoder().encode(b);
  let diff = x.length ^ y.length;
  for (let i = 0; i < Math.max(x.length, y.length); i++) diff |= (x[i] ?? 0) ^ (y[i] ?? 0);
  return diff === 0;
}
