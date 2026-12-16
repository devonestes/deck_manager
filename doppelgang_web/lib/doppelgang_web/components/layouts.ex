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
        <div id="zoom" phx-update="ignore"><img alt="" /></div>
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
    document.addEventListener("mouseover", e => {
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
    body{margin:0;background:var(--table);color:var(--ink);font:15px/1.45 Inter,system-ui,sans-serif}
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
    .card.big{--cw:clamp(90px,11vw,150px)}
    .slot{position:relative;width:var(--cw);height:calc(var(--cw)*1.4);flex:none;transition:width .15s}
    .slot.tapped{width:calc(var(--cw)*1.4)}
    .slot>.card{position:absolute;left:0;top:0}
    .slot.tapped>.card{transform:translate(calc(var(--cw)*.2),calc(var(--cw)*-.2)) rotate(90deg)}
    .hand .card{--cw:clamp(64px,min(7vw,13vh),112px)}
    .hand.opp .card{--cw:30px;cursor:default}
    .card.opt{outline:3px solid var(--chosen);outline-offset:1px}
    .card.focus{outline:3px solid var(--warn)}
    .card.attacking{outline:3px solid var(--attack)}
    .card.blocking{outline:3px solid var(--block)}
    .card.sick{filter:saturate(.75)}
    .badge{position:absolute;z-index:2;pointer-events:none;font:700 calc(var(--cw)*.15)/1 system-ui,sans-serif;padding:2px 4px;border-radius:4px;background:#000c;color:#fff}
    .badge.pt{right:2px;bottom:2px}
    .badge.ctr{left:2px;top:2px;background:#2d5e2dcc}
    .badge.dmg{right:2px;top:2px;background:#8b1d1dcc}
    .back{background:repeating-linear-gradient(45deg,#3a2a1c,#3a2a1c 6px,#2c2016 6px,#2c2016 12px);border:3px solid #120d09}
    #zoom{position:fixed;right:12px;top:60px;width:min(300px,32vw);pointer-events:none;z-index:50;display:none}
    #zoom.on{display:block}
    #zoom img{width:100%;border-radius:14px;box-shadow:0 8px 30px #000}
    .layout{display:grid;grid-template-columns:1fr minmax(260px,340px);gap:12px;align-items:start}
    .panel{background:var(--panel);border:1px solid var(--line);border-radius:10px;padding:10px}
    .panel h2{font-size:14px;margin:0 0 8px;color:var(--mute);text-transform:uppercase;letter-spacing:.06em}
    .opts{display:flex;flex-direction:column;gap:6px}
    .opts button{text-align:left;min-height:34px}
    .log{font-size:12.5px;color:var(--mute);max-height:34vh;overflow:auto;display:flex;flex-direction:column-reverse}
    .log div{padding:1px 0;border-bottom:1px solid #ffffff08}
    .log .me{color:#cfe7ff}
    .table{background:radial-gradient(ellipse at 50% 50%,var(--felt),var(--table) 75%);border-radius:12px;padding:10px;display:flex;flex-direction:column;gap:8px}
    .bar{display:flex;align-items:center;gap:10px;flex-wrap:wrap;font-size:13px;color:var(--mute)}
    .bar .who{color:var(--ink);font-weight:600}
    .bar .life{font:700 30px/1 system-ui,sans-serif;color:var(--ink);min-width:2ch}
    .pill{border:1px solid var(--line);border-radius:12px;padding:2px 8px;background:#0f1820}
    .pill.turn{color:var(--chosen);border-color:var(--chosen)}
    .row{display:flex;flex-wrap:wrap;gap:8px;align-items:center;min-height:calc(var(--cw)*1.4 + 4px)}
    .row.lands{--cw:clamp(46px,min(5.2vw,7vh),96px);min-height:calc(var(--cw)*1.4 + 4px)}
    .hand{display:flex;gap:6px;overflow-x:auto;padding:4px 0}
    .stack{display:flex;gap:8px;align-items:center;min-height:30px;padding:4px;border:1px dashed var(--line);border-radius:8px}
    .divider{border-top:1px solid #ffffff14}
    .prompt{font-weight:600;margin-bottom:8px}
    .grid2{display:grid;grid-template-columns:1fr 1fr;gap:12px}
    .count{font-variant-numeric:tabular-nums}
    .pool{display:flex;flex-wrap:wrap;gap:4px}
    .pool .card{--cw:58px}
    .col{display:flex;flex-direction:column;gap:6px}
    table.list{border-collapse:collapse;width:100%;font-size:13px}
    table.list td{padding:3px 6px;border-bottom:1px solid #ffffff0d}
    .basics{display:flex;gap:8px;flex-wrap:wrap;align-items:center}
    .basics span{min-width:7ch;display:inline-block}
    .win{font-size:28px;font-weight:700;color:var(--good)}
    .lose{font-size:28px;font-weight:700;color:var(--attack)}
    @media (max-width:800px){.layout{grid-template-columns:1fr}#zoom{display:none!important}}
    """
  end
end
