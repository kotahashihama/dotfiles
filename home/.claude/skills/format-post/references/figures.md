# /format-post の参照: 画像の図とスクリーンショットの注釈

画像の図の作り方と、スクリーンショットに枠・丸・矢印・番号を書き込む方法を持つ。どの描き方を選ぶかは `rules/concise_first_then_detail.md` の「図の描き方は、伝えたい情報で選ぶ」が持つ。GitHub では、Mermaid で表せるものは Mermaid で描く。

## 目次

- 道具の選び方
- HTML で図を描く
- スクリーンショットに注釈を付ける
- 書き出した後に確かめる
- 元のファイルの置き場

## 道具の選び方

| 作るもの | 道具 |
| --- | --- |
| 前と後の対比・概念図・発表資料の挿絵のような図（Backlog と、Mermaid で伝わらないときの GitHub） | HTML（曲線や自由な形は中に `<svg>` を書く）を `figure.mjs` で PNG にする |
| ノードが多く、配置を自動で決めたい構成図・フロー図 | Mermaid。配置が崩れて読めないなら D2（ `brew install d2` ） |
| クラウドの公式のアイコンを使うインフラの構成図 | Python の `diagrams` （Graphviz の `dot` も要る） |
| ホワイトボードのような手書き風の図 | Excalidraw か Rough.js |
| 開ける画面のスクリーンショットへの注釈 | `figure.mjs` の `annotate` を、撮影のスクリプトの中で呼ぶ |
| 既にある画像への注釈 | `figure.mjs` に指定の JSON を渡す |

迷ったら HTML で描く。D2 と `diagrams` は、要る図が出たときに入れる（ `install_apps_with_homebrew.md` ）。

## HTML で図を描く

```bash
node ~/.claude/scripts/figure.mjs <図.html> <出力.png>
```

`body` の中身だけを書けば、配色と余白は部品の CSS が付ける。前と後を並べる雛形は次のとおり。

```html
<h1>何についての図か</h1>
<div class="cols">
  <div class="panel before"><h2>変更の前</h2><p class="sub">ひとことで言うと</p>
    <div class="row">対象 A<span class="tag bad">できてしまう</span></div></div>
  <div class="arrow"></div>
  <div class="panel after"><h2>変更の後</h2><p class="sub">ひとことで言うと</p>
    <div class="row">対象 A<span class="tag">できない</span></div></div>
</div>
<div class="panel"><h2>利用者から見ると</h2>
  <dl><dt>変わらない</dt><dd>…</dd><dt>変わる</dt><dd>…</dd></dl></div>
```

対象が2つ以上あり、それぞれの前と後を見比べるなら、1行に対象・前・後を並べる形を使う。変わらない対象は `same` で灰色にする。

```html
<h1>何についての図か</h1>
<div class="cmp">
  <div></div><div class="h">変更の前</div><div></div><div class="h">変更の後</div>
  <div class="k">対象 A</div><div class="b">できてしまう</div><div class="t"></div><div class="a">できない</div>
  <div class="k">対象 B</div><div class="same">開ける</div><div class="t"></div><div class="same">開ける</div>
</div>
<div class="panel"><h2>利用者から見ると</h2>
  <dl><dt>変わらない</dt><dd>…</dd><dt>変わる</dt><dd>…</dd></dl></div>
```

- 前と後で、行の順番と言葉をそろえる。違いだけが目に入るようにする
- 1枚で伝えるのは1つだけ。行は前と後のそれぞれで5行までを目安にし、超えるなら図を分けるか表にする
- 内部の呼び名を書かず、読み手の言葉で書く（ `explain_from_observables.md` ）
- 色だけで区別しない。色が見分けにくい人にも伝わるよう、違いは言葉でも書く

## スクリーンショットに注釈を付ける

**画面を開けるなら、開いたページの上に印を重ねてから撮る。** 要素の位置をブラウザから取るので、枠がずれない。

```js
const { annotate } = await import(join(homedir(), '.claude/scripts/figure.mjs'))
const off = await annotate(page, [
  { target: page.getByRole('button', { name: '保存する' }), label: '1', note: 'ここを押す' },
  { target: '#status', shape: 'circle' },
])
await page.screenshot({ path: 'out.png' })
await off()
```

要素が画面に見えていなければ止まるので、先にスクロールしておく。`{ spotlight: true }` を3つ目の引数に渡すと、印の外を暗くして視線を寄せられる。

既にある画像には、座標を書いた JSON を渡す。座標は元の画像のピクセルで数える。

```bash
echo '{"image":"shot.png","marks":[{"x":120,"y":150,"w":300,"h":60,"label":"1","note":"ここが変わる"}]}' > marks.json
node ~/.claude/scripts/figure.mjs marks.json out.png
```

印は1枚に3つまでを目安にする。注釈の付いた画像を動作確認の証拠として貼るなら、注釈の無い元の画像も並べて貼る。

## 書き出した後に確かめる

**書き出した画像は、必ず開いて目で見る。** 見るのは、文字の欠けと重なり、枠と矢印の位置、縮めて表示されても字が読めるか。ずれていれば直して書き出し直す。`figure.mjs` は HTML のはみ出しを1行で知らせるが、重なりと位置のずれは拾えない。

## 元のファイルの置き場

元の `.html`・`.json`・`.mmd` は `~/.local/share/figures/<課題キーか、リポジトリ名と PR の番号>/` に残す。貼った先には PNG しか残らないので、捨てると直すときに描き直すことになる。
