#!/usr/bin/env node
// lint-ai-traces.mjs
// 扫 Markdown 里的 AI 写作痕迹，按 explicit / tell / punctuation 三组报结果。
//
// 用法：
//   node lint-ai-traces.mjs [--root <dir>] [--json] [--show-suppressed]
//
// 退出码：
//   2  有 explicit 命中
//   1  只有 tell 或 punctuation 命中
//   0  干净
//   3  参数错误或根目录不存在

import { readdir, readFile, stat } from 'node:fs/promises';
import path from 'node:path';

// ── 扫描范围 ────────────────────────────────────────────────
// 只扫正文目录和三个根文件。其它文件（锁文件、许可证）不参与。
const SCAN_DIRS = ['docs', 'labs'];
const ROOT_FILES = ['README.md', 'CONTENT_GUIDE.md', 'AGENTS.md'];

// 目录名命中即跳过。cache / dist 是 VitePress 构建产物，会重复正文。
const SKIP_DIR_NAMES = new Set(['node_modules', '.git', 'cache', 'dist', '.wrangler']);

// 相对路径包含这些片段也跳过。cache 可能是别处的同名目录，多一层防线。
const SKIP_PATH_PARTS = ['docs/.vitepress/cache', 'docs/.vitepress/dist'];

const SKIP_FILE_NAMES = new Set(['package-lock.json', 'LICENSE']);

// ── explicit：暴露 AI 参与写作或署名的词 ─────────────────────
// 命中这类词说明作者主动交代了 AI 参与，属于硬证据。
// 单独的 AI / LLM / GPT 不算：它们多半是技术名词，见 SUPPRESS_*。
const EXPLICIT_RULES = [
  { rule: 'ai-generated', word: 'AI 生成', source: 'AI\\s*生成', flags: 'gi' },
  { rule: 'by-ai', word: '由 AI', source: '由\\s*AI(?![a-z])', flags: 'gi' },
  { rule: 'ai-assistant', word: 'AI 助手', source: 'AI\\s*助手', flags: 'gi' },
  // “语言模型”在 AI 章节里是术语；在普通章节里出现，多是作者自述。
  { rule: 'language-model', word: '语言模型', source: '语言模型', flags: 'g' },
  { rule: 'chatgpt', word: 'ChatGPT', source: 'ChatGPT', flags: 'gi' },
  { rule: 'gpt', word: 'GPT-4/5', source: 'GPT-?[45](\\.\\d)?', flags: 'gi' },
  { rule: 'claude', word: 'Claude', source: '\\bClaude\\b', flags: 'gi' },
  { rule: 'copilot', word: 'Copilot', source: '\\bCopilot\\b', flags: 'gi' },
  { rule: 'llm-generated', word: 'LLM 生成', source: 'LLM\\s*生成', flags: 'gi' },
  // prompt 在 API 示例里是字段名。只看正文行，且要求同行没有技术名词。
  { rule: 'prompt', word: 'prompt', source: '\\bprompts?\\b', flags: 'gi' },
  // 明确写“本文由 X 生成/撰写/整理”。这条不做技术词过滤。
  { rule: 'authored-by', word: '本文由…生成', source: '本文(由|经)[^\\n]{0,24}?(生成|撰写|整理|润色|翻译)', flags: 'g' },
  // “自动生成”只算正文叙述；指 Helm/Operator 生成密码、证书、清单的不算。
  { rule: 'auto-generated', word: '自动生成', source: '自动生成', flags: 'g' },
];

// ── tell：模板化中文 ───────────────────────────────────────
// 单项词：出现在正文里基本就是套话。按长度倒序匹配，防止“总之”吃掉“总而言之”。
const TEMPLATE_WORDS = [
  '值得注意的是',
  '需要注意的是',
  '总而言之',
  '综上所述',
  '一句话总结',
  '开启新篇章',
  '深入探讨',
  '不难发现',
  '在当今',
  '一站式',
  '让我们',
  '总之',
  '赋能',
  '无缝',
  '强大',
  '极致',
  '助力',
];

// 对比句式：中文 AI 文本的高频骨架，正常技术写作也会用，需人看。
const CONTRAST_RULES = [
  {
    rule: 'not-but',
    word: '不是…而是…',
    // 中间至少留一个字，避免把“而不是”算进来。
    source: '不是[^。；！？\\n]{1,40}?而是',
    flags: 'g',
  },
  {
    rule: 'rather-say',
    word: '与其说…不如说…',
    source: '与其说[^。；！？\\n]{1,40}?不如说',
    flags: 'g',
  },
];

// 顺序词连用：同一段里出现两个以上，就是“首先/其次/最后”的模板骨架。
const SEQUENCE_MARKERS = ['首先', '其次', '最后'];
const SEQUENCE_MIN = 2;

// ── punctuation：破折号、空格、emoji ─────────────────────────
// 同一段 >=3 处破折号才算滥用；一两处是正常中文标点。
const DASH_MIN = 3;

// 注意：✅ ✓ ⚠ 也算 emoji。验证表格里的对勾属于功能性符号，报告里单独说明。
const EMOJI_RE = /[\u{1F000}-\u{1FAFF}\u{2600}-\u{27BF}\u{2B00}-\u{2BFF}]/gu;

// ── 误报过滤 ───────────────────────────────────────────────
// AI 专题页里出现 AI / LLM / prompt 是本章主题，不是写作痕迹。
const AI_CHAPTER_PATH = /(?:^|\/)(?:ai|ai-gpu|ai-gpu-workloads|serverless-ai|serverless-ai-stack)(?:\/|\.md$)/;

// 同行出现这些产品名，说明在讲 AI 基础设施，不是讲自己怎么写文章。
const AI_CONTEXT_WORDS = [
  'OpenAI',
  'Ollama',
  'vLLM',
  'KubeAI',
  'Open WebUI',
  'Dify',
  'Langfuse',
  'KServe',
  'Ray',
  '兼容 API',
  '推理服务',
  '模型服务',
  'API 端点',
];

// “自动生成”的同段技术词。命中任意一个，就按生成器产物处理。
const TECH_PRODUCT_WORDS = [
  '镜像', '密码', '证书', 'Secret', 'secret', 'Token', 'token',
  'Chart', 'chart', 'Helm', 'Operator', 'operator', '控制器', 'controller',
  'CRD', 'YAML', 'yaml', '清单', '脚本', '构建', 'VitePress', 'sidebar',
  '索引', 'Span', 'span', '桶', 'PV', 'PVC', 'Deployment', 'ConfigMap',
  'Service', '看板', '编号', '目录', '页面', '资源', '用户', '账号',
  '注解', '凭据', 'CI',
];

// 受技术语境过滤的规则。authored-by 不在其中：那句话本身就是自述。
const SUPPRESSIBLE_RULES = new Set([
  'ai-generated', 'by-ai', 'ai-assistant', 'language-model',
  'chatgpt', 'gpt', 'claude', 'copilot', 'llm-generated', 'prompt',
]);

const GROUP_ORDER = ['explicit', 'tell', 'punctuation'];

// ── 参数 ───────────────────────────────────────────────────
function parseArgs(argv) {
  const opts = { root: process.cwd(), json: false, showSuppressed: false };
  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i];
    if (arg === '--json') opts.json = true;
    else if (arg === '--show-suppressed') opts.showSuppressed = true;
    else if (arg === '--root') {
      i += 1;
      if (!argv[i]) throw new Error('--root 后面要跟目录');
      opts.root = argv[i];
    } else if (arg === '--help' || arg === '-h') {
      opts.help = true;
    } else {
      throw new Error(`未知参数：${arg}`);
    }
  }
  return opts;
}

// ── 收集文件 ───────────────────────────────────────────────
function shouldSkipPath(rel) {
  if (SKIP_PATH_PARTS.some((p) => rel.includes(p))) return true;
  return false;
}

async function collectFiles(root) {
  const out = [];

  async function walk(relDir) {
    const absDir = path.join(root, relDir);
    const entries = await readdir(absDir, { withFileTypes: true });
    entries.sort((a, b) => a.name.localeCompare(b.name));
    for (const entry of entries) {
      const rel = relDir ? `${relDir}/${entry.name}` : entry.name;
      if (entry.isDirectory()) {
        if (SKIP_DIR_NAMES.has(entry.name)) continue;
        if (shouldSkipPath(rel)) continue;
        await walk(rel);
        continue;
      }
      if (!entry.isFile()) continue;
      if (SKIP_FILE_NAMES.has(entry.name)) continue;
      if (!entry.name.endsWith('.md')) continue;
      if (shouldSkipPath(rel)) continue;
      out.push(rel);
    }
  }

  for (const dir of SCAN_DIRS) {
    try {
      const info = await stat(path.join(root, dir));
      if (info.isDirectory()) await walk(dir);
    } catch {
      // 目录不存在就跳过，方便在子集仓库里复用。
    }
  }

  for (const file of ROOT_FILES) {
    try {
      const info = await stat(path.join(root, file));
      if (info.isFile()) out.push(file);
    } catch {
      // 根文件缺失不作为错误。
    }
  }

  return out;
}

// ── 文本切片 ───────────────────────────────────────────────
// 段落 = 连续非空行。标题、表格行、围栏各算独立块，
// 避免整节文字被当成一段，把破折号计数和误报过滤带偏。
function buildBlockMap(lines) {
  const blocks = [];
  let start = -1;
  let inFence = false;

  const flush = (end) => {
    if (start >= 0) {
      blocks.push({ from: start, to: end, text: lines.slice(start, end + 1).join('\n') });
      start = -1;
    }
  };

  for (let i = 0; i < lines.length; i += 1) {
    const line = lines[i];
    if (/^\s*(`{3,}|~{3,})/.test(line)) {
      flush(i - 1);
      inFence = !inFence;
      continue;
    }
    if (inFence) {
      flush(i - 1);
      continue;
    }
    const isBlank = line.trim() === '';
    const isHeading = /^#{1,6}\s/.test(line);
    const isTable = /^\s*\|/.test(line);
    if (isBlank || isHeading || isTable) {
      flush(i - 1);
      if (isTable) blocks.push({ from: i, to: i, text: line });
      continue;
    }
    if (start < 0) start = i;
  }
  flush(lines.length - 1);

  const map = new Array(lines.length);
  for (const block of blocks) {
    for (let i = block.from; i <= block.to; i += 1) map[i] = block;
  }
  return map;
}

// 上下文取匹配点左右各一段，超长时截断，保留原行内容方便直接改。
function contextOf(line, index, wordLength) {
  const text = line.trim();
  const offset = line.indexOf(line.trimStart());
  const pos = Math.max(0, index - offset);
  const max = 150;
  if (text.length <= max) return text;
  const left = Math.max(0, pos - 50);
  const right = Math.min(text.length, pos + wordLength + 100);
  const head = left > 0 ? '…' : '';
  const tail = right < text.length ? '…' : '';
  return `${head}${text.slice(left, right)}${tail}`;
}

function lineOf(text, index) {
  let n = 1;
  for (let i = 0; i < index; i += 1) if (text.charCodeAt(i) === 10) n += 1;
  return n;
}

// 行内代码换成占位符，避免把 `用户名:哈希` 这类示例当成正文空格问题。
// 占位符不能用空格：替换后两侧中文会连成“中文 空格 中文”。
function stripInlineCode(line) {
  return line.replace(/`[^`]*`/g, (m) => '\uFFFC'.repeat(m.length));
}

function makeMatcher(rule) {
  return new RegExp(rule.source, rule.flags);
}

function overlapSkip(matches) {
  const sorted = [...matches].sort((a, b) => a.index - b.index || b.text.length - a.text.length);
  const kept = [];
  let lastEnd = -1;
  for (const m of sorted) {
    if (m.index < lastEnd) continue;
    kept.push(m);
    lastEnd = m.index + m.text.length;
  }
  return kept.sort((a, b) => a.index - b.index);
}

// ── 误报判定 ───────────────────────────────────────────────
function suppressReason(ruleId, line, blockText, relFile) {
  if (ruleId === 'auto-generated') {
    const hit = TECH_PRODUCT_WORDS.find((w) => blockText.includes(w));
    if (hit) return `同段出现技术词「${hit}」，指生成器产物而非正文写作`;
    return null;
  }
  if (SUPPRESSIBLE_RULES.has(ruleId)) {
    const word = AI_CONTEXT_WORDS.find((w) => line.includes(w));
    if (word) return `同行出现技术名词「${word}」，属于 AI 基础设施语境`;
    if (AI_CHAPTER_PATH.test(relFile)) return '位于 AI/GPU 专题页，词本身是本章主题';
  }
  return null;
}

// ── 单文件扫描 ─────────────────────────────────────────────
function scanText(relFile, rawText, acc) {
  const text = rawText.replace(/^\uFEFF/, '');
  const lines = text.split(/\r?\n/);
  const blockMap = buildBlockMap(lines);

  let inFence = false;
  let fenceChar = '';
  const sequenceSeen = new Set();

  for (let i = 0; i < lines.length; i += 1) {
    const lineNo = i + 1;
    const line = lines[i];

    // 围栏标记本身不入正文；``` 与 ~~~ 分开计。
    const fence = line.match(/^\s*(`{3,}|~{3,})/);
    if (fence) {
      if (!inFence) {
        inFence = true;
        fenceChar = fence[1][0];
      } else if (fence[1][0] === fenceChar) {
        inFence = false;
        fenceChar = '';
      }
      continue;
    }
    if (inFence) continue;

    const block = blockMap[i];
    const blockText = block ? block.text : line;

    for (const rule of EXPLICIT_RULES) {
      const re = makeMatcher(rule);
      const matches = [...line.matchAll(re)];
      if (matches.length === 0) continue;
      const reason = suppressReason(rule.rule, line, blockText, relFile);
      for (const m of matches) {
        const hit = {
          file: relFile,
          line: lineNo,
          group: 'explicit',
          rule: rule.rule,
          word: m[0],
          context: contextOf(line, m.index, m[0].length),
        };
        if (reason) acc.suppressed.push({ ...hit, reason });
        else acc.groups.explicit.push(hit);
      }
    }

    // 单项模板词。先找位置，再按长度去重，避免“总而言之/总之”重复计。
    const templateHits = [];
    for (const word of TEMPLATE_WORDS) {
      let from = 0;
      while (from <= line.length) {
        const at = line.indexOf(word, from);
        if (at < 0) break;
        templateHits.push({ index: at, text: word });
        from = at + word.length;
      }
    }
    for (const m of overlapSkip(templateHits)) {
      acc.groups.tell.push({
        file: relFile,
        line: lineNo,
        group: 'tell',
        rule: 'template-word',
        word: m.text,
        context: contextOf(line, m.index, m.text.length),
      });
    }

    for (const rule of CONTRAST_RULES) {
      const matches = [...line.matchAll(makeMatcher(rule))];
      for (const m of matches) {
        acc.groups.tell.push({
          file: relFile,
          line: lineNo,
          group: 'tell',
          rule: rule.rule,
          word: rule.word,
          context: contextOf(line, m.index, m[0].length),
        });
      }
    }

    // 顺序词：一段只报一次，记在第一个标记所在行。
    if (block && block.from === i) {
      const found = SEQUENCE_MARKERS.filter((w) => block.text.includes(w));
      if (found.length >= SEQUENCE_MIN) {
        const first = Math.min(...found.map((w) => block.text.indexOf(w)));
        acc.groups.tell.push({
          file: relFile,
          line: lineNo,
          group: 'tell',
          rule: 'sequence',
          word: '首先/其次/最后 连用',
          context: `本段含 ${found.join('、')}：${contextOf(block.text, first, 2)}`,
        });
        sequenceSeen.add(relFile);
      }
    }

    // 破折号：按段计数，段首行报一次。
    if (block && block.from === i) {
      const dashCount = (block.text.match(/——/g) || []).length;
      if (dashCount >= DASH_MIN) {
        const at = block.text.indexOf('——');
        acc.groups.punctuation.push({
          file: relFile,
          line: lineNo,
          group: 'punctuation',
          rule: 'dash-abuse',
          word: `—— ×${dashCount}`,
          context: contextOf(block.text, at, 2),
        });
      }
    }

    // 中文多余空格：行内代码先抹掉，只留正文。
    const bare = stripInlineCode(line);
    const spaceRules = [
      /[\u4e00-\u9fff] {2,}[\u4e00-\u9fff]/,
      /[\u4e00-\u9fff] +[，。；：！？、）】」』]/,
      /[（【「『] +[\u4e00-\u9fff]/,
      /[\u4e00-\u9fff] +[\u4e00-\u9fff]/,
    ];
    for (const re of spaceRules) {
      const m = bare.match(re);
      if (!m) continue;
      acc.groups.punctuation.push({
        file: relFile,
        line: lineNo,
        group: 'punctuation',
        rule: 'cjk-space',
        word: '中文多余空格',
        context: contextOf(line, m.index, m[0].length),
      });
      break;
    }

    // emoji：一行报一次，字符去重后拼成命中词。
    const emojis = [...new Set(line.match(EMOJI_RE) || [])];
    if (emojis.length > 0) {
      acc.groups.punctuation.push({
        file: relFile,
        line: lineNo,
        group: 'punctuation',
        rule: 'emoji',
        word: emojis.join(' '),
        context: contextOf(line, line.search(EMOJI_RE), 1),
      });
    }
  }

  return lines.length;
}

// ── 主流程 ─────────────────────────────────────────────────
async function main() {
  let opts;
  try {
    opts = parseArgs(process.argv.slice(2));
  } catch (err) {
    console.error(String(err.message || err));
    return 3;
  }
  if (opts.help) {
    console.log('用法：node lint-ai-traces.mjs [--root <dir>] [--json] [--show-suppressed]');
    console.log('退出码：2 有 explicit；1 只有 tell 或 punctuation；0 干净。');
    return 0;
  }

  const root = path.resolve(opts.root);
  try {
    const info = await stat(root);
    if (!info.isDirectory()) throw new Error('不是目录');
  } catch {
    console.error(`根目录不存在：${root}`);
    return 3;
  }

  const files = await collectFiles(root);
  const acc = {
    groups: { explicit: [], tell: [], punctuation: [] },
    suppressed: [],
  };
  let totalLines = 0;

  for (const rel of files) {
    const raw = await readFile(path.join(root, rel), 'utf8');
    totalLines += scanText(rel, raw, acc);
  }

  const affected = new Set(
    GROUP_ORDER.flatMap((g) => acc.groups[g].map((h) => h.file)),
  );
  let exitCode = 0;
  if (acc.groups.explicit.length > 0) exitCode = 2;
  else if (acc.groups.tell.length > 0 || acc.groups.punctuation.length > 0) exitCode = 1;

  const summary = {
    files: files.length,
    lines: totalLines,
    explicit: acc.groups.explicit.length,
    tell: acc.groups.tell.length,
    punctuation: acc.groups.punctuation.length,
    suppressed: acc.suppressed.length,
    affectedFiles: affected.size,
    exitCode,
  };

  if (opts.json) {
    console.log(JSON.stringify({ root, summary, groups: acc.groups, suppressed: acc.suppressed }, null, 2));
  } else {
    console.log(`根目录：${root}`);
    console.log(`扫描：${summary.files} 个文件，${summary.lines} 行`);
    console.log(`explicit：${summary.explicit}　tell：${summary.tell}　punctuation：${summary.punctuation}`);
    console.log(`受影响文件：${summary.affectedFiles}　已过滤（误报）：${summary.suppressed}`);
    console.log('');

    for (const group of GROUP_ORDER) {
      const hits = acc.groups[group];
      console.log(`== ${group}（${hits.length}）==`);
      if (hits.length === 0) {
        console.log('（无）');
      } else {
        for (const hit of hits) {
          console.log(`${hit.file}:${hit.line}: ${hit.word}: ${hit.context}`);
        }
      }
      console.log('');
    }

    if (opts.showSuppressed) {
      console.log(`== suppressed（${acc.suppressed.length}）==`);
      for (const hit of acc.suppressed) {
        console.log(`${hit.file}:${hit.line}: ${hit.word}: ${hit.reason}`);
      }
      console.log('');
    }
  }

  console.log(`退出码 ${exitCode}`);
  return exitCode;
}

main().then((code) => {
  process.exitCode = code;
});
