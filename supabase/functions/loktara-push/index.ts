// =====================================================================
//  LOKTARA — fonction d'envoi des notifications push (Supabase Edge Function)
//  Nom à donner dans Supabase : loktara-push
//  Aucune bibliothèque externe : chiffrement Web Push (RFC 8291) et VAPID (RFC 8292)
//  avec WebCrypto. Les clés VAPID sont créées automatiquement au premier appel et
//  gardées dans la base (table push_config, illisible pour les membres).
//  La fonction n'envoie QUE ce qui est dans la file push_file, remplie par la base :
//  l'appeler ne permet pas d'envoyer un message choisi par l'appelant.
// =====================================================================
const env = (k: string) => (globalThis as any).Deno ? (globalThis as any).Deno.env.get(k) : (globalThis as any).process?.env?.[k];
const SUJET = "https://loktara-ne.github.io";
const te = new TextEncoder();

export const b64u = (b: ArrayBuffer | Uint8Array) => {
  const u = b instanceof Uint8Array ? b : new Uint8Array(b); let s = "";
  for (let i = 0; i < u.length; i++) s += String.fromCharCode(u[i]);
  return btoa(s).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
};
export const unb64u = (s: string) => {
  s = s.replace(/-/g, "+").replace(/_/g, "/"); while (s.length % 4) s += "=";
  const b = atob(s), u = new Uint8Array(b.length); for (let i = 0; i < b.length; i++) u[i] = b.charCodeAt(i); return u;
};
const cat = (...a: Uint8Array[]) => { const n = a.reduce((x, y) => x + y.length, 0), o = new Uint8Array(n); let i = 0; for (const x of a) { o.set(x, i); i += x.length; } return o; };
const hmac = async (key: Uint8Array, data: Uint8Array) =>
  new Uint8Array(await crypto.subtle.sign("HMAC", await crypto.subtle.importKey("raw", key, { name: "HMAC", hash: "SHA-256" }, false, ["sign"]), data));

// --- Clés VAPID ---
export async function nouvellesCles() {
  const k = await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"]);
  const jwk = await crypto.subtle.exportKey("jwk", k.privateKey);
  const pub = b64u(await crypto.subtle.exportKey("raw", k.publicKey));
  return { pub, jwk };
}
async function jetonVapid(endpoint: string, jwk: JsonWebKey) {
  const aud = new URL(endpoint).origin;
  const h = b64u(te.encode(JSON.stringify({ typ: "JWT", alg: "ES256" })));
  const c = b64u(te.encode(JSON.stringify({ aud, exp: Math.floor(Date.now() / 1000) + 12 * 3600, sub: SUJET })));
  const key = await crypto.subtle.importKey("jwk", { ...jwk, key_ops: ["sign"] }, { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"]);
  const sig = await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, key, te.encode(h + "." + c));
  return h + "." + c + "." + b64u(sig);
}

// --- Chiffrement du message (aes128gcm, RFC 8291) ---
export async function chiffrer(texte: string, p256dh: string, authSecret: string) {
  const uaPub = unb64u(p256dh), auth = unb64u(authSecret);
  const eph = await crypto.subtle.generateKey({ name: "ECDH", namedCurve: "P-256" }, true, ["deriveBits"]);
  const asPub = new Uint8Array(await crypto.subtle.exportKey("raw", eph.publicKey));
  const uaKey = await crypto.subtle.importKey("raw", uaPub, { name: "ECDH", namedCurve: "P-256" }, false, []);
  const secret = new Uint8Array(await crypto.subtle.deriveBits({ name: "ECDH", public: uaKey }, eph.privateKey, 256));
  const prkKey = await hmac(auth, secret);
  const ikm = await hmac(prkKey, cat(te.encode("WebPush: info\0"), uaPub, asPub, new Uint8Array([1])));
  const salt = crypto.getRandomValues(new Uint8Array(16));
  const prk = await hmac(salt, ikm);
  const cek = (await hmac(prk, cat(te.encode("Content-Encoding: aes128gcm\0"), new Uint8Array([1])))).slice(0, 16);
  const nonce = (await hmac(prk, cat(te.encode("Content-Encoding: nonce\0"), new Uint8Array([1])))).slice(0, 12);
  const k = await crypto.subtle.importKey("raw", cek, "AES-GCM", false, ["encrypt"]);
  const ct = new Uint8Array(await crypto.subtle.encrypt({ name: "AES-GCM", iv: nonce }, k, cat(te.encode(texte), new Uint8Array([2]))));
  const rs = new Uint8Array([0, 0, 16, 0]); // 4096
  return cat(salt, rs, new Uint8Array([asPub.length]), asPub, ct);
}

export async function envoyer(sub: { endpoint: string; p256dh: string; auth: string }, message: unknown, pub: string, jwk: JsonWebKey) {
  const corps = await chiffrer(JSON.stringify(message), sub.p256dh, sub.auth);
  const r = await fetch(sub.endpoint, {
    method: "POST",
    headers: { "Content-Encoding": "aes128gcm", "Content-Type": "application/octet-stream", TTL: "86400", Urgency: "high",
      Authorization: `vapid t=${await jetonVapid(sub.endpoint, jwk)}, k=${pub}` },
    body: corps,
  });
  return r.status;
}

// --- Accès à la base avec la clé secrète du serveur (jamais dans l'application) ---
function cleServeur() {
  try { const j = JSON.parse(env("SUPABASE_SECRET_KEYS") || "{}"); if (j.default) return j.default; } catch (_) { /* */ }
  return env("SUPABASE_SERVICE_ROLE_KEY");
}
async function rpc(nom: string, args: Record<string, unknown> = {}) {
  const k = cleServeur(), h: Record<string, string> = { apikey: k, "Content-Type": "application/json" };
  if (String(k).startsWith("eyJ")) h.Authorization = "Bearer " + k;
  const r = await fetch(env("SUPABASE_URL") + "/rest/v1/rpc/" + nom, { method: "POST", headers: h, body: JSON.stringify(args) });
  if (!r.ok) throw new Error(nom + " : " + r.status + " " + (await r.text()).slice(0, 200));
  return r.json();
}

const CORS = { "Access-Control-Allow-Origin": "*", "Access-Control-Allow-Headers": "authorization, apikey, content-type, x-client-info", "Access-Control-Allow-Methods": "POST, GET, OPTIONS" };
const rep = (o: unknown, s = 200) => new Response(JSON.stringify(o), { status: s, headers: { ...CORS, "Content-Type": "application/json" } });

export async function traiter(req: Request) {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  try {
    let cfg = await rpc("push_srv_config");
    if (!cfg || !cfg.vapid_pub || !cfg.vapid_jwk || !cfg.fn_url) {
      const k = cfg && cfg.vapid_pub && cfg.vapid_jwk ? { pub: cfg.vapid_pub, jwk: cfg.vapid_jwk } : await nouvellesCles();
      await rpc("push_srv_init", { p_pub: k.pub, p_jwk: k.jwk, p_url: env("SUPABASE_URL") + "/functions/v1/loktara-push" });
      cfg = await rpc("push_srv_config");
    }
    let envoyes = 0; const morts: string[] = [];
    for (let tour = 0; tour < 5; tour++) {
      const lot = await rpc("push_srv_lot");
      if (!Array.isArray(lot) || !lot.length) break;
      for (const m of lot) {
        const msg = { t: m.t, b: m.b, u: m.u, g: m.g };
        await Promise.all((m.subs || []).map(async (s: any) => {
          try { const st = await envoyer(s, msg, cfg.vapid_pub, cfg.vapid_jwk); if (st === 404 || st === 410) morts.push(s.endpoint); else if (st < 300) envoyes++; }
          catch (_) { /* réseau : on ignore */ }
        }));
      }
    }
    if (morts.length) await rpc("push_srv_morts", { p_endpoints: morts });
    return rep({ ok: true, pret: true, envoyes, retires: morts.length });
  } catch (e) {
    return rep({ ok: false, erreur: String((e as Error).message || e) }, 500);
  }
}

if ((globalThis as any).Deno) (globalThis as any).Deno.serve(traiter);
