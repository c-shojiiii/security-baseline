#!/usr/bin/env bash
# 【共通 環境変数の漏れ検査】秘密の値がGitやブラウザ向けの成果物に出ていないかを調べる。
# 公開してよい NEXT_PUBLIC_ の変数は、PJ の .security-public-vars（1行1名前）に書く。名前だけでは見抜けないので「許可制」にしている。
set -u
ROOT="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"; cd "$ROOT" || exit 2
bad=0
say() { echo "  ! $*"; bad=1; }

# 1. .env 系がGitに入っていないか（.env.example だけ可）
tracked=$(git ls-files -- '.env' '.env.*' '**/.env' '**/.env.*' | grep -Ev '(^|/)\.env\.(example|sample)$' || true)
[ -z "$tracked" ] || say "Git が追跡している環境ファイル: $(echo "$tracked" | tr '\n' ' ')"

# 2. 実際に無視されるか（.gitignore の書き方ではなく動作で確かめる）
for f in .env .env.local .env.production .env.development.local; do
  git check-ignore -q "$f" || say "$f が .gitignore で無視されていません"
done

# 3. .env.example に本物らしい値が入っていないか（空・ダミー・URL・true/false・数字のみ可）
if [ -f .env.example ]; then
  while IFS= read -r line; do
    val="${line#*=}"; val="${val%\"}"; val="${val#\"}"
    echo "$val" | grep -Eq '^(sk_live_|sk_test_[A-Za-z0-9]{20,}|whsec_[A-Za-z0-9]{20,}|eyJ[A-Za-z0-9_-]{30,}|AKIA[0-9A-Z]{16}|ghp_|github_pat_|xox[bp]-)' \
      && say ".env.example に本物らしい値: ${line%%=*}"
  done < <(grep -E '^[A-Za-z_][A-Za-z0-9_]*=' .env.example)
fi

# 4. NEXT_PUBLIC_ はブラウザに丸見え。秘密っぽい名前は禁止、公開してよいものは許可リストに明記
names=$(grep -rhoE 'NEXT_PUBLIC_[A-Z0-9_]+' --include='*.ts' --include='*.tsx' --include='*.js' --include='*.mjs' --include='*.example' --include='*.md' \
  --exclude-dir=node_modules --exclude-dir=.next --exclude-dir=.git --exclude-dir=.security-baseline . 2>/dev/null | sort -u || true)
allow=""; [ -f .security-public-vars ] && allow=$(grep -Ev '^\s*(#|$)' .security-public-vars)
for n in $names; do
  if echo "$n" | grep -Eiq 'SECRET|SERVICE_ROLE|PRIVATE|PASSWORD|PASSWD|TOKEN|WEBHOOK|ADMIN|_KEY$' && ! echo "$allow" | grep -qx "$n"; then
    say "$n は秘密らしい名前です（公開して良いなら .security-public-vars に書く）"
  fi
done

# 5. サーバー専用の鍵がクライアント側のコードに出ていないか
cl=$(grep -rlE '^\s*["'"'"']use client["'"'"']' --include='*.ts' --include='*.tsx' --exclude-dir=node_modules --exclude-dir=.next src app components 2>/dev/null || true)
for f in $cl; do
  grep -Eq 'SERVICE_ROLE|STRIPE_SECRET|process\.env\.[A-Z_]*(SECRET|PRIVATE)' "$f" && say "クライアント側のファイルがサーバー専用の鍵を参照: $f"
done

# 6. ビルド成果物（ブラウザに配られる分）に秘密の形が混ざっていないか。ビルド前なら「未実施」と明示
pub=""; for d in .next/static out build/web; do [ -d "$d" ] && pub="$pub $d"; done
if [ -z "$pub" ]; then
  echo "  - ビルド成果物なし（成果物の検査は未実施。pnpm build のあとに動かすと検査されます）"
else
  # shellcheck disable=SC2086
  hit=$(grep -rEl 'sk_live_[A-Za-z0-9]{10,}|sk_test_[A-Za-z0-9]{20,}|whsec_[A-Za-z0-9]{20,}|AKIA[0-9A-Z]{16}|-----BEGIN [A-Z ]*PRIVATE KEY|"role":"service_role"|service_role' $pub 2>/dev/null || true)
  [ -z "$hit" ] || say "ブラウザ向けの成果物に秘密の形: $(echo "$hit" | head -5 | tr '\n' ' ')"
fi

[ "$bad" -eq 0 ] && echo "  環境変数の漏れ: 問題なし"
exit $bad
