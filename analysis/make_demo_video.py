#!/usr/bin/env python3
"""Render the Gate G demo recording (silent, captioned) from real repo artifacts.

Inputs (all produced by the repo, nothing hand-typed):
  1. the output of `forge test --match-contract EvidenceLifecycleTest -vv` (path given as argv[1]);
  2. docs/demo/e2e-evidence-ledger.txt (E+/E- series for the chart);
  3. broadcast/*/11155111/run-latest.json (Sepolia receipts).
Output: docs/demo/evidencecanary-demo.mp4 (1280x720, H.264). Needs Pillow and ffmpeg.

    forge test --match-contract EvidenceLifecycleTest -vv > /tmp/e2e.txt
    python3 analysis/make_demo_video.py /tmp/e2e.txt
"""
from __future__ import annotations

import json
import math
import subprocess
import sys
import tempfile
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "docs" / "demo" / "evidencecanary-demo.mp4"
W, H, FPS = 1280, 720, 10
BG, INK, INK2, CARD = (26, 26, 25), (255, 255, 255), (195, 194, 183), (35, 35, 33)
BLUE, ORANGE, GREEN = (57, 135, 229), (217, 89, 38), (12, 163, 12)
SANS = "/usr/share/fonts/google-noto-vf/NotoSans[wght].ttf"
MONO = "/usr/share/fonts/google-noto-vf/NotoSansMono[wght].ttf"


def font(path: str, size: int, bold: bool = False) -> ImageFont.FreeTypeFont:
    f = ImageFont.truetype(path, size)
    try:
        f.set_variation_by_axes([700 if bold else 400])
    except Exception:
        pass
    return f


F_TITLE, F_H, F_B, F_S = font(SANS, 46, True), font(SANS, 30, True), font(SANS, 24), font(SANS, 18)
F_MONO = font(MONO, 17)


class Reel:
    def __init__(self, tmp: Path):
        self.tmp, self.n = tmp, 0

    def hold(self, img: Image.Image, seconds: float) -> None:
        for _ in range(max(1, int(seconds * FPS))):
            img.save(self.tmp / f"f{self.n:05d}.png")
            self.n += 1


def canvas() -> tuple[Image.Image, ImageDraw.ImageDraw]:
    img = Image.new("RGB", (W, H), BG)
    return img, ImageDraw.Draw(img)


def wrap(d: ImageDraw.ImageDraw, text: str, f, width: int) -> list[str]:
    lines, cur = [], ""
    for word in text.split():
        trial = (cur + " " + word).strip()
        if d.textlength(trial, font=f) <= width:
            cur = trial
        else:
            lines.append(cur)
            cur = word
    return lines + ([cur] if cur else [])


def caption(d: ImageDraw.ImageDraw, text: str) -> None:
    d.rectangle([0, H - 86, W, H], fill=CARD)
    for i, line in enumerate(wrap(d, text, F_S, W - 80)[:3]):
        d.text((40, H - 76 + i * 24), line, font=F_S, fill=INK)


def card(title: str, body: list[str], foot: str = "") -> Image.Image:
    img, d = canvas()
    d.text((60, 70), title, font=F_H, fill=INK)
    y = 140
    for para in body:
        for line in wrap(d, para, F_B, W - 120):
            d.text((60, y), line, font=F_B, fill=INK2 if para.startswith("·") is False else INK)
            y += 34
        y += 14
    if foot:
        caption(d, foot)
    return img


def terminal_frames(reel: Reel, run: list[str]) -> None:
    beats = [
        ("Phase 1", "Evidence: same scripted market for both managers. Narrow manager A beats its hold-control; E+ climbs each fixed epoch."),
        ("Manager B", "Patient manager B, same market: E+ only ~1.7. Same flow, different trust earned."),
        ("after challenge delay", "E+ crossed 20 at epoch 7: TIER_25 was only QUEUED. Production add reverted until the challenge delay passed."),
        ("Phase 2", "Deterioration: whipsaw market. Re-centring a narrow range buys high / sells low vs holding; E- climbs."),
        ("forced de-allocation", "E- crossed 20: rights stepped down to CANARY in the same settlement; a keeper force-deallocated production."),
    ]
    shown: list[str] = ["$ forge test --match-contract EvidenceLifecycleTest -vv", ""]
    cap = "Live run on a real Uniswap v4 PoolManager (Foundry). Market flow is scripted; valuation is a mock oracle."
    rows = (H - 86 - 40) // 22
    for line in run:
        shown.append(line.rstrip())
        for key, text in beats:
            if key in line:
                cap = text
        img, d = canvas()
        for i, ln in enumerate(shown[-rows:]):
            col = GREEN if "[PASS]" in ln else (BLUE if "E+" in ln else (ORANGE if "E-" in ln else INK2))
            d.text((30, 20 + i * 22), ln[:118], font=F_MONO, fill=col)
        caption(d, cap)
        reel.hold(img, 0.3)
    reel.hold(img, 3)


def parse_ledger(text: str) -> list[dict]:
    rows, cur = [], None
    for raw in text.splitlines():
        s = raw.strip()
        if s.startswith("Manager A"):
            cur = {}
            rows.append(cur)
        elif s.startswith("Manager"):
            cur = None
        elif cur is not None:
            for k, key in (("epochsSettled", "epoch"), ("E+ (x1e3)", "ep"), ("E- (x1e3)", "em")):
                if s.startswith(k + " "):
                    cur[key] = int(s.split()[-1]) / (1 if key == "epoch" else 1000)
    return rows


def chart_frames(reel: Reel, data: list[dict]) -> None:
    left, right, top, bottom = 90, W - 140, 60, H - 140
    x0, x1 = data[0]["epoch"], data[-1]["epoch"]
    X = lambda e: left + (e - x0) / (x1 - x0) * (right - left)
    Y = lambda v: top + (2 - math.log10(max(v, 1e-3))) / 5 * (bottom - top)
    for k in range(1, len(data) + 1):
        img, d = canvas()
        d.text((left, 18), "Manager A: E+ (skill) and E- (decay), log scale", font=F_B, fill=INK)
        for p in range(-3, 3):
            d.line([left, Y(10**p), right, Y(10**p)], fill=(56, 56, 53))
            d.text((left - 60, Y(10**p) - 10), f"{10**p:g}", font=F_S, fill=INK2)
        for i in range(1, len(data)):
            if data[i]["epoch"] - data[i - 1]["epoch"] > 1:
                d.rectangle([X(data[i - 1]["epoch"]) + 8, top, X(data[i]["epoch"]) - 8, bottom], fill=CARD)
                d.text((X(data[i - 1]["epoch"]) + 20, top + 10), "challenge delay: missed epochs settled,", font=F_S, fill=INK2)
                d.text((X(data[i - 1]["epoch"]) + 20, top + 32), "then TIER_25 activates (E- resets to 1)", font=F_S, fill=INK2)
        for xx in range(left, right, 14):
            d.line([xx, Y(20), xx + 7, Y(20)], fill=INK2)
        d.text((right + 8, Y(20) - 10), "threshold 20", font=F_S, fill=INK2)
        pts = data[:k]
        for key, col in (("ep", BLUE), ("em", ORANGE)):
            for i in range(1, len(pts)):
                if pts[i]["epoch"] - pts[i - 1]["epoch"] <= 1:
                    d.line([X(pts[i - 1]["epoch"]), Y(pts[i - 1][key]), X(pts[i]["epoch"]), Y(pts[i][key])], fill=col, width=3)
            for p in pts:
                d.ellipse([X(p["epoch"]) - 5, Y(p[key]) - 5, X(p["epoch"]) + 5, Y(p[key]) + 5], fill=col, outline=BG, width=2)
        d.text((left, bottom + 10), f"settled epochs {int(x0)} to {int(x1)}", font=F_S, fill=INK2)
        last = pts[-1]
        caption(d, f"Epoch {int(last['epoch'])}: E+ {last['ep']:.2f}, E- {last['em']:.2f}. Blue crosses 20, so 25% is queued; orange crosses 20, so it steps down immediately.")
        reel.hold(img, 0.8)
    reel.hold(img, 4)


def sepolia_card() -> Image.Image:
    total, ok = 0, 0
    for name in ("DeployFirstHook.s.sol", "DeployEvidenceCanary.s.sol"):
        p = ROOT / "broadcast" / name / "11155111" / "run-latest.json"
        if p.exists():
            r = json.loads(p.read_text())["receipts"]
            total += len(r)
            ok += sum(x["status"] == "0x1" for x in r)
    return card(
        "Deployed and verified on Sepolia (chain 11155111)",
        [
            f"{ok}/{total} transactions successful; contracts Sourcify-verified.",
            "EvidenceVault       0x120b0fd03c0a0ebbf6d1577a6f4e613fba660c38",
            "EvidenceController  0x8525df5878245301645bbe6f45993d29e4d56444",
            "EvidenceHook        0xd5b0bd5e790b763e9c727d51edf8005cdbc08800  (address bits 0x800: beforeAddLiquidity only)",
            "FirstHook (Gate B)  0xa6417f444679cA39981cdA3535C8C08360E44800  (invoked by the real Sepolia PoolManager)",
        ],
        "Every address and transaction link: docs/EVIDENCE_LEDGER.md. CI: 93 tests + Slither green.",
    )


def main() -> None:
    run = Path(sys.argv[1]).read_text().splitlines()
    run = [l for l in run if l.strip() and not l.startswith("Encountered")]
    data = parse_ledger((ROOT / "docs" / "demo" / "e2e-evidence-ledger.txt").read_text())
    with tempfile.TemporaryDirectory() as t:
        reel = Reel(Path(t))
        reel.hold(card("EvidenceCanary", [
            "Evidence-gated capital for Uniswap v4 liquidity managers.",
            "Uniswap Hook Incubator, Cohort 11 · Vaibhav Sharma",
            "Research prototype. Not audited. Mock oracle and scripted market flow in this demo.",
        ]), 5)
        reel.hold(card("Problem", [
            "Curated liquidity scales managers on APY or a short track record.",
            "If a manager can pick its benchmark or which epochs count, false 'skill' reaches 100% (our Monte Carlo).",
        ], "0:00 Problem"), 7)
        reel.hold(card("Mechanism", [
            "Every strategy version starts with canary capital (0.5% of the vault).",
            "Each fixed epoch, the vault holds the same starting inventory untouched as a control.",
            "Evidence = treatment NAV minus control NAV at one oracle snapshot; one observation per epoch; anyone settles.",
            "E+ >= 20/100/500/2500 queues 25/50/75/100% after a challenge delay; E- >= 20 steps down immediately.",
        ], "0:30 Mechanism. The v4 hook (beforeAddLiquidity only) admits vault liquidity only via a one-shot grant; ordinary LPs are never gated."), 10)
        terminal_frames(reel, run)
        chart_frames(reel, data)
        reel.hold(sepolia_card(), 9)
        reel.hold(card("Thesis", [
            "EvidenceCanary is not another liquidity manager.",
            "It is trial-and-capital infrastructure: many managers can compete for Uniswap liquidity without asking LPs to trust APY first.",
            "Stated residual risks: valuation oracle; wash-flow subsidy.",
        ], "github.com/fenestbuc/evidencecanary"), 7)
        subprocess.run(["ffmpeg", "-y", "-loglevel", "error", "-framerate", str(FPS), "-i", f"{t}/f%05d.png",
                        "-c:v", "libx264", "-pix_fmt", "yuv420p", "-crf", "28", str(OUT)], check=True)
    print(f"wrote {OUT} ({reel.n / FPS:.0f}s)")


if __name__ == "__main__":
    main()
