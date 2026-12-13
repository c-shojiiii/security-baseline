#!/usr/bin/env bash
# 【共通 セキュリティ検査】CI（GitHub Actions）とローカル（lefthook／手動）で同じ処理を動かす入口。
# 使い方: scripts/run.sh <検査名> [引数]
#   secrets-staged   コミットしようとしている変更だけ、秘密情報の混入を調べる（pre-commit 用・速い）
#   secrets-range    <範囲 例 origin/main..HEAD> の履歴を調べる（PR・pre-push 用）
#   secrets-all      全履歴を調べる（週1・手動）
#   deps             依存パッケージの既知の脆弱性（重大度 7.0 以上で失敗）
#   sast             コードの静的解析（semgrep。ERROR だけ失敗、WARNING は表示のみ）
#   env              環境変数の漏れ（.env の追跡・無視設定・NEXT_PUBLIC_ の名前・ビルド成果物）
#   workflows        GitHub Actions の設定（actionlint・zizmor）
#   all              secrets-all を除く全部（lefthook run security 用）
# 終了コード: 0=問題なし / 1=検査で問題が見つかった / 2=ツールの不具合・未導入（検査できていない）
set -u
BASE_DIR="$(cd "$(dirname "$0")/.." && pwd)"   # 共通リポジトリの場所（ルールの置き場）
ROOT="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"  # 検査される側のPJ
cd "$ROOT" || exit 2

fail=0
need() { command -v "$1" >/dev/null 2>&1 || { echo "✗ $1 が入っていません（brew install $1）" >&2; exit 2; }; }

secrets_cfg() { [ -f .gitleaks.toml ] && echo "--config=.gitleaks.toml" || echo "--config=$BASE_DIR/config/gitleaks.toml"; }

run_secrets_staged() { need gitleaks; gitleaks git --staged --redact --no-banner "$(secrets_cfg)" . ; }
run_secrets_range()  { need gitleaks; gitleaks git --redact --no-banner "$(secrets_cfg)" --log-opts="${1:?範囲が要ります}" . ; }
run_secrets_all()    { need gitleaks; gitleaks git --redact --no-banner "$(secrets_cfg)" . ; }

run_deps() {
  need osv-scanner; need jq
  local files; files=$(find . -type f \( -name pnpm-lock.yaml -o -name package-lock.json -o -name pubspec.lock \) \
    -not -path '*/node_modules/*' -not -path './.next*' 2>/dev/null)
  if [ -z "$files" ]; then echo "- 依存のロックファイルなし（検査対象なし）"; return 0; fi
  local args=(); for f in $files; do args+=("-L" "$f"); done
  local out; out="${TMPDIR:-/tmp}/osv-$$.json"
  osv-scanner scan source "${args[@]}" --format json --output-file "$out" >/dev/null 2>&1
  local rc=$?
  if [ "$rc" -gt 1 ] || [ ! -s "$out" ]; then echo "✗ osv-scanner の実行に失敗（終了コード ${rc}）" >&2; return 2; fi
  # 重大度 7.0 以上（High・Critical）を失敗にする。それ未満は一覧だけ出す。
  local high; high=$(jq '[.results[]?.packages[]?.groups[]? | select((.max_severity // "0" | tonumber) >= 7)] | length' "$out")
  local all;  all=$(jq '[.results[]?.packages[]?.groups[]?] | length' "$out")
  echo "- 依存の脆弱性: 全 ${all} 件（うち High 以上 ${high} 件）"
  jq -r '.results[]?.packages[]? | .package as $p | .groups[]? | select((.max_severity // "0" | tonumber) >= 7) | "  ! \($p.name)@\($p.version)  深刻度 \(.max_severity)  \(.ids[0])"' "$out"
  rm -f "$out"
  [ "$high" -eq 0 ] || return 1
}

run_sast() {
  need semgrep
  local targets=(); for d in src app pages lib components supabase functions web public; do [ -d "$d" ] && targets+=("$d"); done
  [ ${#targets[@]} -gt 0 ] || { echo "- 解析するコードのフォルダなし（スキップ）"; return 0; }
  local cfgs=(-c p/typescript -c p/react -c p/nextjs -c p/owasp-top-ten -c "$BASE_DIR/rules/nextjs-supabase.yml")
  # WARNING 以下は表示だけ（失敗にしない）
  semgrep scan --metrics=off --quiet --severity WARNING --severity INFO "${cfgs[@]}" "${targets[@]}" || true
  # ERROR だけが失敗。終了コード 1=検出あり／それ以上=ツールの不具合
  semgrep scan --metrics=off --quiet --severity ERROR --error "${cfgs[@]}" "${targets[@]}"
  local rc=$?
  if [ "$rc" -eq 1 ]; then return 1; elif [ "$rc" -ge 2 ]; then echo "✗ semgrep の実行に失敗（終了コード ${rc}）" >&2; return 2; fi
}

run_env() { "$BASE_DIR/scripts/check-env.sh"; }

run_workflows() {
  [ -d .github/workflows ] || { echo "- ワークフローなし（スキップ）"; return 0; }
  need actionlint; need zizmor
  local rc=0
  actionlint || rc=1
  # 公式 Actions も含め、全部コミット番号で固定させる（zizmor 既定の unpinned-uses）。例外は PJ の .github/zizmor.yml
  zizmor --offline --min-severity medium .github/workflows || rc=1
  return $rc
}

step() { # 名前 関数 [引数]
  local name="$1"; shift
  echo "== $name"
  "$@"; local rc=$?
  if [ "$rc" -eq 0 ]; then echo "✓ ${name}"; else echo "✗ ${name}（終了コード ${rc}）"; [ "$rc" -gt "$fail" ] && fail=$rc; fi
}

case "${1:-all}" in
  secrets-staged) step "秘密情報（コミット前）" run_secrets_staged ;;
  secrets-range)  step "秘密情報（範囲）" run_secrets_range "${2:-}" ;;
  secrets-all)    step "秘密情報（全履歴）" run_secrets_all ;;
  deps)           step "依存の脆弱性" run_deps ;;
  sast)           step "静的解析" run_sast ;;
  env)            step "環境変数の漏れ" run_env ;;
  workflows)      step "ワークフロー" run_workflows ;;
  all)
    step "環境変数の漏れ" run_env
    step "秘密情報（直近の履歴）" run_secrets_range "$(git rev-parse --verify -q origin/main >/dev/null && echo origin/main..HEAD || echo HEAD~20..HEAD)"
    step "依存の脆弱性" run_deps
    step "静的解析" run_sast
    step "ワークフロー" run_workflows ;;
  *) echo "使い方: run.sh {secrets-staged|secrets-range <範囲>|secrets-all|deps|sast|env|workflows|all}" >&2; exit 2 ;;
esac
exit $fail
