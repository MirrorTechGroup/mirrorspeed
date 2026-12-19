// Google Play 发布（Play Developer API · Edits 流程，零依赖）。
// 用法（portal 目录下）：
//   node scripts/play-publish.mjs --sa <服务账号JSON路径> --aab <aab路径> \
//        [--track production] [--status draft|completed] [--notes <whatsnew.json>]
//        [--images <images.json>]
//   --notes：{"zh-CN":"...","en-US":"..."} 各语言发布说明（≤500字符/条）
//   --images：{"en-US":["p1.png",...],"zh-CN":[...]} 各语言手机截图（先 deleteall 再逐张传）
// 流程：JWT(RS256) → access_token → edits.insert → bundles.upload →
//       tracks.update（保留现有 release，替换/新增我们的 draft）→ edits.commit
// status=draft → Play Console 出现「草稿」版本，由人点发布；completed → 直接送审发布。
import fs from 'node:fs'
import crypto from 'node:crypto'
import path from 'node:path'

const args = {}
for (let i = 2; i < process.argv.length; i += 2) args[process.argv[i].replace(/^--/, '')] = process.argv[i + 1]
const PKG = 'com.mirrorspeed.vpn'
const SA_PATH = args.sa || '../client/.play-sa.json'
const AAB_PATH = args.aab || '../client/build/app/outputs/bundle/release/app-release.aab'
const TRACK = args.track || 'production'
const STATUS = args.status || 'draft'
const NOTES = args.notes ? JSON.parse(fs.readFileSync(args.notes, 'utf8')) : {}
const IMAGES = args.images ? JSON.parse(fs.readFileSync(args.images, 'utf8')) : {}
// --clone-listing en-GB=en-US：把源语言列表的 title/short/full 复制到目标语言
const CLONE = args['clone-listing'] ? args['clone-listing'].split('=') : null

const b64url = (o) => Buffer.from(JSON.stringify(o)).toString('base64url')

async function accessToken(sa) {
  const now = Math.floor(Date.now() / 1000)
  const jwt = [
    b64url({ alg: 'RS256', typ: 'JWT' }),
    b64url({ iss: sa.client_email, scope: 'https://www.googleapis.com/auth/androidpublisher',
             aud: 'https://oauth2.googleapis.com/token', iat: now, exp: now + 3600 }),
  ].join('.')
  const sig = crypto.sign('RSA-SHA256', Buffer.from(jwt), sa.private_key).toString('base64url')
  const res = await fetch('https://oauth2.googleapis.com/token', {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: `grant_type=urn%3Aietf%3Aparams%3Aoauth%3Agrant-type%3Ajwt-bearer&assertion=${jwt}.${sig}`,
  })
  const j = await res.json()
  if (!res.ok) throw new Error(`token ${res.status}: ${JSON.stringify(j).slice(0, 300)}`)
  return j.access_token
}

const API = 'https://androidpublisher.googleapis.com/androidpublisher/v3/applications'
const UP = 'https://androidpublisher.googleapis.com/upload/androidpublisher/v3/applications'
let token
async function call(method, url, body, raw) {
  const res = await fetch(url, {
    method,
    headers: {
      Authorization: `Bearer ${token}`,
      ...(raw ? { 'Content-Type': 'application/octet-stream' } : { 'Content-Type': 'application/json' }),
    },
    body: raw ? body : body ? JSON.stringify(body) : undefined,
  })
  const t = await res.text()
  if (!res.ok) {
    if (res.status === 403) throw new Error(`403 权限不足 → Play Console→用户和权限里给 SA 邮箱补「管理测试轨道/发布正式版」权限，等 5-30min 生效。${t.slice(0, 200)}`)
    throw new Error(`${method} ${url} → ${res.status}: ${t.slice(0, 400)}`)
  }
  return t ? JSON.parse(t) : {}
}

const sa = JSON.parse(fs.readFileSync(SA_PATH, 'utf8'))
console.log('SA:', sa.client_email)
console.log('AAB:', path.resolve(AAB_PATH), `(${(fs.statSync(AAB_PATH).size / 1048576).toFixed(1)}MB)`)
token = await accessToken(sa)
console.log('token OK')

// 读现有 production 轨道，保留现有 completed release
const edit = await call('POST', `${API}/${PKG}/edits`)
console.log('edit:', edit.id)
try {
  const aab = fs.readFileSync(AAB_PATH)
  const up = await call('POST', `${UP}/${PKG}/edits/${edit.id}/bundles?uploadType=media`, aab, true)
  console.log('bundle uploaded, versionCode =', up.versionCode)

  const track = await call('GET', `${API}/${PKG}/edits/${edit.id}/tracks/${TRACK}`).catch(() => null)
  const keep = (track?.releases || []).filter(r => r.status !== 'draft')
  const releases = [...keep, {
    versionCodes: [String(up.versionCode)],
    status: STATUS,
    releaseNotes: Object.entries(NOTES).map(([language, text]) => ({ language, text })),
  }]
  await call('PUT', `${API}/${PKG}/edits/${edit.id}/tracks/${TRACK}`, { track: TRACK, releases })
  console.log(`track '${TRACK}' → ${STATUS} release v${up.versionCode} + 保留 ${keep.length} 个现有 release`)

  // 克隆商店列表（修复 "no title for language xx" —— 传截图建了新 locale 需补文本）
  if (CLONE) {
    const [from, to] = CLONE
    const src = await call('GET', `${API}/${PKG}/edits/${edit.id}/listings/${from}`)
    await call('PUT', `${API}/${PKG}/edits/${edit.id}/listings/${to}`, {
      language: to, title: src.title,
      shortDescription: src.shortDescription, fullDescription: src.fullDescription,
    })
    console.log(`  listing cloned ${from} → ${to} ("${src.title}")`)
  }

  // 各语言手机截图：先清空再逐张上传（图片是 store listing 维度，与轨道无关）
  for (const [lang, files] of Object.entries(IMAGES)) {
    await call('DELETE', `${API}/${PKG}/edits/${edit.id}/listings/${lang}/phoneScreenshots`)
      .catch(e => console.log(`  (deleteall ${lang}: ${e.message.slice(0, 80)})`))
    for (const f of files) {
      const img = fs.readFileSync(f)
      const res = await fetch(`${UP}/${PKG}/edits/${edit.id}/listings/${lang}/phoneScreenshots?uploadType=media`, {
        method: 'POST',
        headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'image/png' },
        body: img,
      })
      const t = await res.text()
      if (!res.ok) throw new Error(`screenshot ${lang}/${path.basename(f)} → ${res.status}: ${t.slice(0, 300)}`)
      console.log(`  screenshot ${lang} <- ${path.basename(f)}`)
    }
    console.log(`  ${lang}: ${files.length} screenshots uploaded`)
  }

  await call('POST', `${API}/${PKG}/edits/${edit.id}:commit`, { changesNotSentForReview: false })
  console.log(`\n✓ 已提交。Play Console → 发布 → ${TRACK} 里已出现草稿/待审版本，去点「发布」即可。`)
} catch (e) {
  console.error(e.message)
  await call('DELETE', `${API}/${PKG}/edits/${edit.id}`).catch(() => {})
  process.exit(1)
}
