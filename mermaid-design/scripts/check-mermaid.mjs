#!/usr/bin/env node
// 扫描仓库内的 Mermaid 块，按 mermaid-design 的硬规则做静态检查。
// 用法：node mermaid-design/scripts/check-mermaid.mjs [--strict]
import fs from 'node:fs'
import path from 'node:path'

const root = path.resolve(new URL('../..', import.meta.url).pathname)
const docs = path.join(root, 'docs')
const strict = process.argv.includes('--strict')

function walk(dir) {
  const out = []
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    if (entry.name.startsWith('.')) continue
    const p = path.join(dir, entry.name)
    if (entry.isDirectory()) out.push(...walk(p))
    else if (entry.name.endsWith('.md')) out.push(p)
  }
  return out
}

function em(s) {
  return [...s.replace(/<br\s*\/?>/g, '')].reduce((n, c) => n + (c.charCodeAt(0) > 127 ? 1 : 0.5), 0)
}

function extractBlocks(src) {
  const lines = src.split('\n')
  const blocks = []
  for (let i = 0; i < lines.length; i++) {
    if (!/^\s*```mermaid\s*$/.test(lines[i])) continue
    let j = i + 1
    while (j < lines.length && !/^\s*```\s*$/.test(lines[j])) j++
    blocks.push({ line: i + 1, code: lines.slice(i + 1, j).join('\n') })
    i = j
  }
  return blocks
}

function countFlowchart(code) {
  const ids = new Set()
  let edges = 0
  const subgraphs = (code.match(/^\s*subgraph\s+/gm) || []).length
  const nodeRe = /\b([A-Za-z_][\w-]*)\s*(?:\(\[|\[\(|\[\[|\(\(|\{\{|\[|\(|\{)\s*"/g
  for (const m of code.matchAll(nodeRe)) ids.add(m[1])
  for (const line of code.split('\n')) {
    if (/^\s*(%%|classDef|class\s|style\s|linkStyle|subgraph|end|direction)/.test(line)) continue
    edges += (line.match(/-->|-\.->|==>|---/g) || []).length
  }
  return { nodes: ids.size, edges, subgraphs }
}

const problems = []
for (const file of walk(docs)) {
  const src = fs.readFileSync(file, 'utf8')
  const rel = path.relative(root, file)
  for (const { line, code } of extractBlocks(src)) {
    const add = (level, msg) => problems.push({ file: rel, line, level, msg })
    const title = code.match(/^%%\s*title:\s*(.+)$/m)?.[1]?.trim()
    if (!title) add('error', '缺少 %% title:')
    if (/classDef|^\s*style\s|linkStyle/m.test(code)) add('error', '不要写 classDef/style/linkStyle，宿主会注入')
    const first = code.split('\n').find((l) => l.trim() && !l.trim().startsWith('%%'))
    if (!first) continue
    const type = first.trim().split(/\s+/)[0]
    if (type === 'flowchart' || type === 'graph') {
      const { nodes, edges, subgraphs } = countFlowchart(code)
      const dir = first.trim().split(/\s+/)[1]
      if (nodes > 12) add('warn', `节点 ${nodes} > 12`)
      if (edges > 14) add('warn', `边 ${edges} > 14`)
      if (subgraphs > 3) add('warn', `subgraph ${subgraphs} > 3`)
      if ((dir === 'LR' || dir === 'RL') && nodes > 4) add('warn', `${dir} 有 ${nodes} 个节点，应该用两行或纵向`)
      for (const m of code.matchAll(/\b[A-Za-z_][\w-]*\s*(?:\(\[|\[\(|\[\[|\(\(|\{\{|\[|\(|\{)\s*"([^"]*)"/g)) {
        for (const part of m[1].split(/<br\s*\/?>/)) {
          if (em(part) > 14) add('warn', `节点标签超过 14em：${part.slice(0, 22)}`)
        }
      }
    } else if (type === 'sequenceDiagram') {
      const participants = (code.match(/^\s*(participant|actor)\s+/gm) || []).length
      const messages = (code.match(/^\s*[A-Za-z_][\w-]*\s*(?:->>|-->>|->|-->|-\)|--\))/gm) || []).length
      if (participants > 5) add('warn', `参与者 ${participants} > 5`)
      if (messages > 12) add('warn', `消息 ${messages} > 12`)
    } else if (type === 'stateDiagram-v2' || type === 'stateDiagram') {
      const transitions = (code.match(/-->/g) || []).length
      if (transitions > 10) add('warn', `状态迁移 ${transitions} > 10`)
    }
  }
}

for (const p of problems) {
  const log = p.level === 'error' ? console.error : console.warn
  log(`${p.level === 'error' ? 'ERROR' : 'warn '} ${p.file}:${p.line}  ${p.msg}`)
}
const errors = problems.filter((p) => p.level === 'error').length
const warns = problems.length - errors
console.log(`\n${errors} error(s), ${warns} warning(s)`)
process.exit(errors > 0 || (strict && warns > 0) ? 1 : 0)
