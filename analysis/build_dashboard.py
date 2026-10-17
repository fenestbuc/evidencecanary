#!/usr/bin/env python3
"""Build docs/demo/dashboard.html from the end-to-end evidence ledger (Gate G demo visual).

Input:  docs/demo/e2e-evidence-ledger.txt  (output of `forge test --match-contract EvidenceLifecycleTest -vv`)
Output: docs/demo/dashboard.html            (self-contained: inline SVG, no external assets)

Run from the repo root:  python3 analysis/build_dashboard.py
"""
from __future__ import annotations

import html
import json
import math
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LEDGER = ROOT / "docs" / "demo" / "e2e-evidence-ledger.txt"
OUT = ROOT / "docs" / "demo" / "dashboard.html"
TIERS = ["CANARY", "TIER_25", "TIER_50", "TIER_75", "TIER_100"]


def parse(text: str) -> list[dict]:
    rows, cur, phase = [], None, ""
    for raw in text.splitlines():
        line = raw.strip()
        if line.startswith("=== Phase"):
            phase = "Phase 1: positive" if "Phase 1" in line else "Phase 2: whipsaw"
        elif line.startswith("Manager"):
            cur = {"label": line, "phase": phase}
            rows.append(cur)
        elif cur is not None and (m := re.match(r"(epochsSettled|E\+ \(x1e3\)|E- \(x1e3\)|activeTier|pendingTier|capWad \(ether\)) (\d+)", line)):
            key = {"epochsSettled": "epoch", "E+ (x1e3)": "ep", "E- (x1e3)": "em", "activeTier": "tier",
                   "pendingTier": "pending", "capWad (ether)": "cap"}[m.group(1)]
            cur[key] = int(m.group(2))
    for r in rows:
        r["ep"] = r.get("ep", 0) / 1000
        r["em"] = r.get("em", 0) / 1000
    return rows


def build(rows: list[dict]) -> str:
    a = [r for r in rows if r["label"].startswith("Manager A")]
    b = [r for r in rows if r["label"].startswith("Manager B")]
    data = [{"epoch": r["epoch"], "ep": r["ep"], "em": r["em"], "tier": TIERS[r["tier"]],
             "pending": TIERS[r["pending"]] if r["pending"] else "none", "cap": r["cap"],
             "note": r["label"].replace("Manager A", "").strip(" ()") or r["phase"]} for r in a]
    final_b = b[-1] if b else None
    rows_html = "\n".join(
        f"<tr><td>{d['epoch']}</td><td>{d['ep']:.3f}</td><td>{d['em']:.3f}</td><td>{d['tier']}</td>"
        f"<td>{d['pending']}</td><td>{d['cap']:,}</td><td>{html.escape(d['note'])}</td></tr>" for d in data)
    graduated = next((d for d in data if d["pending"] != "none"), None)
    stepped = next((d for d in data if d["note"] == "after forced de-allocation"), None)
    tiles = [
        ("Manager A graduates", f"epoch {graduated['epoch']}" if graduated else "n/a",
         f"E⁺ {graduated['ep']:.2f} ≥ 20 → TIER_25 queued" if graduated else ""),
        ("Manager B (same market)", f"E⁺ {final_b['ep']:.2f}" if final_b else "n/a", "stays CANARY"),
        ("Manager A after whipsaw", stepped["tier"] if stepped else "n/a", "E⁻ crossed 20 → stepped down; production force-deallocated"),
    ]
    tiles_html = "".join(f'<div class="tile"><div class="k">{html.escape(k)}</div><div class="v">{html.escape(v)}</div>'
                         f'<div class="s">{html.escape(s)}</div></div>' for k, v, s in tiles)
    return TEMPLATE.replace("__DATA__", json.dumps(data)).replace("__ROWS__", rows_html).replace("__TILES__", tiles_html)


TEMPLATE = """<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>EvidenceCanary Evidence Ledger</title>
<style>
:root{--surface:#fcfcfb;--ink:#0b0b0b;--ink2:#52514e;--grid:#e6e5e1;--s1:#2a78d6;--s2:#eb6834;--card:#f4f3f0}
@media (prefers-color-scheme: dark){:root:not([data-theme="light"]){--surface:#1a1a19;--ink:#fff;--ink2:#c3c2b7;--grid:#383835;--s1:#3987e5;--s2:#d95926;--card:#232321}}
:root[data-theme="dark"]{--surface:#1a1a19;--ink:#fff;--ink2:#c3c2b7;--grid:#383835;--s1:#3987e5;--s2:#d95926;--card:#232321}
*{box-sizing:border-box}body{margin:0;background:var(--surface);color:var(--ink);font:15px/1.5 system-ui,-apple-system,Segoe UI,sans-serif}
main{max-width:980px;margin:0 auto;padding:24px 16px 48px}h1{font-size:22px;margin:0 0 4px}p.sub{color:var(--ink2);margin:0 0 20px}
.tiles{display:grid;grid-template-columns:repeat(auto-fit,minmax(220px,1fr));gap:12px;margin-bottom:20px}
.tile{background:var(--card);border-radius:10px;padding:14px}.k{color:var(--ink2);font-size:13px}.v{font-size:24px;font-weight:600}.s{color:var(--ink2);font-size:13px}
.legend{display:flex;gap:18px;color:var(--ink2);font-size:13px;margin:4px 0}.sw{display:inline-block;width:14px;height:3px;border-radius:2px;vertical-align:middle;margin-right:6px}
svg{width:100%;height:auto;display:block}.axis text{fill:var(--ink2);font-size:11px}.grid line{stroke:var(--grid)}
#tip{position:fixed;pointer-events:none;background:var(--card);color:var(--ink);border-radius:8px;padding:8px 10px;font-size:12px;box-shadow:0 2px 10px rgba(0,0,0,.15);display:none}
details{margin-top:18px}table{border-collapse:collapse;width:100%;font-size:13px}th,td{text-align:right;padding:4px 8px;border-bottom:1px solid var(--grid)}th:last-child,td:last-child{text-align:left}
.note{color:var(--ink2);font-size:12px;margin-top:16px}
</style></head><body><main>
<h1>EvidenceCanary: evidence ledger (Manager A)</h1>
<p class="sub">End-to-end run on a real Uniswap v4 PoolManager. Scripted market flow, mock oracle; this shows the mechanism, not real-market alpha.</p>
<div class="tiles">__TILES__</div>
<div class="legend"><span><span class="sw" style="background:var(--s1)"></span>E⁺ (skill evidence)</span><span><span class="sw" style="background:var(--s2)"></span>E⁻ (decay evidence)</span><span>dashed: threshold 20</span></div>
<svg id="chart" viewBox="0 0 900 360" role="img" aria-label="E plus and E minus by settled epoch, log scale"></svg>
<div id="tip"></div>
<details><summary>Table view</summary><table><thead><tr><th>Epoch</th><th>E⁺</th><th>E⁻</th><th>Active tier</th><th>Pending</th><th>Cap (ether)</th><th>Note</th></tr></thead><tbody>
__ROWS__
</tbody></table></details>
<p class="note">Generated by analysis/build_dashboard.py from docs/demo/e2e-evidence-ledger.txt. E⁻ resets to 1 when a tier activates or steps down. Long gaps in the epoch axis are the challenge-delay period, during which the missed epochs were all settled.</p>
</main>
<script>
const D=__DATA__,W=900,H=360,m={l:52,r:110,t:16,b:36},svg=document.getElementById('chart'),tip=document.getElementById('tip');
const xs=D.map(d=>d.epoch),x0=Math.min(...xs),x1=Math.max(...xs);
const ymin=-3,ymax=2;const X=e=>m.l+(e-x0)/(x1-x0)*(W-m.l-m.r);const Y=v=>{const l=Math.log10(Math.max(v,1e-3));return m.t+(ymax-l)/(ymax-ymin)*(H-m.t-m.b)};
const ns='http://www.w3.org/2000/svg',el=(n,a,p=svg)=>{const e=document.createElementNS(ns,n);for(const k in a)e.setAttribute(k,a[k]);p.appendChild(e);return e};
const g=el('g',{class:'grid'}),ax=el('g',{class:'axis'});
for(let p=ymin;p<=ymax;p++){el('line',{x1:m.l,x2:W-m.r,y1:Y(10**p),y2:Y(10**p)},g);const t=el('text',{x:m.l-8,y:Y(10**p)+4,'text-anchor':'end'},ax);t.textContent=p>=0?String(10**p):'1e'+p}
[...new Set(xs)].filter((e,i,a)=>i%2==0||e==x1).forEach(e=>{const t=el('text',{x:X(e),y:H-m.b+18,'text-anchor':'middle'},ax);t.textContent=e});
const lab=el('text',{x:(m.l+W-m.r)/2,y:H-4,'text-anchor':'middle'},ax);lab.textContent='settled epoch';
for(let i=1;i<D.length;i++)if(D[i].epoch-D[i-1].epoch>1){el('rect',{x:X(D[i-1].epoch)+6,y:m.t,width:X(D[i].epoch)-X(D[i-1].epoch)-12,height:H-m.t-m.b,fill:'var(--card)'});
 const bt=el('text',{x:(X(D[i-1].epoch)+X(D[i].epoch))/2,y:m.t+16,'text-anchor':'middle',fill:'var(--ink2)','font-size':11});bt.textContent='challenge delay: '+(D[i].epoch-D[i-1].epoch)+' epochs settled, then TIER_25 activates (E⁻ resets to 1)'}
el('line',{x1:m.l,x2:W-m.r,y1:Y(20),y2:Y(20),stroke:'var(--ink2)','stroke-dasharray':'4 4','stroke-width':1});
const tl=el('text',{x:W-m.r+6,y:Y(20)+4,fill:'var(--ink2)','font-size':11});tl.textContent='threshold 20';
for(const [k,c,name] of [['ep','var(--s1)','E⁺'],['em','var(--s2)','E⁻']]){
 el('path',{d:D.map((d,i)=>((i&&d.epoch-D[i-1].epoch<=1)?'L':'M')+X(d.epoch)+' '+Y(d[k])).join(' '),fill:'none',stroke:c,'stroke-width':2,'stroke-linejoin':'round'});
 D.forEach(d=>el('circle',{cx:X(d.epoch),cy:Y(d[k]),r:4,fill:c,stroke:'var(--surface)','stroke-width':2}));
 const last=D[D.length-1];const t=el('text',{x:X(last.epoch)+8,y:Y(last[k])+(k=='ep'?-6:14),fill:'var(--ink)','font-size':12});t.textContent=name}
const hair=el('line',{y1:m.t,y2:H-m.b,stroke:'var(--ink2)','stroke-width':1,visibility:'hidden'});
svg.addEventListener('mousemove',ev=>{const r=svg.getBoundingClientRect(),px=(ev.clientX-r.left)*W/r.width;let best=D[0];for(const d of D)if(Math.abs(X(d.epoch)-px)<Math.abs(X(best.epoch)-px))best=d;
 hair.setAttribute('x1',X(best.epoch));hair.setAttribute('x2',X(best.epoch));hair.setAttribute('visibility','visible');
 tip.style.display='block';tip.style.left=(ev.clientX+14)+'px';tip.style.top=(ev.clientY+14)+'px';
 tip.innerHTML=`<b>Epoch ${best.epoch}</b><br>E⁺ ${best.ep.toFixed(3)} · E⁻ ${best.em.toFixed(3)}<br>tier ${best.tier}${best.pending!='none'?' (pending '+best.pending+')':''}<br>cap ${best.cap.toLocaleString()} · ${best.note}`});
svg.addEventListener('mouseleave',()=>{tip.style.display='none';hair.setAttribute('visibility','hidden')});
</script></body></html>
"""


if __name__ == "__main__":
    OUT.write_text(build(parse(LEDGER.read_text())))
    print(f"wrote {OUT}")
