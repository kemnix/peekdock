# PeekDock

Automatically capture slides from Zoom meetings — right from your MacBook's notch.

![PeekDock](icon.png)

## What it does

PeekDock watches your Zoom window during a meeting and saves a copy of every slide as it changes. No more frantic screenshots, no more asking the presenter to share the deck afterwards.

When the meeting ends, a review window opens so you can pick the slides you actually want and export them as individual PNG images or a single PDF.

The app lives quietly in your MacBook's notch as a pair of animated eyes — glanceable, unobtrusive, and out of your way.

## Features

- **Automatic capture** — detects slide changes and saves each new one
- **Region selection** — drag to mark just the slide area and ignore the speaker tile
- **Notch indicator** — animated eyes show what PeekDock is doing
  - *Idle*: drifting (Zoom isn't running)
  - *Focused*: still (Zoom is running, capture is paused)
  - *Active*: squinting (capture in progress)
- **Post-capture review** — select, reorder, and export only the slides you want
- **PNG or PDF export** — separate images or one combined document
- **Menu bar access** — quick controls from the system menu bar
- **English & Japanese** — follows your macOS system language on first launch, switchable any time from the menu bar (PeekDock → Language)

## Requirements

- macOS 15.0 (Sequoia) or later
- A MacBook with a notch is recommended (the indicator UI is designed for it)
- Zoom

## Installation

1. Download the latest `peekdock_v2.0.0.zip` from the [Releases page](https://github.com/kemnix/peekdock/releases) and unzip it.
2. Move `PeekDock.app` into your `Applications` folder.
3. **First launch** — PeekDock is not notarized by Apple, so macOS Gatekeeper will block it by default. Use one of the following (only needed once):
   - Open `PeekDock.app` once and dismiss the warning, then go to **System Settings → Privacy & Security**, scroll down and click **Open Anyway** next to the PeekDock message, and confirm. (On macOS 15 the old right-click → Open shortcut no longer bypasses Gatekeeper.)
   - Or, in Terminal: `xattr -dr com.apple.quarantine /Applications/PeekDock.app`
4. Follow the onboarding screen, then grant **Screen Recording** permission when prompted:
   System Settings → Privacy & Security → Screen Recording → enable PeekDock.

## Usage

1. **Launch PeekDock.** The animated eyes appear in your notch.
2. **Start a Zoom meeting.** The eyes switch to *focused*.
3. **Click Capture** in the notch panel. A 16:9 area is pre-selected on a snapshot of the Zoom window — drag outside it to draw a new area, drag inside it to move it, or drag a corner to resize. Press `Enter` to confirm (or `Esc` to cancel).
4. **Sit back.** Each time the slide changes and settles, PeekDock saves it (transitions and animations are skipped). The notch shows a running slide count.
5. **Click Stop** when you're done — or just leave the meeting or quit Zoom. The review window opens automatically.
6. **Pick and export.** Click a slide to preview it, use its checkbox (or `Space`) to include/exclude it, drag rows to reorder, then export as PNG or PDF. If the export fails, the window stays open so you can retry.

### Keyboard shortcuts

| Action | Shortcut |
|--------|----------|
| Confirm region | `Enter` |
| Cancel region | `Esc` |
| Include/exclude slide in review | `Space` |
| Navigate slides in review | Arrow keys |
| Quit | `⌘Q` |

## Where are my slides?

While a session is running, captures are stored in `~/Library/Application Support/PeekDock/sessions/`. Once you export from the review window, files go to the folder you choose (PeekDock remembers it; the default is `~/Downloads`), and the temporary copies are deleted. Exports never overwrite existing files — a suffix such as ` (2)` is added instead. If you discard a session in the review window, its files are deleted.

If PeekDock quits during a capture (it asks for confirmation first), the unfinished session is kept and offered for review the next time you launch it.

## Privacy

PeekDock uses macOS ScreenCaptureKit to grab the Zoom window, then immediately crops each frame to the region you selected before saving. Only the cropped region is written to disk — the original frame is discarded from memory right after. Everything runs locally on your Mac; nothing is uploaded.

---

# 日本語

Zoom会議中のスライドを自動でキャプチャ。MacBookのノッチから操作できます。

![PeekDock](icon.png)

## できること

PeekDockはZoomウィンドウを監視し、スライドが切り替わるたびに自動で保存します。スクショを取り続けたり、後から資料をもらいに行ったりする必要はありません。

会議が終わるとレビュー画面が開き、必要なスライドだけを選んでPNG画像またはPDFとしてエクスポートできます。

ノッチに常駐する小さな目のアニメーションが、邪魔にならない形で状態を知らせます。

## 主な機能

- **自動キャプチャ** — スライドの切り替わりを検知して保存
- **領域選択** — ドラッグでスライド部分のみ指定（話者タイルを除外）
- **ノッチインジケータ** — 目のアニメーションで状態を一目で把握
  - *アイドル*: ふらふら（Zoom未起動）
  - *フォーカス*: 静止（Zoom起動中、キャプチャ停止）
  - *アクティブ*: 細目（キャプチャ中）
- **レビュー画面** — 取捨選択・並べ替えしてエクスポート
- **PNG / PDF エクスポート** — 個別画像または結合PDF
- **メニューバー** — システムメニューバーから操作可能
- **日本語 / 英語対応** — 初回起動時はmacOSのシステム言語に従い、メニューバー（PeekDock → Language）からいつでも切り替え可能

## 動作環境

- macOS 15.0 (Sequoia) 以降
- ノッチ付きMacBook推奨（ノッチを前提としたUIです）
- Zoom

## インストール

1. [Releases ページ](https://github.com/kemnix/peekdock/releases) から最新の `peekdock_v2.0.0.zip` をダウンロードし、解凍
2. `PeekDock.app` を `アプリケーション` フォルダへ移動
3. **初回起動** — PeekDockはApple公証（notarize）されていないため、Gatekeeperに標準ではブロックされます。以下のどちらかの方法で起動してください（初回のみ）:
   - `PeekDock.app` を一度開いて警告を閉じたあと、**システム設定 → プライバシーとセキュリティ** を下までスクロールし、PeekDockのメッセージの横にある **このまま開く** をクリックして確定。（macOS 15では、右クリック → 開く ではGatekeeperを回避できなくなりました）
   - またはターミナルで: `xattr -dr com.apple.quarantine /Applications/PeekDock.app`
4. オンボーディング画面の指示に従い、**画面収録** の権限を許可:
   システム設定 → プライバシーとセキュリティ → 画面収録 → PeekDock を有効化

## 使い方

1. **PeekDockを起動** — ノッチに目のアニメーションが表示されます
2. **Zoom会議に参加** — 目が*フォーカス*状態に切り替わります
3. **ノッチのキャプチャをクリック** — Zoomウィンドウのスナップショット上に16:9の範囲があらかじめ表示されます。範囲の外をドラッグすると新しく描き直し、内側のドラッグで移動、四隅のドラッグでサイズ変更 → `Enter` で確定（`Esc` でキャンセル）
4. **あとは待つだけ** — スライドが切り替わって表示が落ち着いたら自動で保存（トランジションやアニメーションの途中は保存しません）。ノッチに枚数が表示されます
5. **終了時にStop** — 会議からの退出やZoomの終了でも自動的に終了し、レビュー画面が開きます
6. **選別してエクスポート** — クリックでプレビュー、チェックボックス（または `Space`）で書き出し対象を切り替え、ドラッグで並べ替え、PNG / PDF で保存。書き出しに失敗した場合は画面が開いたままなので再試行できます

### キーボードショートカット

| 操作 | キー |
|------|------|
| 領域確定 | `Enter` |
| 領域キャンセル | `Esc` |
| レビューで書き出し対象を切替 | `Space` |
| レビューでスライド移動 | 矢印キー |
| 終了 | `⌘Q` |

## スライドの保存場所

セッション中は `~/Library/Application Support/PeekDock/sessions/` に保存されます。レビュー画面でエクスポートすると指定した場所（前回の保存先を記憶。初期値は `~/Downloads`）に書き出され、一時ファイルは削除されます。既存のファイルは上書きせず、` (2)` のような番号を付けて保存します。レビュー画面で破棄したセッションのファイルは削除されます。

キャプチャ中にPeekDockを終了した場合（終了前に確認があります）、そのセッションは保持され、次回起動時にレビューするか選べます。

## プライバシー

PeekDockはZoomウィンドウをmacOSのScreenCaptureKit経由で取得し、各フレームを選択した範囲に即時クロップしてから保存します。ディスクに書き込まれるのはクロップ後の範囲のみで、元のフレームはメモリ上で即破棄されます。すべての処理はMac上で完結し、外部には何も送信しません。

---

## For developers

PeekDock is a SwiftUI + AppKit macOS app. The Xcode project is generated from `project.yml` with [XcodeGen](https://github.com/yonaskolb/XcodeGen):

```bash
brew install xcodegen
xcodegen
open PeekDock.xcodeproj
```

Run the unit tests with `xcodebuild -project PeekDock.xcodeproj -scheme PeekDock -destination 'platform=macOS' test` (CI runs the same on every pull request).

Built with SwiftUI, AppKit, ScreenCaptureKit, and CoreImage. Targets macOS 15.0+, Swift 5.9+.

## License

MIT — see [LICENSE](LICENSE).

## Disclaimer

PeekDock is an independent project and is not affiliated with, endorsed by, or sponsored by Zoom Video Communications, Inc. "Zoom" is a trademark of its respective owner.

## 免責事項

PeekDockは独立したプロジェクトであり、Zoom Video Communications, Inc. とは一切関係ありません（提携・後援・公認のいずれもありません）。「Zoom」は同社の商標です。
