// Self-contained pages in Pasiphae's "Orbit" look (no external assets: the CSP forbids them).

const STYLE = `
:root{--bg:#06050c;--card:rgba(255,255,255,.06);--line:rgba(255,255,255,.12);--fg:#f3f0ff;--muted:#b4aed1;--faint:#6f6a8f;
--violet:#9b8cff;--mint:#5ef2c0;--amber:#ffb547;--rose:#ff6a88}
*{box-sizing:border-box}html,body{height:100%}
body{margin:0;display:grid;place-items:center;padding:16px;color:var(--fg);font:16px/1.5 system-ui,-apple-system,"Segoe UI",Roboto,sans-serif;
background:radial-gradient(120% 80% at 50% -10%,#1b1440 0%,#0d0b19 45%,var(--bg) 100%)}
.card{width:100%;max-width:440px;padding:30px 26px;border-radius:28px;background:var(--card);border:1px solid var(--line);
backdrop-filter:blur(18px);-webkit-backdrop-filter:blur(18px);box-shadow:0 30px 80px #0008}
.moon{width:58px;height:58px;border-radius:50%;margin:0 0 18px;background:radial-gradient(circle at 35% 30%,#f4efff,#c9bfff 55%,#6b5bd6);
box-shadow:0 0 40px #9b8cff66}
.brand{font-size:12px;letter-spacing:.32em;color:var(--muted);font-weight:700;margin-bottom:6px}
h1{font-size:26px;line-height:1.15;margin:0 0 8px;letter-spacing:-.02em}
p{margin:0 0 14px;color:var(--muted)}b{color:var(--violet)}
input{width:100%;padding:14px 16px;border-radius:16px;border:1px solid var(--line);background:#ffffff0d;color:var(--fg);font-size:16px;outline:none}
input:focus{border-color:var(--violet)}
button{width:100%;margin-top:12px;padding:15px;border:0;border-radius:999px;background:var(--violet);color:#06050c;font-size:16px;font-weight:600;cursor:pointer}
button:disabled{opacity:.5}
.code{font:700 64px/1 ui-monospace,SFMono-Regular,Menlo,monospace;letter-spacing:.08em;text-align:center;margin:18px 0 10px;
background:linear-gradient(90deg,#9b8cff,#5ef2c0,#ffd58a);-webkit-background-clip:text;background-clip:text;color:transparent}
.err{color:var(--rose)}.dot{display:inline-block;width:9px;height:9px;border-radius:50%;margin-right:8px;background:var(--faint)}.on{background:var(--mint);box-shadow:0 0 10px var(--mint)}
.spin{width:26px;height:26px;border:3px solid #ffffff22;border-top-color:var(--violet);border-radius:50%;animation:s 1s linear infinite;margin:16px auto 0}
@keyframes s{to{transform:rotate(360deg)}}.hide{display:none}`;

const shell = (title: string, body: string) =>
  `<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">` +
  `<meta name="color-scheme" content="dark"><title>${title}</title><style>${STYLE}</style></head><body><div class="card">` +
  `<div class="moon"></div><div class="brand">PASIPHAE</div>${body}</div></body></html>`;

const esc = (s: string) => s.replace(/[&<>"']/g, (c) => `&#${c.charCodeAt(0)};`);

export function homePage(s: { hosted: boolean; paired?: boolean; online?: boolean }): string {
  if (s.hosted) {
    return shell("Pasiphae", `<h1>Let your AI use your phone.</h1><p>Install the Pasiphae app, sign in, and ask. Your phone stays in charge.</p><p><a href="/privacy" style="color:var(--violet)">Privacy policy</a></p>`);
  }
  return shell(
    "Pasiphae relay",
    `<h1>Pasiphae relay</h1><p>Private bridge between Claude and one phone.</p>` +
      `<p><span class="dot ${s.online ? "on" : ""}"></span>${s.paired ? (s.online ? "Phone connected" : "Phone not connected") : "No phone paired yet"}</p>`,
  );
}

type AuthorizeView =
  | { error: string }
  | { ticket: string; client: string }
  | { approvalId: string; user: string; client: string; online: boolean };

export function authorizePage(o: AuthorizeView): string {
  if ("error" in o) return shell("Pasiphae", `<h1>Can't connect</h1><p class="err">${esc(o.error)}</p>`);

  const waiting = `
<div id="wait" class="${"ticket" in o ? "hide" : ""}">
  <h1>Approve on your phone</h1>
  <p><b>${esc(o.client)}</b> wants to use your phone through Pasiphae.</p>
  <div id="code" class="code hide"></div>
  <p id="msg">Check your phone and approve.</p>
  <div class="spin" id="spin"></div>
</div>`;

  const ask =
    "ticket" in o
      ? `
<div id="ask">
  <h1>Connect ${esc(o.client)}</h1>
  <p>Enter the email you use in the Pasiphae app. Your phone will ask you to approve.</p>
  <form id="f"><input id="email" type="email" autocomplete="email" placeholder="you@example.com" required>
  <button id="go">Continue</button></form>
  <p id="askerr" class="err" style="margin-top:12px"></p>
</div>`
      : "";

  const boot =
    "ticket" in o
      ? `let approval=null,user=null;
document.getElementById('f').addEventListener('submit',async e=>{e.preventDefault();const b=document.getElementById('go');b.disabled=true;
const r=await fetch('/authorize/start',{method:'POST',headers:{'content-type':'application/json'},body:JSON.stringify({ticket:${JSON.stringify(o.ticket)},email:document.getElementById('email').value})});
const s=await r.json();if(s.error){document.getElementById('askerr').textContent=s.error;b.disabled=false;return}
approval=s.approval;user=s.user;document.getElementById('ask').classList.add('hide');document.getElementById('wait').classList.remove('hide');
const c=document.getElementById('code');c.textContent=s.code;c.classList.remove('hide');
document.getElementById('msg').textContent='Your phone shows a number. Approve only if it matches this one.';poll()});`
      : `let approval=${JSON.stringify(o.approvalId)},user=${JSON.stringify(o.user)};${o.online ? "" : "document.getElementById('msg').textContent=\"Your phone isn't connected. Open Pasiphae on it; the request will appear there.\";"}poll();`;

  return shell(
    "Connect to Pasiphae",
    `${ask}${waiting}<script>
${boot}
async function poll(){try{const r=await fetch('/authorize/status?id='+encodeURIComponent(approval)+'&u='+encodeURIComponent(user),{cache:'no-store'});const s=await r.json();
const m=document.getElementById('msg');
if(s.redirect){m.textContent=s.state==='approved'?'Approved. Returning…':'Declined on the phone.';location.replace(s.redirect);return}
if(s.state==='expired'){m.textContent='This request expired. Start connecting again.';document.getElementById('spin').remove();return}
if(!s.online)m.textContent="Your phone isn't connected. Open Pasiphae on it; the request will appear there.";
}catch(e){}setTimeout(poll,1500)}
</script>`,
  );
}

/** Public privacy policy (linked from the Google sign-in screen and the home page). */
export function privacyPage(): string {
  const s = (h: string, p: string) => `<h2 style="font-size:17px;margin:22px 0 6px">${h}</h2><p>${p}</p>`;
  return shell(
    "Pasiphae privacy policy",
    `<h1>Privacy policy</h1><p class="muted">Last updated 14 November 2026</p>` +
      `<p>Pasiphae lets an AI assistant use your Android phone for you, with your approval for anything that sends.</p>` +
      s("Your account", "Your email address (and, if you sign in with Google, the name and email Google shares) is kept by our sign-in provider, Supabase, so you can sign in. We use Google data only to create and identify your account, never for anything else, and we follow the Google API Services User Data Policy, including its Limited Use requirements.") +
      s("Your phone link", "To recognise your phone we store its public key and model name on our server (Cloudflare), with the approvals you give, the apps you connect, and a daily count of assistant requests.") +
      s("What's on your screen", "When you ask the Pasiphae Assistant, or a Claude app you connected, to do something, the screen text and actions it needs pass through our server to carry out the request. We don't store them. For the built-in assistant, your request and that screen text are sent to Anthropic's Claude API to work out the next step. Your recent chat with the assistant stays on your phone and is sent along with each request.") +
      s("Stays on your phone", "Your activity log, the notes you add about yourself, and your per-app settings never leave the phone.") +
      s("Never", "No ads, no selling or sharing data. Password fields are never read, and banking, authenticator and password-manager apps are invisible to the assistant.") +
      s("Deleting your data", "Signing out in the app unlinks your phone. To delete your account and everything stored for it, email blueparticlestudios@gmail.com."),
  );
}
