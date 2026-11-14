// Minimal, self-contained pages (no external assets: the CSP forbids them).

const STYLE = `
:root{--bg:#f6f5fb;--card:#fff;--fg:#17151f;--muted:#6b6880;--accent:#6a4cf5;--bad:#c62f4a;--ok:#1d8a5b}
@media (prefers-color-scheme:dark){:root{--bg:#0f0e14;--card:#1a1823;--fg:#efedf7;--muted:#a19db3;--accent:#9d86ff;--bad:#ff6b85;--ok:#4fd39a}}
*{box-sizing:border-box}body{margin:0;min-height:100vh;display:grid;place-items:center;background:var(--bg);color:var(--fg);
font:16px/1.5 system-ui,-apple-system,"Segoe UI",Roboto,sans-serif;padding:16px}
.card{background:var(--card);border-radius:20px;padding:28px;max-width:440px;width:100%;box-shadow:0 8px 30px #0000001a}
h1{font-size:22px;margin:0 0 4px}.muted{color:var(--muted)}.dot{display:inline-block;width:10px;height:10px;border-radius:50%;margin-right:8px;background:var(--muted)}
.on{background:var(--ok)}.bad{color:var(--bad)}.spin{width:28px;height:28px;border:3px solid var(--muted);border-top-color:var(--accent);border-radius:50%;
animation:s 1s linear infinite;margin:20px auto}@keyframes s{to{transform:rotate(360deg)}}b{color:var(--accent)}`;

const shell = (title: string, body: string) =>
  `<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">` +
  `<title>${title}</title><style>${STYLE}</style></head><body><div class="card">${body}</div></body></html>`;

const esc = (s: string) => s.replace(/[&<>"']/g, (c) => `&#${c.charCodeAt(0)};`);

export function homePage(s: { paired: boolean; online: boolean }): string {
  return shell(
    "Pasiphae relay",
    `<h1>Pasiphae relay</h1><p class="muted">Private bridge between Claude and one phone.</p>` +
      `<p><span class="dot ${s.online ? "on" : ""}"></span>${s.paired ? (s.online ? "Phone connected" : "Phone not connected") : "No phone paired yet"}</p>`,
  );
}

export function authorizePage(o: { error?: string; approvalId?: string; client?: string; online?: boolean }): string {
  if (o.error) return shell("Pasiphae", `<h1>Can't connect</h1><p class="bad">${esc(o.error)}</p>`);
  const id = esc(o.approvalId ?? "");
  return shell(
    "Approve on your phone",
    `<h1>Approve on your phone</h1>
<p><b>${esc(o.client ?? "An app")}</b> wants to use your phone through Pasiphae.</p>
<p id="msg" class="muted">${o.online ? "Check your phone: tap the Pasiphae notification and approve." : "Your phone isn't connected. Open Pasiphae on it; the request will appear there."}</p>
<div class="spin" id="spin"></div>
<script>
const id=${JSON.stringify(id)};const msg=document.getElementById('msg');
async function poll(){try{const r=await fetch('/authorize/status?id='+encodeURIComponent(id),{cache:'no-store'});const s=await r.json();
if(s.redirect){msg.textContent=s.state==='approved'?'Approved. Returning…':'Declined on the phone.';location.replace(s.redirect);return}
if(s.state==='expired'){msg.textContent='This request expired. Start connecting again.';document.getElementById('spin').remove();return}
msg.textContent=s.online?'Check your phone: tap the Pasiphae notification and approve.':"Your phone isn't connected. Open Pasiphae on it; the request will appear there.";
}catch(e){}setTimeout(poll,1500)}poll();
</script>`,
  );
}
