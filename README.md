# MiraView

自宅の Mirakurun から無変換TSを直接受けて、iPhone / iPad でテレビを見るための最小アプリです。
Android TV 向けの [Komorebi](https://github.com/BeerEgg2001/Komorebi) に着想を得ていますが、コードは新しく書いています。

## できること（v0.1）

- Mirakurun のアドレス設定と接続テスト
- チャンネル一覧（地デジ / BS / CS、放送中の番組名つき）
- 無変換TSの再生（VLCKit、1080i のインターレース解除あり）
- 上下スワイプか ▲▼ ボタンでチャンネル切り替え
- サブチャンネルを隠す（設定で表示に切り替え可能）

まだできないこと：字幕、番組表、録画の再生、音声切り替え（二か国語）

---

## 1. GitHub でビルドする（Mac は不要）

1. GitHub にログインし、新しいリポジトリを作る（例：`MiraView`）。
   - Public にすると macOS でのビルドが無料・無制限になります。
   - Private でも無料枠の範囲でビルドできます（macOS は消費が多いので、月に数十回程度が目安）。
2. このフォルダの中身をすべてアップロードする。
   - ブラウザなら「Add file → Upload files」で、フォルダごとドラッグして構いません。
   - `.github` フォルダ（隠しフォルダ）も必ず含めてください。これがビルド設定です。
3. リポジトリの「Actions」タブを開く。ビルドが自動で始まります（始まらなければ「Build IPA」→「Run workflow」）。
4. 10分前後で完了したら、そのビルドのページ下部「Artifacts」から `MiraView-ipa` をダウンロードし、zip を展開して `MiraView.ipa` を取り出す。

ビルドが赤（失敗）になったら、失敗したステップのログを丸ごとコピーして Claude に貼ってください。

## 2. Windows から iPhone / iPad に入れる

Sideloadly か AltStore のどちらかを使います。手軽なのは Sideloadly です。

1. Windows に Sideloadly を入れる（公式サイトの案内に従い、必要なら Apple 公式サイト版の iTunes / iCloud も入れる）。
2. iPhone を USB で PC につなぎ、「このコンピュータを信頼」を許可する。
3. Sideloadly に `MiraView.ipa` をドラッグし、Apple ID を入力して Start。
4. iPhone 側で次の2つを設定する。
   - 設定 → プライバシーとセキュリティ → **デベロッパモード** をオン（再起動あり）
   - 設定 → 一般 → VPNとデバイス管理 → 自分の Apple ID を「信頼」
5. アプリを起動し、「ローカルネットワーク」へのアクセスを**許可**する。

無料の Apple ID で入れたアプリは **7日で起動できなくなります**。同じ手順でもう一度入れれば復活します（設定は残ります）。

## 3. 初回設定

1. 右上の歯車 → Mirakurun のアドレス（例：`192.168.1.10:40772`）を入れて「接続テスト」→「保存」。
2. チャンネルを選ぶと再生が始まります。上スワイプで次、下スワイプで前のチャンネルです。

### つながらないとき

- Mirakurun の `server.yml` の `allowIPv4CidrRanges` に、iPhone のいる LAN（例：`192.168.1.0/24`）が入っているか確認する。
- iPhone の 設定 → MiraView → ローカルネットワーク がオンになっているか確認する。
- 映像が途切れる場合は `PlayerView.swift` の `network-caching` を 300 → 1000 などに増やす。
