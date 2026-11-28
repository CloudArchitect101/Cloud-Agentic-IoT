#!/usr/bin/env python3
# Draws docs/images/servo-home-*.svg: where the wiper and the needle sit at the
# servo's 0 degree home (firmware park()), for install step 12.
# Run: python3 scripts/draw-servo-home.py docs/images
import math, sys
out = sys.argv[1] if len(sys.argv) > 1 else 'docs/images'
FONT = "font-family='Helvetica, Arial, sans-serif'"
INK='#1b2430'; MUTED='#5b6573'; RED='#d8402f'; GREEN='#238a4b'; CASE='#e9ebee'; EDGE='#9aa3ad'; BLUE='#2a6fdb'

def pt(cx, cy, r, deg):
    a = math.radians(deg); return cx + r*math.cos(a), cy - r*math.sin(a)

def arc(cx, cy, r, a0, a1, **kw):
    x0,y0 = pt(cx,cy,r,a0); x1,y1 = pt(cx,cy,r,a1)
    large = 1 if abs(a1-a0) > 180 else 0
    sweep = 0 if a1 > a0 else 1
    attrs = ' '.join(f"{k.replace('_','-')}='{v}'" for k,v in kw.items())
    return f"<path d='M{x0:.1f},{y0:.1f} A{r},{r} 0 {large} {sweep} {x1:.1f},{y1:.1f}' fill='none' {attrs}/>"

def text(x, y, s, size=15, color=INK, weight='normal', anchor='start'):
    return f"<text x='{x}' y='{y}' {FONT} font-size='{size}' font-weight='{weight}' fill='{color}' text-anchor='{anchor}'>{s}</text>"

def arrowhead(x, y, deg, color, size=10):
    # deg = direction of travel (math degrees)
    a = math.radians(deg)
    p = [(x, y)]
    for off in (150, -150):
        b = a + math.radians(off)
        p.append((x + size*math.cos(b), y - size*math.sin(b)))
    return f"<polygon points='{' '.join(f'{u:.1f},{v:.1f}' for u,v in p)}' fill='{color}'/>"

def steps(x, y, lines):
    s = []
    for i, l in enumerate(lines):
        yy = y + i*30
        s.append(f"<circle cx='{x+11}' cy='{yy-5}' r='11' fill='{INK}'/>")
        s.append(text(x+11, yy, str(i+1), 13, '#fff', 'bold', 'middle'))
        s.append(text(x+30, yy, l, 15))
    return '\n'.join(s)

W, H = 1000, 520
def wrap(body, title, desc):
    return f"""<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 {W} {H}' width='{W}' height='{H}' role='img' aria-labelledby='t d'>
<title id='t'>{title}</title><desc id='d'>{desc}</desc>
<rect width='{W}' height='{H}' rx='14' fill='#f7f8fa'/>
{body}
</svg>
"""

def monitored():
    b = []
    b.append(text(40, 50, 'Monitored device: fit the wiper at 0° (home)', 24, INK, 'bold'))
    b.append(text(40, 78, 'Seen from the wiper end of the hub, with the cuff on a table and the arm side down.', 15, MUTED))
    cx, cy = 300, 330
    # arm / cuff surface
    b.append(f"<path d='M70,440 Q300,400 530,440 L530,490 L70,490 Z' fill='#f1d3c2' stroke='{EDGE}'/>")
    b.append(text(300, 475, 'ARM SIDE: the wiper never points here', 14, '#8a4b33', 'bold', 'middle'))
    # hub end
    b.append(f"<rect x='{cx-70}' y='{cy-55}' width='140' height='110' rx='10' fill='{CASE}' stroke='{EDGE}' stroke-width='2'/>")
    b.append(text(cx, cy+44, 'hub end wall', 12, MUTED, 'normal', 'middle'))
    # sweep arc ghost 0 -> 180 over the top
    b.append(arc(cx, cy, 150, 180, 0, stroke=RED, stroke_width=3, stroke_dasharray='7 7', opacity='0.7'))
    ex, ey = pt(cx, cy, 150, 0); b.append(arrowhead(ex, ey, -90, RED, 12))
    # ghost 90 and 180
    for deg, lab in ((90, '90°: mid sweep, straight out'), (0, '180°')):
        x1, y1 = pt(cx, cy, 120, deg)
        b.append(f"<line x1='{cx}' y1='{cy}' x2='{x1:.1f}' y2='{y1:.1f}' stroke='{RED}' stroke-width='8' stroke-linecap='round' opacity='0.25'/>")
    lx, ly = pt(cx, cy, 175, 90); b.append(text(lx, ly-2, '90°: mid sweep, straight out from the arm', 14, RED, 'normal', 'middle'))
    lx, ly = pt(cx, cy, 165, 0); b.append(text(lx+4, ly+5, '180°', 14, RED))
    # wiper at 0 (pointing left along the arm)
    x1, y1 = pt(cx, cy, 120, 180)
    b.append(f"<line x1='{cx}' y1='{cy}' x2='{x1:.1f}' y2='{y1:.1f}' stroke='{RED}' stroke-width='10' stroke-linecap='round'/>")
    b.append(f"<rect x='{x1-22:.1f}' y='{y1-22:.1f}' width='30' height='44' rx='4' fill='{RED}'/>")
    b.append(text(x1-7, y1+9, '!', 26, '#fff', 'bold', 'middle'))
    b.append(f"<circle cx='{cx}' cy='{cy}' r='13' fill='#fff' stroke='{INK}' stroke-width='3'/>")
    b.append(f"<circle cx='{cx}' cy='{cy}' r='3' fill='{INK}'/>")
    b.append(text(60, 250, '0°: FIT HERE', 16, INK, 'bold'))
    b.append(text(60, 268, 'tile to one side', 13, MUTED))
    b.append(text(cx+20, cy-12, 'servo shaft', 12, MUTED))
    # steps
    b.append(text(590, 140, 'How to fit it', 18, INK, 'bold'))
    b.append(steps(590, 180, [
        'Cuff off your arm, board plugged in.',
        'Wait 10 s: the servo goes to 0° and holds.',
        'Press the horn straight on, tile to one side.',
        'Don’t twist it or turn the shaft by hand.',
        'Off by a bit? Pull off, move one tooth (~17°).',
        'Fix it with the horn’s screw.',
        'Warm the sensor: it must swing up, not',
    ]))
    b.append(text(620, 390, 'toward the arm. If not, fit it on the other side.', 15))
    b.append(f"<rect x='590' y='420' width='370' height='58' rx='8' fill='#fff' stroke='{EDGE}'/>")
    b.append(text(606, 444, 'Every start, update or rollback, and every stop,', 13, MUTED))
    b.append(text(606, 464, 'sends the servo back to this 0° home.', 13, MUTED))
    return wrap('\n'.join(b), 'Monitored device: where the wiper sits at 0 degrees',
        'End view of the hub with the arm side down. At 0 degrees, the home position, the red "!" wiper points to one side along the arm. It sweeps up through 90 degrees, straight out from the arm, to 180 degrees on the other side, and never points toward the arm. Steps: cuff off the arm, board plugged in, wait 10 seconds, press the horn straight on with the tile to one side, do not twist, move one tooth if it is off, fix with the screw, warm the sensor to check it swings up.')

def gauge():
    b = []
    b.append(text(40, 50, 'Corp ticket gauge: fit the needle at 0° (home)', 24, INK, 'bold'))
    b.append(text(40, 78, 'Seen from the front, bell on the left (the default bell-left parts).', 15, MUTED))
    cx, cy = 300, 300; R = 170
    a0, a1 = -45, 135
    b.append(f"<path d='M{cx-200},{cy+40} L{cx-200},{cy+150} L{cx+200},{cy+150} L{cx+200},{cy+40} A200,200 0 0 0 {cx-200},{cy+40} Z' fill='#bdbbb5' stroke='{EDGE}'/>".replace(f"A200,200 0 0 0 {cx-200},{cy+40}", f"L{cx+200},{cy-20} A205,205 0 0 0 {cx-200},{cy-20} L{cx-200},{cy+40}"))
    b.append(arc(cx, cy, R, a0+8, a1-5, stroke=RED, stroke_width=12, opacity='0.9'))
    ex, ey = pt(cx, cy, R-24, 115); b.append(arrowhead(ex, ey, 205, RED, 13))
    # CLEAR mark
    x0, y0 = pt(cx, cy, R-12, a0); x1, y1 = pt(cx, cy, R+12, a0)
    b.append(f"<line x1='{x0:.1f}' y1='{y0:.1f}' x2='{x1:.1f}' y2='{y1:.1f}' stroke='{GREEN}' stroke-width='9'/>")
    b.append(text(cx+92, cy+140, 'CLEAR', 22, GREEN, 'bold', 'end'))
    # bell
    bx, by = pt(cx, cy, R+5, a1+8)
    b.append(f"<path d='M{bx-16:.1f},{by+16:.1f} Q{bx-14:.1f},{by-14:.1f} {bx:.1f},{by-16:.1f} Q{bx+14:.1f},{by-14:.1f} {bx+16:.1f},{by+16:.1f} Z' fill='{INK}'/>")
    b.append(text(bx-30, by-24, 'bell', 13, MUTED))
    # ghost needle at the bell end
    gx, gy = pt(cx, cy, R-25, a1)
    b.append(f"<line x1='{cx}' y1='{cy}' x2='{gx:.1f}' y2='{gy:.1f}' stroke='{INK}' stroke-width='8' stroke-linecap='round' opacity='0.18'/>")
    b.append(text(110, 250, '180°: rings the bell', 13, MUTED))
    # needle at 0
    nx, ny = pt(cx, cy, R-22, a0)
    b.append(f"<line x1='{cx}' y1='{cy}' x2='{nx:.1f}' y2='{ny:.1f}' stroke='{INK}' stroke-width='9' stroke-linecap='round'/>")
    b.append(f"<circle cx='{cx}' cy='{cy}' r='16' fill='{INK}'/>")
    b.append(text(cx+40, cy-6, '0°: FIT HERE,', 16, INK, 'bold'))
    b.append(text(cx+40, cy+12, 'needle on CLEAR', 14, INK))
    # steps
    b.append(text(590, 140, 'How to fit it', 18, INK, 'bold'))
    b.append(steps(590, 180, [
        'No open Cases in the queue, board plugged in.',
        'Wait 10 s: the servo goes to 0° and holds.',
        'Press the horn straight on, pointing at CLEAR.',
        'Don’t twist it or turn the shaft by hand.',
        'Off by a bit? Pull off, move one tooth (~17°).',
        'Screw the needle on over the horn.',
        'Create a test Case: it must swing up toward',
    ]))
    b.append(text(620, 390, 'the bell. If not, it needs the bell-right parts.', 15))
    b.append(f"<rect x='590' y='420' width='370' height='58' rx='8' fill='#fff' stroke='{EDGE}'/>")
    b.append(text(606, 444, 'Every start, update or rollback, and every stop,', 13, MUTED))
    b.append(text(606, 464, 'sends the needle back to CLEAR.', 13, MUTED))
    return wrap('\n'.join(b), 'Corp ticket gauge: where the needle sits at 0 degrees',
        'Front view of the dial with the bell on the left. At 0 degrees, the home position, the needle points at the green CLEAR mark at the lower right. With open Cases it sweeps anticlockwise over the top to 180 degrees, where its hammer hits the bell. Steps: no open Cases, board plugged in, wait 10 seconds, press the horn straight on pointing at CLEAR, do not twist, move one tooth if it is off, screw the needle on, create a test Case to check it swings toward the bell.')

open(f'{out}/servo-home-monitored-device.svg','w').write(monitored())
open(f'{out}/servo-home-corp-gauge.svg','w').write(gauge())
