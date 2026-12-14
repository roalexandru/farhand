#!/usr/bin/env python3
"""Draws the app screens used at the top of the website as SVG, so they stay sharp at any size.

Coordinates are the real captures' pixels: the desktop is demo-desktop.html (1920×1080), the
iPhone screen a landscape session (1800×828), the Android screen a 1080×1920 session with the
keyboard up. Writes site/assets/ui/*.svg.
"""
from pathlib import Path
from xml.sax.saxutils import escape

OUT = Path(__file__).resolve().parents[2] / "site/assets/ui"
SANS = "-apple-system,BlinkMacSystemFont,'SF Pro Text',Roboto,'Segoe UI',sans-serif"


def rect(x, y, w, h, fill, rx=0, extra=""):
    return f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="{rx}" fill="{fill}" {extra}/>'


def text(x, y, s, size=15, fill="#1d1f23", weight=400, anchor="start", extra=""):
    return f'<text x="{x}" y="{y}" font-size="{size}" font-weight="{weight}" fill="{fill}" text-anchor="{anchor}" {extra}>{escape(s)}</text>'


def line(d, stroke="#fff", width=3, fill="none"):
    return f'<path d="{d}" fill="{fill}" stroke="{stroke}" stroke-width="{width}" stroke-linecap="round" stroke-linejoin="round"/>'


def window(x, y, w, h, title):
    o = rect(x, y + 14, w, h, "#000", 14, 'opacity=".32" filter="url(#blur)"') + rect(x, y, w, h, "#fbfbfc", 14)
    o += f'<path d="M{x} {y+48}V{y+14}a14 14 0 0 1 14-14h{w-28}a14 14 0 0 1 14 14v34z" fill="#f1f2f4"/>'
    o += rect(x, y + 47, w, 1, "#e3e5e8")
    for i, c in enumerate(("#ff5f57", "#febc2e", "#28c840")):
        o += f'<circle cx="{x+24.5+i*21}" cy="{y+24}" r="6.5" fill="{c}"/>'
    return o + text(x + 94, y + 30, title, 16, "#3a3d42", 600)


def desktop():
    """The staged Mac desktop, 1920×1080."""
    o = ('<defs><linearGradient id="bg" x1="0" y1="0" x2=".35" y2="1"><stop stop-color="#0b1220"/><stop offset="1" stop-color="#111827"/></linearGradient>'
         '<radialGradient id="g1"><stop stop-color="#0f766e"/><stop offset="1" stop-color="#0f766e" stop-opacity="0"/></radialGradient>'
         '<radialGradient id="g2"><stop stop-color="#4338ca"/><stop offset="1" stop-color="#4338ca" stop-opacity="0"/></radialGradient>'
         '<radialGradient id="g3"><stop stop-color="#0e7490"/><stop offset="1" stop-color="#0e7490" stop-opacity="0"/></radialGradient>'
         '<linearGradient id="bar" x1="0" y1="0" x2="0" y2="1"><stop stop-color="#2DD4BF"/><stop offset="1" stop-color="#14b8a6"/></linearGradient>'
         '<filter id="blur" x="-20%" y="-20%" width="140%" height="150%"><feGaussianBlur stdDeviation="22"/></filter></defs>')
    o += rect(0, 0, 1920, 1080, "url(#bg)")
    o += '<ellipse cx="288" cy="1188" rx="780" ry="520" fill="url(#g1)"/><ellipse cx="1824" cy="-108" rx="660" ry="460" fill="url(#g2)"/><ellipse cx="1344" cy="864" rx="560" ry="370" fill="url(#g3)"/>'
    # menu bar
    o += rect(0, 0, 1920, 34, "#141820", extra='opacity=".45"') + '<circle cx="26" cy="17" r="8" fill="#fff"/>'
    for x, s, w in ((56, "Atlas", 700), (115, "File", 400), (161, "Edit", 400), (210, "View", 400), (265, "Window", 400), (342, "Help", 400)):
        o += text(x, 22, s, 15, "#fff", w)
    o += rect(1707, 8, 18, 18, "#2DD4BF", 5) + text(1748, 22, "100%", 15, "#fff") + text(1808, 22, "Fri 27 Nov  9:41", 15, "#fff")
    # dashboard
    o += window(90, 96, 1060, 690, "Atlas — Product metrics")
    o += rect(90, 144, 200, 628, "#f6f7f9") + rect(290, 144, 1, 642, "#e6e8eb") + rect(102, 162, 176, 34, "#e1f7f3", 8)
    for i, s in enumerate(("Overview", "Activation", "Retention", "Revenue", "Experiments", "Feedback")):
        o += text(114, 184 + i * 35, s, 14, "#0f766e" if i == 0 else "#555", 600 if i == 0 else 400)
    o += text(320, 191, "Overview", 24, weight=700) + text(320, 216, "Last 12 weeks · all platforms", 14, "#7a7f87")
    for x, label, value, up in ((320, "Weekly active users", "48,210", "▲ 12.4%"), (592, "Activation rate", "63.8%", "▲ 3.1 pts"), (864, "Week-4 retention", "41.2%", "▲ 1.7 pts")):
        o += rect(x, 238, 256, 112, "none", 12, 'stroke="#e6e8eb"') + text(x + 19, 270, label, 13, "#7a7f87")
        o += text(x + 19, 309, value, 30, weight=700) + text(x + 19, 335, up, 13, "#0f9d7a", 600)
    o += rect(320, 373, 800, 300, "none", 12, 'stroke="#e6e8eb"') + text(339, 406, "Weekly active users", 13, "#7a7f87")
    for i, pct in enumerate((38, 44, 41, 50, 55, 53, 61, 66, 64, 74, 82, 91)):
        h = round(230 * pct / 100)
        o += rect(338 + i * 64.6, 655 - h, 50.4, h, "#cdeee8" if i < 6 else "url(#bar)", 5)
    # notes
    o += window(1190, 170, 620, 600, "Notes")
    o += text(1224, 275, "Launch checklist", 26, weight=700) + text(1224, 309, "Friday, 27 November", 13, "#8a8f97")
    items = ("Final review of onboarding copy", "Pricing page sign-off", "Release notes drafted",
             "Approve the App Store build", "Send the announcement email", "Watch the metrics dashboard tonight")
    for i, s in enumerate(items):
        y = 346 + i * 37
        done = i < 3
        if done:
            o += f'<circle cx="1234" cy="{y}" r="10" fill="#2DD4BF"/>' + line(f"M1229 {y}l4 4 6-8", width=2.5)
        else:
            o += f'<circle cx="1234" cy="{y}" r="9" fill="none" stroke="#b8bcc3" stroke-width="2"/>'
        o += text(1256, y + 6, s, 17, "#9aa0a8" if done else "#1d1f23", extra='text-decoration="line-through"' if done else "")
    # dock
    o += rect(693, 974, 534, 92, "#fff", 24, 'opacity=".18"')
    for i, (a, b) in enumerate((("#60a5fa", "#2563eb"), ("#fde68a", "#f59e0b"), ("#86efac", "#16a34a"), ("#5eead4", "#0d9488"), ("#f9a8d4", "#db2777"), ("#c4b5fd", "#7c3aed"), ("#e5e7eb", "#9ca3af"))):
        o += f'<linearGradient id="d{i}" x1="0" y1="0" x2="1" y2="1"><stop stop-color="{a}"/><stop offset="1" stop-color="{b}"/></linearGradient>'
        o += rect(707 + i * 74, 989, 62, 62, f"url(#d{i})", 15)
    return o


def svg(name, w, h, body):
    OUT.mkdir(parents=True, exist_ok=True)
    (OUT / name).write_text(f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {w} {h}" width="{w}" height="{h}" font-family="{SANS}">{body}</svg>\n')


def iphone_session():
    o = rect(0, 0, 1800, 828, "#000") + f'<svg x="164" y="0" width="1472" height="828" viewBox="0 0 1920 1080">{desktop()}</svg>'
    o += rect(30, 316, 74, 196, "#000", 37)  # Dynamic Island
    o += line("M974 374v22l5-5 4 9 5-2-4-9h8z", "#fff", 2, "#000")  # pointer
    o += rect(492, 663, 818, 98, "#1d242b", 49, 'opacity=".93"')
    # keyboard
    o += rect(521, 699, 39, 27, "none", 5, 'stroke="#fff" stroke-width="3"')
    for y, xs in ((707, (529, 536, 543, 550)), (713, (529, 536, 543, 550))):
        o += "".join(f'<circle cx="{x}" cy="{y}" r="2" fill="#fff"/>' for x in xs)
    o += line("M532 720h17")
    o += text(626, 725, "⌘", 34, "#fff", 500, "middle") + line("M701 701h8l11 22h8M715 701h13")
    o += line("M789 715l11-11 11 11") + line("M887 701l14 14h-7v10h-14v-10h-7z")
    o += line("M960 712h-6v-16h30v14") + line("M968 714v-9a3 3 0 0 1 6 0v10l12 3c3 1 4 3 3 6l-2 7h-13l-9-11c-2-3 1-5 4-2z")
    for y, cx in ((701, 1066), (713, 1050), (725, 1064)):
        o += line(f"M1043 {y}h30") + f'<circle cx="{cx}" cy="{y}" r="4.5" fill="#1d242b" stroke="#fff" stroke-width="3"/>'
    o += rect(1108, 676, 102, 73, "#f0625d", 36) + text(1159, 722, "End", 26, "#14090a", 600, "middle")
    o += line("M1247 707l12 12 12-12", width=4)
    o += rect(668, 801, 462, 10, "#fff", 5, 'opacity=".25"')  # home indicator
    return o


def android_session():
    o = rect(0, 0, 1080, 1920, "#0f1014")
    o += text(80, 68, "9:41", 38, "#fff", 500)
    o += '<path d="M949 71l-19-23a32 32 0 0 1 38 0z" fill="#fff"/>' + rect(985, 43, 20, 29, "#fff", 3) + rect(990, 38, 10, 6, "#fff")
    o += f'<svg x="0" y="275" width="1080" height="608" viewBox="0 0 1920 1080">{desktop()}</svg>'
    # floating toolbar
    o += rect(150, 700, 780, 148, "#1b1e26", 74, 'opacity=".9"')
    o += line("M212 768l13 13 13-13", width=7)
    o += rect(325, 756, 53, 37, "#f0a937", 6)
    for y, xs in ((766, (336, 346, 356, 366)), (775, (336, 346, 356, 366))):
        o += "".join(rect(x - 3, y - 2, 5, 5, "#1b1e26") for x in xs)
    o += rect(339, 783, 25, 5, "#1b1e26")
    o += rect(456, 746, 43, 58, "#fff", 21) + line("M456 770h43M477 746v24", "#1b1e26", 5)
    o += rect(581, 752, 45, 49, "none", 4, 'stroke="#fff" stroke-width="6"') + rect(592, 746, 23, 13, "#fff", 3)
    o += line("M706 757h24M742 757h10M706 775h10M728 775h24M706 793h20M740 793h12M736 750v14M722 768v14M734 786v14", width=5)
    o += line("M839 759l32 32M871 759l-32 32", "#ff6b6b", 6)
    # key strip
    for x, w, s in ((45, 101, "^"), (180, 115, "⌥"), (324, 110, "⌘"), (471, 101, "⇧"), (601, 141, "esc"), (760, 135, "tab"), (916, 119, "←")):
        o += rect(x, 891, w, 82, "#1b1e26", 18, 'stroke="#5c616c" stroke-width="3"') + text(x + w / 2, 944, s, 36, "#fff", 600, "middle")
    # keyboard
    o += rect(0, 1048, 1080, 872, "#f0f0f7")
    for i, k in enumerate("1234567890"):
        o += text(58 + i * 107, 1128, k, 60, "#1b1c20", 400, "middle")
    for keys, x0, y in (("qwertyuiop", 12, 1185), ("asdfghjkl", 66, 1340), ("zxcvbnm", 172, 1495)):
        for i, k in enumerate(keys):
            x = x0 + i * 107
            o += rect(x, y, 93, 123, "#fff", 18) + text(x + 46.5, y + 80, k, 74, "#1b1c20", 400, "middle")
    o += rect(12, 1495, 146, 123, "#dce1f9", 20) + line("M85 1532l28 28h-14v22H71v-22H57z", "#1b1c20", 6)
    o += rect(921, 1495, 147, 123, "#dce1f9", 20) + line("M961 1558l22-24h38a5 5 0 0 1 5 5v38a5 5 0 0 1-5 5h-38zM990 1548l20 20M1010 1548l-20 20", "#1b1c20", 5)
    o += rect(12, 1649, 146, 124, "#c0c7dc", 62) + text(85, 1726, "?123", 46, "#1b1c20", 500, "middle")
    o += rect(172, 1649, 93, 124, "#dce1f9", 18) + text(218, 1728, ",", 60, "#1b1c20", 500, "middle")
    o += rect(279, 1649, 521, 124, "#fff", 18)
    o += rect(814, 1649, 93, 124, "#dce1f9", 18) + text(860, 1728, ".", 60, "#1b1c20", 500, "middle")
    o += rect(921, 1649, 147, 124, "#afc6ff", 62) + line("M1017 1698v15h-46M985 1699l-14 14 14 14", "#1b1c20", 6)
    o += line("M101 1851l12 12 12-12", "#5f6066", 6) + rect(398, 1884, 284, 10, "#5f6066", 5)
    return o


svg("mac-desktop.svg", 1920, 1080, desktop())
svg("iphone-session.svg", 1800, 828, iphone_session())
svg("android-session.svg", 1080, 1920, android_session())
