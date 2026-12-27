defmodule DoppelgangWeb.Layouts do
  @moduledoc "The page around every screen: styles, the LiveView client and the card zoom."
  use Phoenix.Component

  def root(assigns) do
    ~H"""
    <!DOCTYPE html>
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <meta name="csrf-token" content={Phoenix.Controller.get_csrf_token()} />
        <title>Doppelgang</title>
        <style>
          <%= Phoenix.HTML.raw(css()) %>
        </style>
      </head>
      <body>
        {@inner_content}
        <div id="zoom" phx-update="ignore">
          <img alt="" />
          <div class="ask"><button class="primary yes"></button><button class="no">Back</button></div>
        </div>
        <script src="/assets/phoenix/phoenix.min.js">
        </script>
        <script src="/assets/lv/phoenix_live_view.min.js">
        </script>
        <script>
          <%= Phoenix.HTML.raw(js()) %>
        </script>
      </body>
    </html>
    """
  end

  defp js do
    """
    const csrf = document.querySelector("meta[name='csrf-token']").content;
    const liveSocket = new LiveView.LiveSocket("/live", Phoenix.Socket, {params: {_csrf_token: csrf}});
    liveSocket.connect();
    window.liveSocket = liveSocket;
    // Hovering a card shows it large; Alt or a long press keeps it up.
    const zoom = document.getElementById("zoom"), zimg = zoom.querySelector("img");
    // On a phone nothing hovers: a tap on a card shows it large, and a button there does what the click would.
    const phone = matchMedia("(hover: none), (max-width: 800px)");
    const yes = zoom.querySelector(".yes"), no = zoom.querySelector(".no");
    let asked = null;
    const close = () => { asked = null; zoom.classList.remove("on", "tap"); };
    window.addEventListener("click", e => {
      if (!phone.matches || !e.isTrusted) return;
      if (e.target.closest("#zoom")) {
        e.stopImmediatePropagation();
        const card = e.target === yes ? asked : null;
        close();
        if (card && card.isConnected) card.click();
        return;
      }
      const c = e.target.closest(".card[data-zoom]");
      if (!c || !c.dataset.zoom) return;
      e.preventDefault(); e.stopImmediatePropagation();
      const what = c.getAttribute("phx-click");
      const can = what && (what !== "card" || c.classList.contains("opt"));
      asked = can ? c : null;
      yes.textContent = {take: "Take it", in: "Put it in the deck", out: "To the sideboard"}[what] || "Choose it";
      yes.style.display = can ? "" : "none";
      zimg.src = c.dataset.zoom;
      zoom.classList.add("on", "tap");
    }, true);
    document.addEventListener("mouseover", e => {
      if (phone.matches) return;
      const c = e.target.closest("[data-zoom]");
      if (c && c.dataset.zoom) { zimg.src = c.dataset.zoom; zoom.classList.add("on"); }
      else zoom.classList.remove("on");
    });
    """
  end

  defp css do
    """
    :root{color-scheme:dark;--table:#16212b;--felt:#1d2b37;--panel:#0e151c;--line:#2b3a47;--ink:#e8eef2;--mute:#93a4b1;--chosen:#3fd0c9;--attack:#ff6b5a;--block:#5aa9ff;--warn:#f2b84b;--good:#55d68b;--cw:clamp(56px,min(6.6vw,9vh),120px)}
    *{box-sizing:border-box}
    html,body{height:100%;overflow:hidden}
    body{margin:0;background:var(--table);color:var(--ink);font:15px/1.45 Inter,system-ui,sans-serif}
    /* Every page is exactly the window: the header, then main filling the rest. Nothing in it
       sizes from guesses about the window; cards size from the space main actually has. */
    [data-phx-main]{height:100vh;height:100dvh;display:flex;flex-direction:column;overflow:hidden}
    [data-phx-main]>header{flex:none}
    [data-phx-main]>main{flex:1;min-height:0;min-width:0;overflow:hidden}
    /* A page of panels (no fitted table) scrolls instead of cutting off what doesn't fit. */
    [data-phx-main]>main.scroll{overflow:auto}
    a{color:var(--chosen)}
    button{font:inherit;color:var(--ink);background:#1b2732;border:1px solid var(--line);border-radius:8px;min-height:38px;padding:0 12px;cursor:pointer}
    button:hover{border-color:var(--chosen)}
    button.primary{background:#14524f;border-color:var(--chosen)}
    button:disabled{opacity:.45;cursor:default}
    header{display:flex;flex-wrap:wrap;gap:10px;align-items:center;padding:10px 14px;background:var(--panel);border-bottom:1px solid var(--line)}
    header h1{font-size:18px;margin:0 8px 0 0}
    header .mute{color:var(--mute);font-size:13px}
    main{padding:12px 14px}
    .mute{color:var(--mute)}
    .cards{display:flex;flex-wrap:wrap;gap:8px}
    .card{width:var(--cw);height:calc(var(--cw)*1.4);border-radius:calc(var(--cw)*.055);overflow:hidden;background:#222;box-shadow:0 2px 6px #0008;position:relative;flex:none;cursor:pointer;transition:transform .12s}
    .card img{width:100%;height:100%;object-fit:cover;display:block}
    .card .frame{position:absolute;inset:0;padding:4px 5px;display:flex;flex-direction:column;gap:2px;font-size:calc(var(--cw)*.105);line-height:1.15;color:#111;background:#cfc6b4}
    .card .frame b{font-size:calc(var(--cw)*.12)}
    /* The pack: as big as fits --cols across and --rows down its box. */
    .fit{flex:1;min-height:0;container-type:size;display:flex;flex-wrap:wrap;gap:8px;align-content:flex-start}
    .fit>.card{--cw:min(170px,calc((100cqw - (var(--cols) - 1)*8px)/var(--cols)),calc((100cqh - (var(--rows) - 1)*8px)/var(--rows)/1.4))}
    /* A stack of k+1 lands: each card sits --off further along its own length than the one
       under it, so the top (name) of every card underneath shows. Tapped cards turn clockwise,
       so their tops point right and the stack grows to the left. */
    .slot{--off:min(calc(var(--cw)*.15),calc(var(--cw)*.4/max(var(--k,0),1)));position:relative;width:var(--cw);height:calc(var(--cw)*1.4 + var(--off)*var(--k,0));flex:none}
    .slot.tapped{width:calc(var(--cw)*1.4 + var(--off)*var(--k,0));height:calc(var(--cw)*1.4)}
    .badge.n{left:2px;bottom:2px;z-index:5;background:#14524fee}
    .slot>.card{position:absolute;left:0;top:0;transform:translateY(calc(var(--off)*var(--j,0)))}
    .slot.tapped>.card{left:calc(var(--off)*var(--k,0));transform:translate(calc(var(--cw)*.2),calc(var(--cw)*-.2)) rotate(90deg) translateY(calc(var(--off)*var(--j,0)))}
    .table>.hand:last-child{--cw:min(calc(var(--base)*1.1),calc((100cqw - var(--gaps,0px))/var(--units,1)))}
    .hand.opp{height:30px;flex:none;overflow:hidden}
    .hand.opp .card{--cw:20px;cursor:default}
    .hand.opp.shown{height:auto;overflow:visible}
    .hand.opp.shown .card{--cw:70px}
    .card.opt{outline:3px solid var(--chosen);outline-offset:1px}
    .card.focus{outline:3px solid var(--warn)}
    .card.attacking{outline:3px solid var(--attack)}
    .card.blocking{outline:3px solid var(--block)}
    .card.sick{filter:saturate(.75)}
    .badge{position:absolute;z-index:2;pointer-events:none;font:700 calc(var(--cw)*.15)/1 system-ui,sans-serif;padding:2px 4px;border-radius:4px;background:#000c;color:#fff}
    .badge.pt{right:2px;bottom:2px}
    .badge.loyalty{background:#3a3a7acc}
    .badge.ctr{left:2px;top:2px;background:#2d5e2dcc}
    .badge.dmg{right:2px;top:2px;background:#8b1d1dcc}
    .back{background:repeating-linear-gradient(45deg,#3a2a1c,#3a2a1c 6px,#2c2016 6px,#2c2016 12px);border:3px solid #120d09}
    #zoom{position:fixed;right:12px;top:60px;width:min(300px,32vw);max-height:calc(100dvh - 72px);pointer-events:none;z-index:50;display:none}
    #zoom.on{display:block}
    #zoom .ask{display:none}
    #zoom img{width:100%;max-height:calc(100dvh - 72px);object-fit:contain;border-radius:14px;box-shadow:0 8px 30px #000}
    .layout{display:grid;grid-template-columns:minmax(0,1fr) clamp(190px,26vw,320px);gap:10px;align-items:start}
    .layout>*{min-width:0}
    .panel{background:var(--panel);border:1px solid var(--line);border-radius:10px;padding:10px}
    .panel h2{font-size:14px;margin:0 0 8px;color:var(--mute);text-transform:uppercase;letter-spacing:.06em}
    .opts{display:flex;flex-direction:column;gap:6px}
    .opts button{text-align:left;min-height:34px}
    .log{font-size:12.5px;color:var(--mute);max-height:34vh;overflow:auto;display:flex;flex-direction:column-reverse}
    .log div{padding:1px 0;border-bottom:1px solid #ffffff08}
    .log .me{color:#cfe7ff}
    .table{background:radial-gradient(ellipse at 50% 50%,var(--felt),var(--table) 75%);border-radius:12px;padding:8px 10px;display:flex;flex-direction:column;gap:4px;
      /* Card width from main's height (cqh), so the whole table fits: 7.4 card widths of rows
         (lands .85 at 1.8 high for their stacks, others 1 and hand 1.1 at 1.4) plus 160px of
         padding, bars, the bot's hand and gaps. */
      --base:clamp(20px,calc((100cqh - 160px)/7.4),130px);--cw:var(--base);height:100%;overflow:hidden;container-type:inline-size;min-width:0}
    main.game{padding:6px 10px;container-type:size}
    main.game .layout{height:100%;grid-template-rows:minmax(0,100%)}
    main.game .side{height:100%;overflow:hidden;display:flex;flex-direction:column;gap:8px}
    main.game .side>.panel{flex:0 1 auto;min-height:0;overflow:auto}
    main.game .side .grow{flex:1 1 80px;min-height:60px;display:flex;flex-direction:column;overflow:hidden}
    main.game .side .grow .log{max-height:none;flex:1;min-height:0}
    .side .stack .card{--cw:64px}
    .bar{display:flex;align-items:center;gap:10px;flex-wrap:wrap;font-size:13px;color:var(--mute)}
    .bar .who{color:var(--ink);font-weight:600}
    .bar .life{font:700 30px/1 system-ui,sans-serif;color:var(--ink);min-width:2ch}
    .pill{border:1px solid var(--line);border-radius:12px;padding:2px 8px;background:#0f1820}
    .pill.turn{color:var(--chosen);border-color:var(--chosen)}
    /* Each row's cards are as big as its height allows, or smaller if that's what fits the
       table's width (the row tells how many card widths and gaps it holds). */
    .row{--max:var(--base);--cw:min(var(--max),calc((100cqw - var(--gaps,0px))/var(--units,1)));display:flex;flex-wrap:nowrap;gap:6px;align-items:center;flex:none;height:calc(var(--max)*1.4)}
    .row.lands{--max:calc(var(--base)*.85);height:calc(var(--max)*1.8)}
    .table .bar{flex:none;height:34px}
    .table .bar .life{font-size:26px}
    .hand{display:flex;gap:6px;overflow-x:auto;overflow-y:hidden;flex:none}
    .table>.hand:last-child{height:calc(var(--base)*1.54)}
    .stack{display:flex;flex-wrap:wrap;gap:6px;align-items:center}
    .divider{border-top:1px solid #ffffff14}
    .prompt{font-weight:600;margin-bottom:8px}
    .bot-move{margin-bottom:8px;padding:6px 8px;border-left:3px solid #c77;background:rgba(200,120,120,.08)}
    .grid2{display:grid;grid-template-columns:1fr 1fr;gap:12px}
    .count{font-variant-numeric:tabular-nums}
    .pool{display:flex;flex-wrap:wrap;gap:4px}
    /* Columns by mana value; each card after the first shows only its name line (.21 of a card
       width). Cards are as big as fits --cols columns across and the longest (--n cards) down. */
    .curve{flex:1;min-height:0;container-type:size;display:flex;gap:10px;align-items:flex-start}
    .pile{display:flex;flex-direction:column;flex:none;--cw:min(120px,calc((100cqw - (var(--cols) - 1)*10px)/var(--cols)),calc((100cqh - 24px)/(1.4 + .21*(var(--n) - 1))));width:var(--cw)}
    .pile h3{margin:0 0 4px;font-size:13px;line-height:20px;height:20px;text-align:center;white-space:nowrap}
    .pile .card+.card{margin-top:calc(var(--cw)*-1.19)}
    .pile .card:hover{transform:translateY(-6px)}
    .pool .card{--cw:58px}
    .col{display:flex;flex-direction:column;gap:6px}
    /* A page of panels stacked down main: --grow sets each panel's share of the height. */
    main.split{display:flex;flex-direction:column;gap:10px;padding:10px 14px}
    main.split .panel,.side2 .panel{display:flex;flex-direction:column;min-height:0;flex:var(--grow,1) 1 0}
    main.split .panel>h2,.side2 .panel>h2{flex:none}
    main.build{display:grid;grid-template-columns:minmax(0,1fr) clamp(220px,28vw,340px);grid-template-rows:minmax(0,100%);gap:10px;padding:10px 14px}
    main.build .left{display:flex;flex-direction:column;gap:10px;min-height:0}
    main.build .left .panel{display:flex;flex-direction:column;min-height:0;flex:var(--grow,1) 1 0}
    .side2{display:flex;flex-direction:column;gap:10px;min-height:0}
    .side2 .panel{overflow:auto}
    table.list td{white-space:nowrap}
    .flags input{width:100%;font:inherit;color:var(--ink);background:#0f1820;border:1px solid var(--line);border-radius:6px;padding:6px 8px}
    .flags .move{display:flex;gap:8px;align-items:center;justify-content:space-between;font-size:13px;padding:3px 0;border-bottom:1px solid #ffffff0d}
    .flags .move button{min-height:28px;flex:none}
    table.list td.names{max-width:0;width:100%;overflow:hidden;text-overflow:ellipsis}
    table.list{border-collapse:collapse;width:100%;font-size:13px}
    table.list td{padding:3px 6px;border-bottom:1px solid #ffffff0d}
    .basics{display:flex;gap:8px;flex-wrap:wrap;align-items:center}
    .basics span{min-width:7ch;display:inline-block}
    .companion{display:flex;gap:10px;font-size:13px;padding:4px 0}
    .companion .card{--cw:80px;flex:none}
    .companion .met{color:var(--good)}
    .companion .unmet{color:var(--attack)}
    .companion button{margin:2px 4px 0 0}
    .win{font-size:28px;font-weight:700;color:var(--good)}
    .lose{font-size:28px;font-weight:700;color:var(--attack)}
    /* A phone: the card tapped fills the screen, with what can be done with it below. */
    #zoom.tap{inset:0;width:auto;max-height:none;pointer-events:auto;display:flex;flex-direction:column;align-items:center;justify-content:center;gap:14px;background:#000c;padding:12px}
    #zoom.tap img{width:auto;max-width:100%;max-height:calc(100dvh - 100px)}
    #zoom.tap .ask{display:flex;gap:12px}
    #zoom.tap .ask button{min-height:48px;min-width:120px;font-size:17px}
    @media (max-width:800px) and (orientation:portrait){
      header{padding:6px 10px;gap:6px;font-size:13px}
      header h1{font-size:15px;margin:0}
      header button{min-height:30px;padding:0 8px}
      button{touch-action:manipulation}
      .grid2{grid-template-columns:1fr}
      main{padding:8px}
      main select{max-width:100%;font-size:16px}
      main.split{padding:6px;gap:6px}
      main.split .panel:first-child{--grow:2.4!important}
      .fit{container-type:inline-size;overflow:auto}
      .fit>.card{--cw:calc((100cqw - 16px)/3)}
      main.build{display:block;overflow:auto}
      main.build .left .panel{flex:none;height:62dvh;margin-bottom:10px}
      main.build .left{display:block}
      .side2 .panel{flex:none}
      main.game{padding:4px}
      main.game .layout{grid-template-columns:minmax(0,1fr);grid-template-rows:minmax(0,65fr) minmax(0,35fr);gap:6px}
      main.game .side .grow{display:none}
      main.game .side>.panel{padding:8px}
      .opts button{min-height:44px}
      .table{padding:4px 6px;--base:clamp(20px,calc((65cqh - 130px)/7.4),130px)}
      .table .bar{flex-wrap:nowrap;overflow-x:auto;height:30px;gap:6px;font-size:12px;white-space:nowrap}
      .table .bar .life{font-size:22px}
      .hand.opp{height:18px}
      .hand.opp .card{--cw:14px}
    }
    """
  end
end
