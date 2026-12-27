<img src="screenshots/icon.webp" width="128" height="128" alt="MahoPumice のアイコン">

# MahoPumice

AI ツールや開発環境を並行して使う人のための、Mac の負荷とディスクを見直すメニューバーアプリです。

Claude Code・Codex・Grok Build（Cursor）などを同時に使っていて Mac が重くなったとき、どのツールがどれだけメモリを使っているかを調べ、残った CLI やローカルサーバーを確認しながら終了できます。

![メモリ画面。AI ツールごとの使用量と、選んだツールのプロセスの内訳](screenshots/memory.webp)

*A macOS menu bar app that shows which AI tools and dev processes are using your memory and disk. The UI is currently Japanese only.*

> [!WARNING]
> ファイルの削除やプロセスの終了、Mac の設定変更を行う機能があります。実行前に対象をよく確認し、大切なデータはバックアップしたうえで、自己責任でお使いください。

## できること

- **メモリ**：アプリ別・AI ツール別の使用量、24時間と7日間の履歴、増加傾向の検出、残った AI ツールの CLI の終了
- **ディスク**：使用量の表示と、キャッシュや `node_modules`、Xcode の DerivedData などの整理候補の確認
- **開発環境**：起動中のローカルサーバー、Docker コンテナ、iOS シミュレータの確認と停止
- **一括終了**：作業を終えるときに、選んだアプリと開発環境をまとめて終了
- **常駐アプリ・診断ログ**：常駐プロセスの負荷と、メモリ不足による強制終了の記録の確認
- **バックアップと検索**：`node_modules` などを Time Machine と Spotlight の対象から自動で除外
- **通知**：高負荷や空き容量の不足が続いたときのお知らせ（初期設定はオフ）

![概要画面。CPU・メモリ・ディスクの使用量と、システムの状態](screenshots/overview.webp)

## 動作環境

- macOS 15 以降
- ビルドには Xcode と [XcodeGen](https://github.com/yonaskolb/XcodeGen) が必要です（Xcode 27.3 で確認しています）

## ビルド

ビルド済みのアプリはまだ配布していません。

```sh
brew install xcodegen
git clone https://github.com/Near-Future-Arts-Lab/MahoPumice.git
cd MahoPumice
```

`project.yml` の `DEVELOPMENT_TEAM` を自分のチーム ID に書き換えてから、次を実行します。

```sh
./script/build_and_run.sh
```

補助プログラムは同じチームで署名されたアプリからの接続だけを受け付けるため、署名なしのビルドでは root 権限が必要な機能を使えません。

## 権限とデータの扱い

### root 権限が必要な機能（初期設定はオフ）

次の機能だけが、root で動く補助プログラム（`MahoPumiceHelper`）を使います。設定の「権限」で案内を読み、同意したときだけ登録されます。

- Spotlight の除外の追加と解除
- 「システム設定」側の Spotlight と Time Machine の除外の一覧・追加・削除

Spotlight の除外では、macOS が公開していない設定ファイルを書き換えます。macOS の更新で動かなくなる可能性があります。利用にはフルディスクアクセスの許可も必要です。

補助プログラムの処理は [`MahoPumiceHelper/main.swift`](MahoPumiceHelper/main.swift) と [`Packages/MahoPumiceKit`](Packages/MahoPumiceKit) で確認できます。

### 削除と終了

- 整理候補はゴミ箱へ移動します。「ゴミ箱を空にする」を実行した場合は、元に戻せません。
- プロセスには通常の終了要求（SIGTERM）を送ります。強制終了はしません。

### データ

設定と計測の記録は、この Mac の中だけに保存します。外部のサーバーへ送信する機能はありません。

- `~/Library/Application Support/Maho Pumice/`
- `~/Library/Caches/Maho Pumice/`
- `/Library/Application Support/Maho Pumice/`（補助プログラムを使う場合）

## アンインストール

アプリを削除する前に、次の操作をしてください。先に削除すると、除外の設定や補助プログラムの登録が残ることがあります。

1. root 権限が必要な機能を使っている場合は、設定の「権限」で「オフに戻す…」を押す
2. 設定の「一般」で「ログイン時に起動」をオフにする
3. アプリを終了して削除する

Time Machine の除外も戻す場合は、手順1の前に「バックアップと検索」で「すべて外す」を実行します。

## ライセンス

ソースコードは [MIT ライセンス](LICENSE)で公開しています。

「MahoPumice」の名前とアプリアイコン（`MahoPumice/AppIcon.icon`）は MIT ライセンスの対象外です。改変版を配布する場合は、別の名前とアイコンを使ってください。

Copyright (c) 2026 [Near Future Arts Lab Co., Ltd.](https://kinbi.net/)
