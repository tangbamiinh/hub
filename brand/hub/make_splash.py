#!/usr/bin/env python3
"""Generate hub-splash-light.svg — the ink-on-white splash mark (Android 12 light theme).

Same geometry as hub-adaptive-foreground.svg, recoloured so it reads on a white splash
background: darker teal→azure gradient, and white cutouts around the two nodes instead of ink.
"""
import math
import os

HERE = os.path.dirname(os.path.abspath(__file__))
CX = CY = 512
RING_R, RING_W, DOT_R = 176, 46, 54
BIG = dict(angle=52, r=48, gap=13)
SMALL = dict(angle=196, r=32, gap=11)
SCALE = 1.30

def node(angle: float, r: int, gap: int, fill: str) -> str:
    a = math.radians(angle)
    return (f'<circle cx="{CX + RING_R * math.cos(a):.1f}" cy="{CY - RING_R * math.sin(a):.1f}" '
            f'r="{r}" fill="{fill}" stroke="#FFFFFF" stroke-width="{gap}"/>')


body = f"""<g transform="translate({CX} {CY}) scale({SCALE}) translate({-CX} {-CY})">
    <circle cx="{CX}" cy="{CY}" r="{RING_R}" fill="none" stroke="url(#splashInk)" stroke-width="{RING_W}"/>
    <circle cx="{CX}" cy="{CY}" r="{DOT_R}" fill="url(#splashInk)"/>
    {node(BIG["angle"], BIG["r"], BIG["gap"], "url(#splashInk)")}
    {node(SMALL["angle"], SMALL["r"], SMALL["gap"], "#2A66C9")}
  </g>"""

svg = f"""<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">
  <defs>
    <linearGradient id="splashInk" gradientUnits="userSpaceOnUse" x1="200" y1="880" x2="830" y2="170">
      <stop offset="0%" stop-color="#0E8F72"/>
      <stop offset="46%" stop-color="#12A79B"/>
      <stop offset="100%" stop-color="#2A66C9"/>
    </linearGradient>
  </defs>
  {body}
</svg>
"""

open(os.path.join(HERE, "hub-splash-light.svg"), "w").write(svg)
print("wrote hub-splash-light.svg")
