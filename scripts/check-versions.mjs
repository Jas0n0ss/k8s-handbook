#!/usr/bin/env node
// check-versions.mjs
// 以根目录 versions.json 为准，检查正文与 labs 里的版本是否漂移。
//
// 检查项：
//   1. helm install / upgrade / template 命令：versions.json 收录的 chart 必须带 --version，且与登记值一致
//   2. kindest/node 镜像 tag 与 kubernetes.kindNode 一致
//   3. kubeadm / KubeKey / clusterctl 的集群版本字段与 kubernetes.version（或 kindNode）一致
//
// 用法：
//   node scripts/check-versions.mjs          只检查，有漂移时退出码 1
//   node scripts/check-versions.mjs --fix    按 versions.json 改写漂移的位置
//
// 有意使用其他版本的位置（例如升级章节的起始版本、只支持旧版本的工具）
// 登记在 versions.json 的 exceptions 里：{ "file": "相对路径", "value": "版本" }。

import { readFileSync, writeFileSync, readdirSync, statSync } from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..')
const FIX = process.argv.includes('--fix')
const cfg = JSON.parse(readFileSync(path.join(ROOT, 'versions.json'), 'utf8'))
const charts = cfg.charts ?? {}
const k8s = cfg.kubernetes ?? {}
const exceptions = cfg.exceptions ?? []

const SCAN_DIRS = ['docs', 'labs']
const SKIP_DIRS = new Set(['node_modules', '.git', '.vitepress', 'target', 'vendor'])
const EXT = /\.(md|ya?ml|sh|env|tf|tfvars|example)$|(^|\/)Makefile$/

function walk(dir, out = []) {
  for (const name of readdirSync(dir)) {
    if (SKIP_DIRS.has(name)) continue
    const p = path.join(dir, name)
    const st = statSync(p)
    if (st.isDirectory()) walk(p, out)
    else if (EXT.test(p)) out.push(p)
  }
  return out
}

const isException = (rel, value) => exceptions.some((e) => e.file === rel && e.value === value)

const problems = []
let fixed = 0

// helm 子命令后面跟 release 名（可选）和 chart 引用
const HELM = /helm\s+(?:upgrade\s+--install|upgrade\s+-i|install|upgrade|template)\s+(?:--?[\w-]+\s+\S+\s+)*(?:[\w.-]+\s+)?((?:oci:\/\/)?[\w.-]+(?:\/[\w.-]+)+)/g

function lineOf(text, idx) {
  return text.slice(0, idx).split('\n').length
}

// 从 idx 开始取完整命令（续行 \ 连接），返回 [start, end)
function commandEnd(text, from) {
  let end = from
  for (;;) {
    const nl = text.indexOf('\n', end)
    if (nl === -1) return text.length
    if (text[nl - 1] === '\\') { end = nl + 1; continue }
    return nl
  }
}

for (const file of SCAN_DIRS.flatMap((d) => walk(path.join(ROOT, d)))) {
  const rel = path.relative(ROOT, file)
  let text = readFileSync(file, 'utf8')
  const edits = [] // [start, end, replacement]

  for (const m of text.matchAll(HELM)) {
    const ref = m[1]
    const want = charts[ref]?.version
    if (!want) continue
    const start = m.index
    const end = commandEnd(text, start + m[0].length)
    const cmd = text.slice(start, end)
    const v = /--version[ =]"?([^\s"\\]+)"?/.exec(cmd)
    if (!v) {
      problems.push(`${rel}:${lineOf(text, start)}  ${ref} 没有 --version（应为 ${want}）`)
      edits.push([start + m[0].length, start + m[0].length, ` --version ${want}`])
      continue
    }
    const got = v[1]
    if (got.startsWith('$') || got === want || isException(rel, got)) continue
    problems.push(`${rel}:${lineOf(text, start)}  ${ref} 版本 ${got}，versions.json 为 ${want}`)
    const vs = start + v.index + v[0].indexOf(got)
    edits.push([vs, vs + got.length, want])
  }

  if (k8s.kindNode) {
    for (const m of text.matchAll(/kindest\/node:(v\d+\.\d+\.\d+)/g)) {
      const got = m[1]
      if (got === k8s.kindNode || isException(rel, got)) continue
      problems.push(`${rel}:${lineOf(text, m.index)}  kindest/node:${got}，versions.json 为 ${k8s.kindNode}`)
      const vs = m.index + m[0].indexOf(got)
      edits.push([vs, vs + got.length, k8s.kindNode])
    }
  }

  if (k8s.version) {
    const allowed = new Set([k8s.version, k8s.kindNode].filter(Boolean))
    const RE = /(?:kubernetesVersion:\s*|kube_version:\s*|--kubernetes-version[ =])"?(v\d+\.\d+\.\d+)/g
    for (const m of text.matchAll(RE)) {
      const got = m[1]
      if (allowed.has(got) || isException(rel, got)) continue
      problems.push(`${rel}:${lineOf(text, m.index)}  集群版本 ${got}，versions.json 为 ${k8s.version}`)
      const vs = m.index + m[0].lastIndexOf(got)
      edits.push([vs, vs + got.length, k8s.version])
    }
  }

  if (FIX && edits.length) {
    edits.sort((a, b) => b[0] - a[0])
    for (const [s, e, r] of edits) text = text.slice(0, s) + r + text.slice(e)
    writeFileSync(file, text)
    fixed += edits.length
  }
}

if (problems.length === 0) {
  console.log('版本一致：没有发现漂移')
} else {
  for (const p of problems) console.log(p)
  console.log(`\n${problems.length} 处漂移${FIX ? `，已改写 ${fixed} 处` : '；运行 npm run versions:fix 按 versions.json 改写'}`)
}
process.exit(problems.length && !FIX ? 1 : 0)
