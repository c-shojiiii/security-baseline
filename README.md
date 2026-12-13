# security-baseline（全プロジェクト共通のセキュリティ検査）

公開リポジトリ。中身は検査のルールとスクリプトだけで、秘密の値は入れない。

## 考え方
- **ローカル＝送る前の関所**（コミット前・プッシュ前に自動、手動でも1コマンド）。
- **GitHub＝送ったあとの検知**（PR・main・週1）。無料の非公開リポジトリでは、赤でもマージを機械的には止められない。赤なら手動でマージしない。
- どちらも同じ `scripts/run.sh` を使う。ツールの版は CI で固定。

## 検査の中身
| 検査 | ツール | 失敗にする条件 |
|---|---|---|
| 秘密情報の混入 | gitleaks | 1件でも（作り物の値は PJ の `.gitleaksignore` に理由つきで） |
| 依存の脆弱性 | osv-scanner（pnpm-lock・package-lock・pubspec.lock） | 深刻度 7.0（High）以上 |
| 静的解析 | semgrep（nextjs・typescript・react・owasp＋自作 `rules/`） | ERROR のみ。WARNING は表示だけ |
| 環境変数の漏れ | `scripts/check-env.sh` | .env の追跡・無視漏れ、秘密っぽい NEXT_PUBLIC_、クライアントでの鍵参照、成果物への混入 |
| ワークフロー | actionlint・zizmor | 未固定の Action、広すぎる権限など |

終了コード: 0=問題なし／1=問題あり／2=ツールの不具合（検査できていない）。

## ローカルの使い方
1. 一度だけ: `brew install gitleaks osv-scanner semgrep lefthook actionlint zizmor jq`
2. このリポジトリを `~/01_Chifumi/01_work/projects/security-baseline` に置く（別の場所なら環境変数 `SECURITY_BASELINE`）。
3. 各PJで一度だけ `lefthook install`（新しくクローンしたら毎回）。
4. 手動で全部: `lefthook run security`、または `~/01_Chifumi/01_work/projects/security-baseline/scripts/run.sh all`。

各PJの `lefthook.yml`:
```yaml
extends:
  - ${SECURITY_BASELINE:-$HOME/01_Chifumi/01_work/projects/security-baseline}/lefthook-security.yml
```
（lefthook が `extends` の環境変数を解決しない場合は、絶対パスで書く。）

## GitHub の使い方（各PJ）
`.github/workflows/security.yml`:
```yaml
name: Security
on:
  pull_request:
  push:
    branches: [main]
  schedule:
    - cron: "0 20 * * 0"   # 毎週月曜 5時（日本時間）
  workflow_dispatch:
permissions: {}
jobs:
  security:
    permissions:
      contents: read
    uses: c-shojiiii/security-baseline/.github/workflows/security.yml@<コミット番号>
    with:
      baseline_ref: <同じコミット番号>
```
コミット番号は Dependabot（github-actions）が更新の PR で知らせる。`uses` と `baseline_ref` は必ず同じ番号にする。

## PJ に置く任意のファイル
- `.gitleaks.toml`（なければ共通の既定）、`.gitleaksignore`（過去の作り物の検出を理由つきで除外）
- `.security-public-vars`（公開して良い NEXT_PUBLIC_ の名前。例 `NEXT_PUBLIC_VAPID_PUBLIC_KEY`）

## 秘密を送ってしまったら
1. その鍵をすぐ失効・再発行する（履歴から消しても、一度出た鍵は使えない前提）。
2. その後で履歴から消す。

## 更新のしかた
- ツールの版は `workflow-src/security.yml` の env と pipx の版。更新したら、かえりみちで試してから他のPJへ。
- Action は40桁のコミット番号で固定し、版をコメントに残す。
