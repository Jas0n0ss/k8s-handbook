// 根据 git 提交记录生成 docs/changelog.md（构建前运行，文件不入库）
import fs from 'node:fs'
import path from 'node:path'
import { execSync } from 'node:child_process'
import { fileURLToPath } from 'node:url'

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..')
const REPO = 'https://github.com/Jas0n0ss/k8s-handbook'

let log = ''
try {
  log = execSync('git log --no-merges --date=short --pretty=format:%ad%x09%an%x09%s -n 300', { cwd: ROOT }).toString()
} catch {
  console.warn('无法读取 git log，更新动态为空')
}

const byDate = new Map()
for (const line of log.split('\n').filter(Boolean)) {
  const [date, author, subject] = line.split('\t')
  if (/\[skip ci\]/.test(subject) || /github-actions/.test(author)) continue
  if (!byDate.has(date)) byDate.set(date, [])
  byDate.get(date).push(subject)
}

const escape = (s) => s.replace(/</g, '&lt;').replace(/\{\{/g, '&#123;&#123;')
let md = `---\noutline: false\neditLink: false\nlastUpdated: false\n---\n\n# 更新动态\n\n手册的提交记录，按日期汇总。完整历史见 [GitHub](${REPO}/commits/main)。\n\n`
for (const [date, subjects] of byDate) {
  md += `## ${date}\n\n` + subjects.map((s) => `- ${escape(s)}`).join('\n') + '\n\n'
}
fs.writeFileSync(path.join(ROOT, 'docs', 'changelog.md'), md)
console.log(`changelog: ${byDate.size} days`)
