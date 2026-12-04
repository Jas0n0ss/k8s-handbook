#!/usr/bin/env node
// 扫描 docs/**/*.md 的 Markdown 表格，检查列数、表头、超长单元格和禁用样式。
import fs from 'node:fs'
import path from 'node:path'

const root = path.resolve(new URL('..', import.meta.url).pathname)
const docs = path.join(root, 'docs')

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

function cells(line) {
  return line
    .trim()
    .replace(/^\|/, '')
    .replace(/\|$/, '')
    .replace(/\\\|/g, '\u0000')
    .split('|')
    .map((s) => s.replace(/\u0000/g, '|').trim())
}

const problems = []
for (const file of walk(docs)) {
  const rel = path.relative(root, file)
  const lines = fs.readFileSync(file, 'utf8').split('\n')
  for (let i = 0; i < lines.length - 1; i++) {
    if (!/^\s*\|/.test(lines[i]) || !/^\s*\|?[\s:|-]+\|/.test(lines[i + 1])) continue
    const header = cells(lines[i])
    const sep = cells(lines[i + 1])
    if (header.length !== sep.length) problems.push({ file: rel, line: i + 1, level: 'warn', msg: `表头 ${header.length} 列，分隔行 ${sep.length} 列` })
    if (header.some((h) => !h)) problems.push({ file: rel, line: i + 1, level: 'warn', msg: '表头有空单元格' })
    if (header.length > 6) problems.push({ file: rel, line: i + 1, level: 'warn', msg: `表格 ${header.length} 列 > 6，建议拆表` })
    for (let r = i + 2; r < lines.length && /^\s*\|/.test(lines[r]); r++) {
      const row = cells(lines[r])
      if (row.length !== header.length) problems.push({ file: rel, line: r + 1, level: 'warn', msg: `行 ${row.length} 列，表头 ${header.length} 列` })
      for (const cell of row) {
        if (cell.length > 140) problems.push({ file: rel, line: r + 1, level: 'warn', msg: `单元格 ${cell.length} 字符，过长` })
        if (/white-space\s*:\s*nowrap|style\s*=\s*["'][^"']*width/i.test(cell)) problems.push({ file: rel, line: r + 1, level: 'error', msg: '禁止 nowrap / 固定宽度' })
      }
    }
    // 跳过表体
    while (i + 1 < lines.length && /^\s*\|/.test(lines[i + 1])) i++
  }
}

for (const p of problems) {
  const log = p.level === 'error' ? console.error : console.warn
  log(`${p.level === 'error' ? 'ERROR' : 'warn '} ${p.file}:${p.line}  ${p.msg}`)
}
const errors = problems.filter((p) => p.level === 'error').length
console.log(`\n${errors} error(s), ${problems.length - errors} warning(s)`)
process.exit(errors > 0 ? 1 : 0)
