#!/usr/bin/env python3
"""Generate the README architecture diagram, one SVG per colour scheme.

Two files rather than one self-switching file: GitHub strips <style> blocks
from inline SVG, so a `prefers-color-scheme` media query inside the document
is silently dropped. The README pairs them with <picture>, which GitHub does
honour.

  architecture-{light,dark}.svg — the Azure VNet (172.16.0.0/16) and the
                                  OCI VCN (10.0.0.0/16), each with one
                                  private VM, joined by two IPsec tunnels
                                  with BGP: Azure gateway instance 0 to
                                  Oracle headend A, instance 1 to headend
                                  B. The workstation reaches the VMs only
                                  through Run Command and SSH through OCI
                                  Bastion.

Run:  python make_diagram.py
"""

import os

HERE = os.path.dirname(os.path.abspath(__file__))

FONT = "-apple-system, BlinkMacSystemFont, Segoe UI, Helvetica, Arial, sans-serif"

THEMES = {
    "dark": {
        "bg": "#0d1117", "panel": "#161b22", "text": "#e6edf3",
        "muted": "#8b949e", "line": "#58a6ff", "rule": "#30363d",
        "purple": "#c39be8", "green": "#3fb950", "blue": "#58a6ff",
        "amber": "#f2c163", "red": "#ff7b72", "navy": "#c8d6e8",
        "pink": "#f778ba",
    },
    "light": {
        "bg": "#ffffff", "panel": "#f6f8fa", "text": "#1f2328",
        "muted": "#59636e", "line": "#0969da", "rule": "#d1d9e0",
        "purple": "#8250df", "green": "#1a7f37", "blue": "#0969da",
        "amber": "#9a6700", "red": "#cf222e", "navy": "#475467",
        "pink": "#bf3989",
    },
}

# Lucide icon paths, on a 24-unit grid.
ICONS = {
    "globe": ['<circle cx="12" cy="12" r="10"/>',
              '<path d="M12 2a14.5 14.5 0 0 0 0 20 14.5 14.5 0 0 0 0-20"/>',
              '<path d="M2 12h20"/>'],
    "signpost": ['<path d="M12 13v8"/>', '<path d="M12 3v3"/>',
                 '<path d="M18 6a2 2 0 0 1 1.387.56l2.307 2.22a1 1 0 0 1 0 '
                 '1.44l-2.307 2.22A2 2 0 0 1 18 13H6a2 2 0 0 1-1.387-.56l-2.306'
                 '-2.22a1 1 0 0 1 0-1.44l2.306-2.22A2 2 0 0 1 6 6z"/>'],
    "lock": ['<rect width="18" height="11" x="3" y="11" rx="2" ry="2"/>',
             '<path d="M7 11V7a5 5 0 0 1 10 0v4"/>'],
    "server": ['<rect width="20" height="8" x="2" y="2" rx="2" ry="2"/>',
               '<rect width="20" height="8" x="2" y="14" rx="2" ry="2"/>',
               '<line x1="6" x2="6.01" y1="6" y2="6"/>',
               '<line x1="6" x2="6.01" y1="18" y2="18"/>'],
    "refresh": ['<path d="M3 12a9 9 0 0 1 9-9 9.75 9.75 0 0 1 6.74 2.74L21 8"/>',
                '<path d="M21 3v5h-5"/>',
                '<path d="M21 12a9 9 0 0 1-9 9 9.75 9.75 0 0 1-6.74-2.74L3 16"/>',
                '<path d="M8 16H3v5"/>'],
    "badge": ['<path d="M3.85 8.62a4 4 0 0 1 4.78-4.77 4 4 0 0 1 6.74 0 4 4 0 '
              '0 1 4.78 4.78 4 4 0 0 1 0 6.74 4 4 0 0 1-4.77 4.78 4 4 0 0 '
              '1-6.75 0 4 4 0 0 1-4.78-4.77 4 4 0 0 1 0-6.76Z"/>',
              '<path d="m9 12 2 2 4-4"/>'],
    "key": ['<path d="m15.5 7.5 2.3 2.3a1 1 0 0 0 1.4 0l2.1-2.1a1 1 0 0 0 '
            '0-1.4L19 4"/>', '<path d="m21 2-9.6 9.6"/>',
            '<circle cx="7.5" cy="15.5" r="5.5"/>'],
    "split": ['<path d="M16 3h5v5"/>', '<path d="M8 3H3v5"/>',
              '<path d="M12 22v-8.3a4 4 0 0 0-1.172-2.872L3 3"/>',
              '<path d="m15 9 6-6"/>'],
    "network": ['<rect x="16" y="16" width="6" height="6" rx="1"/>',
                '<rect x="2" y="16" width="6" height="6" rx="1"/>',
                '<rect x="9" y="2" width="6" height="6" rx="1"/>',
                '<path d="M5 16v-3a1 1 0 0 1 1-1h12a1 1 0 0 1 1 1v3"/>',
                '<path d="M12 12V8"/>'],
    "cloud": ['<path d="M17.5 19H9a7 7 0 1 1 6.71-9h1.79a4.5 4.5 0 1 1 0 9Z"/>'],
    "files": ['<path d="M20 7h-3a2 2 0 0 1-2-2V2"/>',
              '<path d="M9 18a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2h7l4 4v10a2 2 0 0 '
              '1-2 2Z"/>', '<path d="M3 7.6v12.8A1.6 1.6 0 0 0 4.6 22h9.8"/>'],
}


def _esc(s):
    """Escape text for an SVG text node.

    Args:
        s: Plain text.

    Returns:
        The text with &, < and > escaped.
    """
    return s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")


# ==============================================================================
# Layout
# ==============================================================================
#
# Green edges are the IPsec tunnels, grey solid edges are routing inside each
# network, dashed edges are management commands (no inbound access).
# ==============================================================================

AW, AH = 1860, 670
NH = 96                                    # node height
TITLE_PX, SUB_PX, EDGE_PX = 24, 16, 16

AZ_BOX = (30, 30, 760, 450)                # x, y, w, h
OCI_BOX = (1070, 30, 760, 450)

ROW = 140

# id: (x, y, width, colour key, icon, title, subtitle)
NODES = {
    "az_vm":   (70, ROW, 330, "blue", "server", "Azure VM :80",
                "172.16.1.x · Ubuntu 26.04 · private"),
    "vgw":     (440, ROW, 310, "blue", "lock", "VPN gateway",
                "active-active · ASN 65515"),
    "drg":     (1110, ROW, 310, "red", "lock", "DRG",
                "2 IPSec conns · ASN 31898"),
    "oci_vm":  (1480, ROW, 320, "red", "server", "OCI VM :80",
                "10.0.1.x · Ubuntu 26.04 · private"),
    "bastion": (1480, 350, 320, "red", "key", "OCI Bastion",
                "port-forwarding sessions"),
    "client":  (765, 545, 330, "purple", "globe", "Workstation",
                "terraform · validate.sh"),
}


def _r(nid):
    """Return a node's bounds.

    Args:
        nid: Key into NODES.

    Returns:
        (left, top, right, bottom, centre-x, centre-y).
    """
    x, y, w = NODES[nid][0], NODES[nid][1], NODES[nid][2]
    return x, y, x + w, y + NH, x + w / 2, y + NH / 2


_MID = ROW + NH / 2
_T = [ROW + 28, ROW + 68]

# id: (path, colour key, label, label_x, label_y, anchor, dashed)
EDGES = {
    "e_azrt":  (f"M{_r('az_vm')[2] + 5},{_MID} H{_r('vgw')[0] - 5}", "muted",
                "", 0, 0, "start", False),
    "e_t1":    (f"M{_r('vgw')[2] + 5},{_T[0]} H{_r('drg')[0] - 5}", "green",
                "Tunnel 1 · Azure 0 ↔ Oracle A", 930, ROW - 10, "middle", False),
    "e_t2":    (f"M{_r('vgw')[2] + 5},{_T[1]} H{_r('drg')[0] - 5}", "green",
                "Tunnel 2 · Azure 1 ↔ Oracle B", 930, ROW + NH + 26, "middle", False),
    "e_ocirt": (f"M{_r('drg')[2] + 5},{_MID} H{_r('oci_vm')[0] - 5}", "muted",
                "", 0, 0, "start", False),
    "e_run":   (f"M{_r('client')[0]},593 H{_r('az_vm')[4]} V{_r('az_vm')[3] + 5}",
                "navy", "Azure Run Command", 520, 583, "middle", True),
    "e_bast":  (f"M{_r('client')[2]},593 H{_r('bastion')[4]} V{_r('bastion')[3] + 5}",
                "navy", "SSH through OCI Bastion", 1350, 583, "middle", True),
    "e_bastvm": (f"M{_r('bastion')[4]},{_r('bastion')[1]} V{_r('oci_vm')[3] + 5}", "navy",
                "", 0, 0, "start", True),
}

def node_svg(nid, t):
    """Render one service box: rounded panel, icon, title, subtitle.

    Args:
        nid: Key into NODES.
        t: Theme colours.

    Returns:
        The node's SVG markup.
    """
    x, y, w, key, icon, title, sub = NODES[nid]
    colour = t[key]
    scale = 1.25
    isz = 24 * scale
    ix, iy = x + 20, y + (NH - isz) / 2
    tx = x + 20 + isz + 14
    return "".join([
        f'<rect x="{x}" y="{y}" width="{w}" height="{NH}" rx="10" ry="10" '
        f'fill="{t["panel"]}" stroke="{colour}" stroke-width="2"/>',
        f'<g transform="translate({ix},{iy}) scale({scale})" fill="none" '
        f'stroke="{colour}" stroke-width="2" stroke-linecap="round" '
        f'stroke-linejoin="round">' + "".join(ICONS[icon]) + "</g>",
        f'<text x="{tx}" y="{y + NH/2 - 4}" font-family="{FONT}" '
        f'font-size="{TITLE_PX}" font-weight="600" fill="{t["text"]}">{title}</text>',
        f'<text x="{tx}" y="{y + NH/2 + 22}" font-family="{FONT}" '
        f'font-size="{SUB_PX}" fill="{t["muted"]}">{_esc(sub)}</text>',
    ])


def edge_svg(eid, t):
    """Render one arrow plus its label.

    Args:
        eid: Key into EDGES.
        t: Theme colours.

    Returns:
        The edge's SVG markup.
    """
    d, key, label, lx, ly, anchor, dashed = EDGES[eid]
    colour = t[key]
    dash = ' stroke-dasharray="7 6"' if dashed else ""
    out = (f'<path d="{d}" fill="none" stroke="{colour}" stroke-width="2"'
           f'{dash} marker-end="url(#a_{eid})"'
           + (f' marker-start="url(#a_{eid})"' if key in ("green", "muted") else "")
           + "/>")
    if label:
        out += (f'<text x="{lx}" y="{ly}" text-anchor="{anchor}" '
                f'font-family="{FONT}" font-size="{EDGE_PX}" font-weight="600" '
                f'fill="{colour}">{_esc(label)}</text>')
    return out


def _box(box, label, t, dashed):
    """Render a cloud's outline with its caption.

    Args:
        box: (x, y, width, height).
        label: Caption in the top-left corner.
        t: Theme colours.
        dashed: Dashed outline if True.

    Returns:
        The box's SVG markup.
    """
    x, y, w, h = box
    dash = ' stroke-dasharray="10 8"' if dashed else ""
    return (f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="14" '
            f'fill="none" stroke="{t["rule"]}" stroke-width="2"{dash}/>'
            f'<text x="{x + 20}" y="{y + 30}" font-family="{FONT}" '
            f'font-size="18" font-weight="600" fill="{t["muted"]}">'
            f'{_esc(label)}</text>')


def _legend(t):
    """Render the key: what the edge colours and dashes mean.

    Args:
        t: Theme colours.

    Returns:
        The legend's SVG markup.
    """
    x, y = 1110, 360
    rows = [("green", False, "IPsec tunnel, IKEv2, BGP"),
            ("muted", False, "routing in each network"),
            ("navy", True, "management, no inbound")]
    out = []
    for i, (key, dashed, text) in enumerate(rows):
        yy = y + i * 30
        dash = ' stroke-dasharray="7 6"' if dashed else ""
        out.append(f'<line x1="{x}" y1="{yy}" x2="{x + 50}" y2="{yy}" '
                   f'stroke="{t[key]}" stroke-width="3"{dash}/>')
        out.append(f'<text x="{x + 64}" y="{yy + 6}" font-family="{FONT}" '
                   f'font-size="{EDGE_PX}" fill="{t["text"]}">{_esc(text)}</text>')
    return "".join(out)


def build_architecture(t):
    """Render the whole diagram in one theme.

    Args:
        t: Theme colours.

    Returns:
        A complete SVG document.
    """
    out = [f'<svg xmlns="http://www.w3.org/2000/svg" width="{AW}" height="{AH}" '
           f'viewBox="0 0 {AW} {AH}" role="img" '
           f'aria-label="An Azure VNet, 172.16.0.0/16, and an OCI VCN, '
           f'10.0.0.0/16, each with one private Ubuntu VM serving a page on '
           f'port 80. An active-active Azure VPN gateway and two OCI IPSec '
           f'connections on a dynamic routing gateway are joined by two '
           f'IPsec tunnels, Azure instance 0 to Oracle headend A and '
           f'instance 1 to headend B, each carrying a BGP session. The '
           f'workstation runs Terraform and validate.sh and reaches the VMs '
           f'only through Azure Run Command and SSH through OCI Bastion.">', "<defs>"]
    for eid, spec in EDGES.items():
        out.append(
            f'<marker id="a_{eid}" viewBox="0 0 10 10" refX="9" refY="5" '
            f'markerWidth="5" markerHeight="5" orient="auto-start-reverse">'
            f'<path d="M0,0 L10,5 L0,10 z" fill="{t[spec[1]]}"/></marker>')
    out.append("</defs>")
    out.append(f'<rect width="{AW}" height="{AH}" fill="{t["bg"]}"/>')

    out.append(_box(AZ_BOX, "Azure · eastus · VNet 172.16.0.0/16 · VpnGw1AZ", t, dashed=True))
    out.append(_box(OCI_BOX, "OCI · us-ashburn-1 · VCN 10.0.0.0/16 · no IGW, no NAT", t, dashed=True))
    out.append(_legend(t))
    for eid in EDGES:
        out.append(edge_svg(eid, t))
    for nid in NODES:
        out.append(node_svg(nid, t))
    out.append("</svg>")
    return "".join(out)


def main():
    """Write architecture-light.svg and architecture-dark.svg next to this file."""
    for name, theme in THEMES.items():
        path = os.path.join(HERE, f"architecture-{name}.svg")
        with open(path, "w", encoding="utf-8") as fh:
            fh.write(build_architecture(theme))
        print(f"  architecture-{name}.svg")


if __name__ == "__main__":
    main()
