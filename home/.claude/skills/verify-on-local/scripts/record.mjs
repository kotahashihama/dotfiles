/**
 * 画面を操作しながら、静止画と動画を撮るための部品。シナリオのスクリプトから import して使う。
 *
 *   import { record, waitForStable, typeVisibly, clickVisibly } from '~/.claude/skills/verify-on-local/scripts/record.mjs'
 *   await record('save-memo', { state: 'state/agent.json' }, async (page, shot) => {
 *     await page.goto(`${BASE}/settings`)
 *     await shot('before')
 *   })
 *
 * 結果は1行の JSON で出る。pageErrors には、画面の裏で出たもの（JS の例外・コンソールのエラー・
 * BASE_URL と同じサイトの4xx/5xx）が並ぶ。合否の ok には使わない
 *
 * 環境変数:
 *   BASE_URL  開く画面の起点（既定 http://localhost:3000）
 *   OUT_DIR   画像と動画の出力先（record で録画するときは必須）
 *   MASK      塗りつぶす語。「,」か「、」区切り。長い語から順に当てる
 *   BLOCK     遮断する通信の正規表現（既定は外部フォントと解析タグ）
 *   NO_CORS   1 なら撮影用のブラウザで CORS の検査を外す（別ポートから API を呼ぶとき）
 *   SLOW_MO   record で録画するとき、操作ごとに挟む待ち時間（ミリ秒、既定 250）。動画で操作を追えるようにする
 *
 * ログインはここでしない。別の context でログインして storageState を保存し、`state` に渡す。
 * 録画は context の生存期間すべてに掛かるので、同じ context でログインすると認証情報が映る。
 *
 * Playwright はグローバル（bun）のものを使う。ブラウザが足りなければ次で入れる:
 *   node ~/.bun/install/global/node_modules/playwright-core/cli.js install chromium
 */
import { createRequire } from 'node:module'
import { mkdirSync } from 'node:fs'
import { join } from 'node:path'
import { homedir } from 'node:os'

const require = createRequire(import.meta.url)
const { chromium: pw } = require(join(homedir(), '.bun/install/global/node_modules/playwright'))

export const BASE = process.env.BASE_URL || 'http://localhost:3000'
export const OUT = process.env.OUT_DIR
export const VIEWPORT = { width: 1440, height: 900 }

// 外部のフォントと解析タグは確かめる内容に関係せず、返らないと読み込みが止まることがある
const BLOCK = new RegExp(process.env.BLOCK || 'fonts\\.googleapis|fonts\\.gstatic|google-analytics|googletagmanager|doubleclick')

/** 撮影用のブラウザを起動する。作る context はすべて BLOCK の通信を遮断する */
export async function launch(options = {}) {
  const args = [...(options.args || []), ...(process.env.NO_CORS ? ['--disable-web-security'] : [])]
  const browser = await pw.launch({ ...options, args })
  const newContext = browser.newContext.bind(browser)
  browser.newContext = async (...a) => {
    const ctx = await newContext(...a)
    await ctx.route(BLOCK, r => r.abort())
    return ctx
  }
  return browser
}

/**
 * 描画が落ち着くまで待つ。networkidle は通信が止まっただけで、
 * 再描画・画像の読み込み・アニメーションは終わっていない。
 * DOM の変化が止まり、画像が読み終わり、フォントが揃うまで待つ
 */
export async function waitForStable(page, { quietMs = 700, timeoutMs = 20000 } = {}) {
  await page.waitForLoadState('networkidle').catch(() => {})
  await page.evaluate(
    ({ quietMs, timeoutMs }) =>
      new Promise(resolve => {
        const deadline = Date.now() + timeoutMs
        let timer
        const observer = new MutationObserver(() => bump())
        const done = () => { observer.disconnect(); resolve() }
        const settle = async () => {
          await Promise.all([
            ...Array.from(document.images)
              .filter(img => !img.complete)
              .map(img => new Promise(r => { img.onload = img.onerror = r })),
            document.fonts?.ready,
          ])
          done()
        }
        const bump = () => { clearTimeout(timer); timer = setTimeout(settle, quietMs) }
        observer.observe(document.body, { childList: true, subtree: true, attributes: true })
        bump()
        setTimeout(done, Math.max(0, deadline - Date.now()))
      }),
    { quietMs, timeoutMs },
  )
}

const maskTerms = () =>
  [...new Set((process.env.MASK || '').split(/[,、]/).map(t => t.trim()).filter(Boolean))].sort((a, b) => b.length - a.length)

// API は別のポートやサブドメインにいることが多いので、ホスト名の末尾2つが同じなら同じサイトとみなす
const SITE = new URL(BASE).hostname.split('.').slice(-2).join('.')
const isOwnSite = url => {
  const host = URL.parse(url)?.hostname ?? ''
  return host === SITE || host.endsWith(`.${SITE}`)
}

const escapeRegExp = text => text.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')

// URL の ? と # の後ろには署名やトークンが乗るので出さない
const bareUrl = url => {
  const u = URL.parse(url)
  return u?.host ? `${u.origin}${u.pathname}` : url
}
const dropUrlSecrets = text =>
  text
    .replace(/(https?:\/\/[^\s?#'"]*)[?#][^\s'"]*/g, '$1')
    // 「/path?token=...」のような、ホスト名の無い URL
    .replace(/[?#][^\s'"()<>]+=[^\s'"()<>]*/g, '')

/**
 * 画面の裏で出たエラーを集める。見た目が正常でも、裏で失敗していることがあるため
 */
function watchPageErrors(ctx) {
  const found = new Map()
  const add = text => {
    const safe = maskTerms().reduce((t, term) => {
      const block = '■'.repeat(term.length)
      // URL の中の日本語は %E5... の形で返るので、符号化した形も伏せる
      return t.replaceAll(term, block).replace(new RegExp(escapeRegExp(encodeURIComponent(term)), 'gi'), block)
    }, dropUrlSecrets(text))
    const line = safe.replace(/\s+/g, ' ').slice(0, 300)
    found.set(line, (found.get(line) || 0) + 1)
  }
  ctx.on('weberror', e => add(`JS の例外: ${e.error().message}`))
  ctx.on('response', r => {
    if (r.status() >= 400 && isOwnSite(r.url())) add(`${r.status()} ${r.request().method()} ${bareUrl(r.url())}`)
  })
  ctx.on('console', m => {
    if (m.type() !== 'error') return
    const { url } = m.location()
    const failedLoad = m.text().startsWith('Failed to load resource')
    // 通信の失敗はブラウザもコンソールへ書く。同じサイトの分は response で拾い済みで、BLOCK の分は自分で遮断した結果
    if (failedLoad && (isOwnSite(url) || BLOCK.test(url))) return
    add(`コンソール: ${m.text()}${failedLoad ? ` ${bareUrl(url)}` : ''}`)
  })
  return () => {
    const lines = [...found].map(([line, n]) => (n > 1 ? `${line} ×${n}` : line))
    return lines.length > 20 ? [...lines.slice(0, 20), `ほか${lines.length - 20}種類`] : lines
  }
}

/**
 * 塗りつぶしの漏れを数える。画面の innerText に MASK の語が残っていれば、その語を返す。
 * 塗りつぶしは文字の置き換えなので、画像の見た目ではなく文字で確かめる
 */
export async function leakedTerms(page) {
  const text = await page.evaluate(() => document.body.innerText)
  return maskTerms().filter(t => text.includes(t))
}

/**
 * 動画で見せる入力。fill は一瞬で値が入れ替わるので、1文字ずつ打ち、打ち終えたら読める間を置く
 */
export async function typeVisibly(locator, text, { delay = 120, hold = 1000 } = {}) {
  await locator.click()
  await locator.fill('')
  await locator.pressSequentially(text, { delay })
  await locator.page().waitForTimeout(hold)
}

/**
 * 動画で見せる押下。押す対象にカーソルを重ね、どれを押すかが読める間を置いてから押す
 */
export async function clickVisibly(locator, { hold = 800 } = {}) {
  await locator.scrollIntoViewIfNeeded()
  await locator.hover()
  await locator.page().waitForTimeout(hold)
  await locator.click()
}

/**
 * 1つの確認を録画する。fn(page, shot) の中で操作し、shot(label) で静止画を撮る。
 * 撮るたびに塗りつぶしの漏れを数え、漏れがあれば失敗にして動画を消す
 */
export async function record(name, { state, routes } = {}, fn) {
  // 出力先は録画するときだけ要る。読み込んだだけで止めると、launch と waitForStable を借りる側まで止まる
  if (!OUT) throw new Error('OUT_DIR を指定してください')
  mkdirSync(OUT, { recursive: true })
  // 既定の速さでは入力も押下も一瞬で終わり、動画を止めても何をしたか読めない
  const browser = await launch({ slowMo: Number(process.env.SLOW_MO ?? 250) })
  const ctx = await browser.newContext({ viewport: VIEWPORT, storageState: state, recordVideo: { dir: OUT, size: VIEWPORT } })
  if (routes) await routes(ctx)
  const pageErrors = watchPageErrors(ctx)
  const terms = maskTerms()
  if (terms.length) {
    await ctx.addInitScript(names => {
      const re = new RegExp(names.map(n => n.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')).join('|'), 'g')
      const fixNode = n => {
        if (re.test(n.nodeValue)) n.nodeValue = n.nodeValue.replace(re, m => '■'.repeat(m.length))
        re.lastIndex = 0
      }
      // 中身だけが書き換わったテキストノードは、MutationObserver の target がそのノード自身になる。
      // TreeWalker は起点を返さないので、テキストノードはそのまま直す
      const fix = root => {
        if (root.nodeType === Node.TEXT_NODE) return fixNode(root)
        const w = document.createTreeWalker(root, NodeFilter.SHOW_TEXT)
        for (let n = w.nextNode(); n; n = w.nextNode()) fixNode(n)
      }
      new MutationObserver(ms => ms.forEach(m => fix(m.target))).observe(document, { subtree: true, childList: true, characterData: true })
      document.addEventListener('DOMContentLoaded', () => fix(document.body))
    }, terms)
  }
  const page = await ctx.newPage()
  const video = page.video()
  const shots = []
  const shot = async label => {
    await waitForStable(page)
    const leaked = await leakedTerms(page)
    if (leaked.length) throw new Error(`塗りつぶしが漏れた: ${leaked.length}語`)
    const p = join(OUT, `${name}-${label}.png`)
    await page.screenshot({ path: p })
    shots.push(p)
  }
  let error
  try {
    await fn(page, shot)
    await page.waitForTimeout(1500)
  } catch (e) {
    error = e
  }
  // 動画は context を閉じると書き終わり、ブラウザを閉じると保存も削除もできなくなる
  await ctx.close()
  const webm = join(OUT, `${name}.webm`)
  if (error) await video.delete()
  else {
    // saveAs は写しを作るだけで、元の page@<id>.webm は残る
    await video.saveAs(webm)
    await video.delete()
  }
  await browser.close()
  console.log(JSON.stringify({ name, ok: !error, error: error?.message?.split('\n')[0], pageErrors: pageErrors(), shots, video: error ? null : webm }))
  if (error) process.exitCode = 1
}
