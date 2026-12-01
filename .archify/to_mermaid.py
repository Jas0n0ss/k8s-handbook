#!/usr/bin/env python3
"""把 archify 的 candidate.json 转成 Mermaid 源码（静态图），配色由 Mermaid.vue 的 classDef 统一提供。

- workflow  → flowchart：每条泳道一个 subgraph，节点按类型套 class（frontend / backend / ...）
- sequence  → sequenceDiagram
- lifecycle → stateDiagram-v2
第一行写 `%% title: <标题>`，Mermaid.vue 把它渲染成 archify 风格的标题栏。
"""
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent


def q(text: str) -> str:
    return '"' + text.replace('"', "'") + '"'


def node_label(n: dict) -> str:
    sub = n.get('sublabel')
    label = wrap(n['label'], 14)
    if sub:
        return q(f"<b>{label}</b><br/>{wrap(sub, 16)}")
    return q(f"<b>{label}</b>")


def longest_chain(doc: dict) -> int:
    """忽略回边（role=return 或指向更小列）后，求最长路径上的节点数。"""
    col = {n['id']: n['col'] for n in doc['nodes']}
    adj = {}
    for e in doc.get('edges', []):
        if e.get('role') == 'return' or col[e['to']] < col[e['from']]:
            continue
        adj.setdefault(e['from'], []).append(e['to'])
    memo = {}

    def depth(n, seen=()):
        if n in memo:
            return memo[n]
        if n in seen:
            return 0
        memo[n] = 1 + max((depth(m, seen + (n,)) for m in adj.get(n, [])), default=0)
        return memo[n]

    return max(depth(n['id']) for n in doc['nodes'])


def wrap(text: str, limit: int = 14) -> str:
    """按显示宽度折行（中文算 2），优先在空格、/、+ 处断开。"""
    def w(t):
        return sum(2 if ord(ch) > 0x2E80 else 1 for ch in t)
    if w(text) <= limit:
        return text
    lines, cur = [], ''
    tokens = []
    buf = ''
    for ch in text:
        buf += ch
        if ch in ' /+、，' or ord(ch) > 0x2E80:
            tokens.append(buf)
            buf = ''
    if buf:
        tokens.append(buf)
    for t in tokens:
        if cur and w(cur + t) > limit:
            lines.append(cur.rstrip())
            cur = t.lstrip()
        else:
            cur += t
    if cur:
        lines.append(cur.rstrip())
    # 末行只剩一两个字时并回上一行，避免「合<br/>并」这种断法
    if len(lines) > 1 and w(lines[-1]) <= 2:
        last = lines.pop()
        lines[-1] += last
    return '<br/>'.join(lines)


MAX_CELLS = 5   # 正文栏约 690px，每格约 130px：横向最多 5 格，超出就改纵向


def cell_text(n: dict) -> str:
    text = f"<b>{wrap(n['label'], 14)}</b>" + (f"<br/><small>{wrap(n['sublabel'], 16)}</small>" if n.get('sublabel') else '')
    return text.replace('"', "'")


def block(n: dict) -> str:
    o, c = ('[(', ')]') if n['type'] == 'database' else ('(', ')')
    return f'{n["id"]}{o}"{cell_text(n)}"{c}'


def workflow_grid(doc: dict) -> str:
    """block-beta 网格。横向：泳道是行、步骤是列；放不下时纵向：泳道是列、步骤是行。"""
    nodes = doc['nodes']
    lanes = [l for l in doc['lanes'] if any(n['lane'] == l['id'] for n in nodes)]
    multi = len(lanes) > 1
    used = sorted({n['col'] for n in nodes})
    step = {c: i for i, c in enumerate(used)}                 # 压缩掉空列
    lane_idx = {l['id']: i for i, l in enumerate(lanes)}
    horizontal = len(used) + (1 if multi else 0) <= MAX_CELLS or len(lanes) > MAX_CELLS

    # 同一泳道同一步骤有多个节点时叠放，占用额外的行/列
    slots = {}
    for n in sorted(nodes, key=lambda n: (n['col'], n.get('yOffset', 0))):
        key = (lane_idx[n['lane']], step[n['col']])
        slots.setdefault(key, []).append(n)

    out = [f"%% title: {doc['meta']['title']}", 'block-beta']
    label_classes = []

    def lane_label(l):
        cls = 'laneLabelExc' if l.get('variant') == 'exception' else 'laneLabel'
        label_classes.append(f"  class L_{l['id']} {cls}")
        return f'L_{l["id"]}["{wrap(l["label"], 10)}"]'

    if horizontal:
        out.append(f'  columns {len(used) + (1 if multi else 0)}')
        for l in lanes:
            li = lane_idx[l['id']]
            depth = max(len(slots.get((li, s_), [])) for s_ in range(len(used)))
            for r in range(max(depth, 1)):
                row = []
                if multi:
                    row.append(lane_label(l) if r == 0 else 'space')
                for s_ in range(len(used)):
                    cell = slots.get((li, s_), [])
                    row.append(block(cell[r]) if r < len(cell) else 'space')
                out.append('  ' + ' '.join(row))
    else:
        out.append(f'  columns {len(lanes)}')
        if multi:
            out.append('  ' + ' '.join(lane_label(l) for l in lanes))
        for s_ in range(len(used)):
            depth = max(len(slots.get((li, s_), [])) for li in range(len(lanes)))
            for r in range(max(depth, 1)):
                row = []
                for li in range(len(lanes)):
                    cell = slots.get((li, s_), [])
                    row.append(block(cell[r]) if r < len(cell) else 'space')
                out.append('  ' + ' '.join(row))

    out.extend(label_classes)
    for n in nodes:
        out.append(f"  class {n['id']} {n['type']}")
    for e in doc.get('edges', []):
        label = e.get('label')
        arrow = f'-- "{label}" -->' if label else '-->'
        out.append(f"  {e['from']} {arrow} {e['to']}")
    return '\n'.join(out)


def workflow(doc: dict) -> str:
    nodes = doc['nodes']
    lanes = doc['lanes']
    # 正文栏只有 ~690px：主链不超过 5 级时横排，更长时竖排，保证不被缩小到看不清
    direction = 'LR'  # 统一横排；过宽时由 Mermaid.vue 横向滚动，不缩小到看不清
    out = [f"%% title: {doc['meta']['title']}", f'flowchart {direction}']
    by_lane = {}
    for n in sorted(nodes, key=lambda n: (n['col'], n.get('yOffset', 0))):
        by_lane.setdefault(n['lane'], []).append(n)
    single = len(lanes) == 1
    for lane in lanes:
        members = by_lane.get(lane['id'], [])
        if not members:
            continue
        indent = '  '
        if not single:
            out.append(f"  subgraph L_{lane['id']}[{q(lane['label'])}]")
            indent = '    '
        for n in members:
            shape_open, shape_close = ('[(', ')]') if n['type'] == 'database' else ('(', ')')
            out.append(f"{indent}{n['id']}{shape_open}{node_label(n)}{shape_close}:::{n['type']}")
        if not single:
            out.append('  end')
            if lane.get('variant') == 'exception':
                out.append(f"  class L_{lane['id']} exceptionLane")
    link_styles = []
    for i, e in enumerate(doc.get('edges', [])):
        label = e.get('label')
        variant = e.get('variant', 'default')
        role = e.get('role')
        if variant == 'dashed' or role in ('async',):
            arrow = '-.->' if not label else f'-. {q(label)} .->'
        elif variant == 'emphasis':
            arrow = '==>' if not label else f'== {q(label)} ==>'
        else:
            arrow = '-->' if not label else f'-- {q(label)} -->'
        out.append(f"  {e['from']} {arrow} {e['to']}")
        if variant == 'security' or role == 'error':
            link_styles.append(f'  linkStyle {i} stroke:#e11d48,color:#e11d48')
    out.extend(link_styles)
    return '\n'.join(out)


def sequence(doc: dict) -> str:
    out = [f"%% title: {doc['meta']['title']}", 'sequenceDiagram', '  autonumber']
    for p in doc['participants']:
        label = p['label'] + (f"<br/><small>{p['sublabel']}</small>" if p.get('sublabel') else '')
        out.append(f"  participant {p['id']} as {label}")
    for m in sorted(doc['messages'], key=lambda m: m['y']):
        arrow = '-->>' if m.get('variant') == 'return' else '->>'
        out.append(f"  {m['from']}{arrow}{m['to']}: {m['label']}")
        if m.get('note'):
            out.append(f"  Note over {m['to']}: {m['note']}")
    return '\n'.join(out)


def lifecycle(doc: dict) -> str:
    out = [f"%% title: {doc['meta']['title']}", 'stateDiagram-v2', '  direction LR']
    states = {s['id']: s for s in doc['states']}
    for s in doc['states']:
        desc = s['label'] + (f"<br/><small>{s['sublabel']}</small>" if s.get('sublabel') else '')
        out.append(f'  state "{desc}" as {s["id"]}')
    starts = [s['id'] for s in doc['states'] if s['type'] == 'start'] or [doc['mainPath'][0]]
    out.append(f'  [*] --> {starts[0]}')
    for t in doc['transitions']:
        out.append(f"  {t['from']} --> {t['to']}: {t['label']}")
    for s in doc['states']:
        if s['type'] in ('success', 'failure', 'neutral') and not any(t['from'] == s['id'] for t in doc['transitions']):
            out.append(f"  {s['id']} --> [*]")
    for s in doc['states']:
        out.append(f"  class {s['id']} st_{s['type']}")
    return '\n'.join(out)


def convert(name: str) -> str:
    doc = json.loads((ROOT / name / 'candidate.json').read_text())
    kind = doc['diagram_type']
    return {'workflow': workflow, 'sequence': sequence, 'lifecycle': lifecycle}[kind](doc)


if __name__ == '__main__':
    for n in sys.argv[1:]:
        print(f'===== {n}')
        print(convert(n))
