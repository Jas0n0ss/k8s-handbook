#!/usr/bin/env python3
"""把「生产级集群部署工具」一章导出为一份独立 Markdown（用于上传飞书等平台）。

- 按侧边栏顺序拼接 index + 各工具页，每页标题降一级
- 开头生成带缩进的目录：一级为章节，二级为各页的「##」小节
- 交互图替换为在线链接；VitePress 容器转成引用块；站内链接补全为在线地址
用法：python3 scripts/export-install-chapter.py [输出路径]
"""
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SITE = 'https://k8s-handbook.pages.dev'
PAGES = ['index', 'kubeadm', 'kubespray', 'kubeasz', 'rke2', 'k3s', 'talos', 'cluster-api']
OUT = Path(sys.argv[1]) if len(sys.argv) > 1 else ROOT / 'exports' / 'k8s-cluster-install.md'

CONTAINER_LABEL = {'info': '说明', 'tip': '提示', 'warning': '注意', 'danger': '警告', 'details': '详情'}


def anchor(text: str) -> str:
    """飞书与 GitHub 风格接近：小写、去标点、空格变 -。"""
    t = re.sub(r'[`*]', '', text).strip().lower()
    t = re.sub(r'[^\w一-鿿\- ]', '', t)
    return re.sub(r'\s+', '-', t)


def convert(md: str, page: str) -> str:
    md = re.sub(r'^---\n.*?\n---\n', '', md, flags=re.S)  # frontmatter
    out, in_code, in_container = [], False, False
    for line in md.split('\n'):
        if line.startswith('```') or line.startswith('````'):
            in_code = not in_code
            out.append(re.sub(r'^(`{3,})(\w+)\s*\[[^\]]*\]', r'\1\2', line))  # 去掉代码块文件名标注
            continue
        if in_code:
            out.append(line)
            continue
        m = re.match(r'^:::\s*(\w+)\s*(.*)$', line)
        if m:
            kind, title = m.group(1), m.group(2).strip()
            label = CONTAINER_LABEL.get(kind, kind)
            out.append(f'> **{title or label}**')
            in_container = True
            continue
        if line.strip() == ':::':
            in_container = False
            out.append('')
            continue
        d = re.match(r'<ArchifyDiagram name="([\w-]+)" title="([^"]*)"\s*/>', line.strip())
        if d:
            line = f'> 交互流程图：[{d.group(2)}]({SITE}/diagrams/{d.group(1)}.html)'
        if line.startswith('#'):
            line = '#' + line  # 每页标题降一级
        # 站内链接补全
        line = re.sub(r'\]\((/[^)\s]*)\)', lambda x: f']({SITE}{x.group(1)})', line)
        line = re.sub(r'\]\((\.\./[^)\s]*|[a-z][\w-]*)\)',
                      lambda x: f']({SITE}/start/install/{x.group(1)})' if not x.group(1).startswith('http') else x.group(0), line)
        out.append(('> ' + line if line else '>') if in_container else line)
    return '\n'.join(out).strip() + '\n'


def main() -> None:
    parts, toc = [], []
    for p in PAGES:
        src = (ROOT / 'docs' / 'start' / 'install' / f'{p}.md').read_text()
        body = convert(src, p)
        h1 = re.search(r'^## (.+)$', body, re.M).group(1)
        toc.append(f'- [{h1}](#{anchor(h1)})')
        code = False
        for line in body.split('\n'):
            if line.startswith('```'):
                code = not code
            if not code and line.startswith('### '):
                sub = line[4:].strip()
                toc.append(f'    - [{sub}](#{anchor(sub)})')  # 二级目录缩进 4 格
        parts.append(body)
    head = ('# 生产级集群部署工具\n\n'
            f'> 本文导出自 K8s 学习手册：{SITE}/start/install/ 。文中交互流程图请点链接在浏览器中打开。\n\n'
            '## 目录\n\n' + '\n'.join(toc) + '\n')
    OUT.parent.mkdir(parents=True, exist_ok=True)
    OUT.write_text(head + '\n---\n\n' + '\n---\n\n'.join(parts))
    print(OUT, sum(1 for _ in OUT.open()), 'lines')


if __name__ == '__main__':
    main()
