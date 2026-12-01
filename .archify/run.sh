#!/usr/bin/env bash
# 用法：bash .archify/run.sh [name ...]；不带参数时跑全部
cd "$(dirname "$0")/.." || exit 1
A="$HOME/.agents/skills/archify/bin/archify.mjs"
[ -f "$A" ] || A="$HOME/.claude/skills/archify/bin/archify.mjs"
names=("$@")
if [ ${#names[@]} -eq 0 ]; then
  for d in .archify/*/candidate.json; do names+=("$(basename "$(dirname "$d")")"); done
fi
for n in "${names[@]}"; do
  t=$(python3 -c "import json;print(json.load(open('.archify/$n/candidate.json'))['diagram_type'])")
  n_runs=$(find ".archify/$n" -maxdepth 1 -type d -name 'review-*' | wc -l | tr -d ' ')
  out=".archify/$n/review-$((n_runs + 1))"
  res=$(node "$A" finalize "$t" ".archify/$n/candidate.json" "docs/public/diagrams/$n.html" --quality showcase --json --out-dir "$out" 2>/dev/null)
  status=$(printf '%s' "$res" | python3 -c "import json,sys
try:
  d=json.load(sys.stdin); print(d.get('status'), ' | '.join(f\"{x.get('code')}: {str(x.get('message',''))[:140]}\" for x in d.get('diagnostics',[])[:3]))
except Exception as e: print('parse-error', e)")
  echo "$n  $status"
done
