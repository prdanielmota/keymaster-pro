import Foundation

/// The page a phone opens: a heart to tap, the open poll and a box for a question. One file, no outside
/// resources, so it loads on a network with no internet. Portuguese on a phone set to Portuguese, English
/// otherwise. Everything the server sends is put on the page as text, never as markup.
enum AudiencePage {
    static let html = #"""
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<meta name="theme-color" content="#101114">
<title>Companion</title>
<style>
  :root { --bg:#101114; --card:#1b1d22; --line:#2c2f37; --ink:#eef0f3; --dim:#9aa0ab; --heart:#ff4d6d; --accent:#7cc2ee; }
  * { box-sizing:border-box; -webkit-tap-highlight-color:transparent; }
  html, body { margin:0; background:var(--bg); color:var(--ink); font:16px/1.4 -apple-system, system-ui, "Segoe UI", Roboto, sans-serif; }
  body { min-height:100dvh; display:flex; flex-direction:column; align-items:center;
         padding:calc(20px + env(safe-area-inset-top)) 18px calc(24px + env(safe-area-inset-bottom)); gap:18px; }
  h1 { font-size:18px; font-weight:700; margin:0; text-align:center; letter-spacing:.01em; min-height:1em; }
  .card { width:100%; max-width:460px; background:var(--card); border:1px solid var(--line); border-radius:16px; padding:16px; }
  .card h2 { font-size:17px; margin:0 0 12px; font-weight:650; }
  .hint { color:var(--dim); font-size:13px; margin:8px 0 0; min-height:1.2em; }
  #heartWrap { position:relative; width:100%; max-width:460px; display:flex; justify-content:center; padding:10px 0 4px; }
  #heart { width:132px; height:132px; border-radius:50%; border:0; background:radial-gradient(circle at 35% 30%, #ff7d95, var(--heart));
           color:#fff; font-size:62px; line-height:1; box-shadow:0 10px 30px rgba(255,77,109,.35); transition:transform .08s; touch-action:manipulation; }
  #heart:active { transform:scale(.92); }
  .fly { position:absolute; left:50%; bottom:70px; font-size:30px; color:var(--heart); pointer-events:none; animation:fly 1.1s ease-out forwards; }
  @keyframes fly { to { transform:translate(var(--dx), -190px) scale(1.5); opacity:0; } }
  .opt { position:relative; display:block; width:100%; text-align:left; margin:0 0 8px; padding:13px 14px; border-radius:12px; border:1px solid var(--line);
         background:#14161a; color:var(--ink); font:inherit; overflow:hidden; touch-action:manipulation; }
  .opt.mine { border-color:var(--accent); }
  .opt .bar { position:absolute; inset:0 auto 0 0; width:0; background:rgba(124,194,238,.18); transition:width .4s; }
  .opt .row { position:relative; display:flex; justify-content:space-between; gap:10px; }
  .opt .pct { color:var(--dim); font-variant-numeric:tabular-nums; }
  input, textarea { width:100%; background:#14161a; color:var(--ink); border:1px solid var(--line); border-radius:12px; padding:12px 14px; font:inherit; margin:0 0 8px; }
  textarea { min-height:92px; resize:vertical; }
  input:focus, textarea:focus, button:focus-visible { outline:2px solid var(--accent); outline-offset:1px; }
  #send { width:100%; padding:13px; border-radius:12px; border:0; background:var(--accent); color:#0c1116; font:inherit; font-weight:650; }
  #send:disabled { opacity:.5; }
  [hidden] { display:none !important; }
  #offline { color:var(--dim); font-size:13px; }
</style>
</head>
<body>
<h1 id="title"></h1>
<div id="heartWrap"><button id="heart" aria-label="Like">&#9829;</button></div>
<section class="card" id="pollCard" hidden>
  <h2 id="pollQ"></h2>
  <div id="pollOpts"></div>
  <p class="hint" id="pollHint"></p>
</section>
<section class="card" id="askCard" hidden>
  <h2 id="askTitle"></h2>
  <input id="askName" maxlength="40" autocomplete="name">
  <textarea id="askText" maxlength="280"></textarea>
  <button id="send"></button>
  <p class="hint" id="askHint"></p>
</section>
<div id="offline" hidden></div>
<script>
(function () {
  var pt = (navigator.language || "").toLowerCase().indexOf("pt") === 0;
  var T = pt ? {
    like: "Curtir", ask: "Envie uma pergunta", name: "Seu nome (opcional)", text: "Sua pergunta", send: "Enviar",
    sent: "Pergunta enviada. Obrigado!", wait: "Aguarde um pouco antes de enviar outra.", fail: "Não foi possível enviar. Tente de novo.",
    votes: function (n) { return n === 1 ? "1 voto" : n + " votos"; }, tap: "Toque em uma opção para votar.", voteFail: "Seu voto não foi registrado. Toque de novo.", offline: "Sem conexão. Tentando de novo…"
  } : {
    like: "Like", ask: "Send a question", name: "Your name (optional)", text: "Your question", send: "Send",
    sent: "Question sent. Thank you!", wait: "Wait a moment before sending another.", fail: "Could not send. Try again.",
    votes: function (n) { return n === 1 ? "1 vote" : n + " votes"; }, tap: "Tap an option to vote.", voteFail: "Your vote was not counted. Tap again.", offline: "No connection. Trying again…"
  };
  if (pt) document.documentElement.lang = "pt-BR";
  function $(id) { return document.getElementById(id); }

  var device;
  try { device = localStorage.getItem("audience-device"); } catch (e) {}
  if (!device || !/^[A-Za-z0-9-]{8,64}$/.test(device)) {
    var a = new Uint8Array(16);
    (window.crypto || window.msCrypto).getRandomValues(a);
    device = Array.prototype.map.call(a, function (b) { return ("0" + b.toString(16)).slice(-2); }).join("");
    try { localStorage.setItem("audience-device", device); } catch (e) {}
  }

  $("heart").setAttribute("aria-label", T.like);
  $("askTitle").textContent = T.ask;
  $("askName").placeholder = T.name;
  $("askText").placeholder = T.text;
  $("send").textContent = T.send;

  function post(path, body) {
    body.d = device;
    return fetch(path, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) });
  }

  // The heart: it flies at once on the phone; the server is told at a pace it accepts.
  var lastLike = 0;
  $("heart").addEventListener("click", function () {
    var f = document.createElement("span");
    f.className = "fly"; f.textContent = "♥";
    f.style.setProperty("--dx", (Math.random() * 120 - 60) + "px");
    $("heartWrap").appendChild(f);
    setTimeout(function () { f.remove(); }, 1150);
    var now = Date.now();
    if (now - lastLike < 260) return;
    lastLike = now;
    post("like", {}).catch(function () {});
  });

  // The poll.
  var poll = null;
  function drawPoll(p) {
    var card = $("pollCard");
    if (!p) { card.hidden = true; poll = null; return; }
    var fresh = !poll || poll.id !== p.id;
    poll = p;
    card.hidden = false;
    $("pollQ").textContent = p.question;
    var box = $("pollOpts");
    if (fresh) {
      box.textContent = "";
      p.options.forEach(function (text, i) {
        var b = document.createElement("button");
        b.className = "opt";
        var bar = document.createElement("span"); bar.className = "bar";
        var row = document.createElement("span"); row.className = "row";
        var label = document.createElement("span"); label.textContent = text;
        var pct = document.createElement("span"); pct.className = "pct";
        row.appendChild(label); row.appendChild(pct);
        b.appendChild(bar); b.appendChild(row);
        b.addEventListener("click", function () {
          var id = poll.id;
          post("vote", { poll: id, option: i }).then(function (r) { return r.ok ? r.json() : null; }).then(function (j) {
            if (j && poll && poll.id === id) { poll.mine = i; poll.counts = j.counts; drawPoll(poll); }
            else if (!j) { $("pollHint").textContent = T.voteFail; }
          }).catch(function () { $("pollHint").textContent = T.voteFail; });
        });
        box.appendChild(b);
      });
    }
    var total = p.counts.reduce(function (x, y) { return x + y; }, 0);
    var voted = p.mine >= 0;
    Array.prototype.forEach.call(box.children, function (b, i) {
      var share = total > 0 ? Math.round(100 * (p.counts[i] || 0) / total) : 0;
      b.classList.toggle("mine", p.mine === i);
      b.querySelector(".bar").style.width = voted ? share + "%" : "0";
      b.querySelector(".pct").textContent = voted ? share + "%" : "";
    });
    $("pollHint").textContent = voted ? T.votes(total) : T.tap;
  }

  // A question.
  $("send").addEventListener("click", function () {
    var text = $("askText").value.trim();
    if (!text) { $("askText").focus(); return; }
    $("send").disabled = true;
    post("question", { name: $("askName").value, message: text }).then(function (r) {
      if (r.ok) { $("askText").value = ""; $("askHint").textContent = T.sent; }
      else { $("askHint").textContent = r.status === 429 ? T.wait : T.fail; }
    }).catch(function () { $("askHint").textContent = T.fail; }).then(function () { $("send").disabled = false; });
  });

  // What is open, asked every two seconds while the page is in view.
  function refresh() {
    if (document.hidden) return;
    fetch("state?d=" + device, { cache: "no-store" }).then(function (r) { return r.json(); }).then(function (s) {
      $("offline").hidden = true;
      $("title").textContent = s.title || "";
      document.title = s.title || "Companion";
      $("heartWrap").hidden = !s.hearts;
      $("askCard").hidden = !s.questions;
      drawPoll(s.poll);
    }).catch(function () { $("offline").hidden = false; $("offline").textContent = T.offline; });
  }
  refresh();
  setInterval(refresh, 2000);
  document.addEventListener("visibilitychange", refresh);
})();
</script>
</body>
</html>
"""#
}
