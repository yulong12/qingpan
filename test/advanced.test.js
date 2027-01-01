import { desktop } from './desktop-helper.js'
import test from 'node:test'
import assert from 'node:assert/strict'
import path from 'node:path'
import os from 'node:os'
import { spawn, execFileSync } from 'node:child_process'
import { once } from 'node:events'
import * as fs from 'node:fs/promises'
import { createHash } from 'node:crypto'
import { chromium } from 'playwright-core'
import * as excel from '@e965/xlsx'
import yazl from 'yazl'
import { createWriteStream } from 'node:fs'
import { pipeline } from 'node:stream/promises'
test('媒体缓存、文档、版本、分享、加密、配额、迁移及备份', async (t) => {
  const base = await fs.mkdtemp(path.join(os.tmpdir(), 'qing-advanced-'))
  const storage = path.join(base, 'storage')
  const port = 21901
  const child = spawn(process.execPath, ['server.js'], {
    env: { ...process.env, DATA_DIR: storage, PORT: port, DISCOVERY: 'off' },
    windowsHide: true,
    stdio: ['ignore', 'pipe', 'inherit'],
  })
  t.after(async () => {
    if (child.exitCode === null && !child.signalCode) {
      child.kill()
      await once(child, 'exit')
    }
    await fs.rm(base, { recursive: true, force: true, maxRetries: 3 })
  })
  await once(child.stdout, 'data')
  const root = 'http://127.0.0.1:' + port
  let app = await desktop(storage)
  const fetch = (url, options) =>
    url.startsWith(root + '/')
      ? app.fetch(url, options)
      : globalThis.fetch(url, options)
  const json = async (route, data, status = 200) => {
    const r = await fetch(
      root + route,
      data
        ? {
            method: 'POST',
            headers: { 'content-type': 'application/json' },
            body: JSON.stringify(data),
          }
        : {},
    )
    const content = await r.json()
    assert.equal(r.status, status, JSON.stringify(content))
    return content
  }
  const put = async (name, body, status = 201, prefix = '/file') => {
    const r = await fetch(root + prefix + '?name=' + encodeURIComponent(name), {
      method: 'PUT',
      body,
    })
    const result = await r.json()
    assert.equal(r.status, status, JSON.stringify(result))
    return result
  }
  const user = await json('/files')
  const files = path.join(storage, 'files')
  await put('A.heic', await fs.readFile('test/sample.heic'))
  await put('B.png', await fs.readFile('public/icon.png'))
  await put('C.png', await fs.readFile('public/icon.png'))
  for (const name of ['A.heic', 'B.png', 'A.heic']) {
    const r = await fetch(root + '/file?view&thumb&name=' + name)
    assert.equal(r.headers.get('content-type'), 'image/jpeg')
    assert.equal(Buffer.from(await r.arrayBuffer()).readUInt16BE(), 0xffd8)
  }
  assert.equal((await fs.readdir(path.join(storage, 'cache'))).length, 2)
  assert.equal((await json('/photos')).duplicates.length, 1)
  const book = excel.utils.book_new()
  excel.utils.book_append_sheet(
    book,
    excel.utils.aoa_to_sheet([['轻盘', 42]]),
    '清单',
  )
  await put(
    'test.xlsx',
    excel.write(book, { type: 'buffer', bookType: 'xlsx' }),
  )
  assert.match((await json('/document?name=test.xlsx')).text, /轻盘/)
  const zip = new yazl.ZipFile()
  zip.addBuffer(Buffer.from('Hello'), 'inner/a.txt')
  const zipped = pipeline(
    zip.outputStream,
    createWriteStream(path.join(files, 'a.zip')),
  )
  zip.end()
  await zipped
  await json('/extract?name=a.zip', {})
  assert.equal(
    await fs.readFile(path.join(files, 'a', 'inner', 'a.txt'), 'utf8'),
    'Hello',
  )
  await put('test.txt', 'original')
  await put('test.txt', 'replacement', 200, '/version')
  const details = await json('/details?name=test.txt')
  await json('/version?name=test.txt', {
    op: 'restore',
    id: details.versions[0].id,
  })
  assert.equal(
    await fs.readFile(path.join(files, 'test.txt'), 'utf8'),
    'original',
  )
  const link = (await json('/share', { op: 'create', p: 'test.txt', hours: 1 }))
    .link
  assert.equal(await (await fetch(link)).text(), 'original')
  const share = (await json('/share', { op: 'list' }))[0]
  await json('/share', { op: 'cancel', id: share.id })
  assert.equal((await fetch(link)).status, 404)
  const password = 'sample-test-credential'
  await json('/admin', { op: 'password', id: 'owner', password })
  app = await desktop(storage, password)
  await json('/login', { name: user.user, password: 'wrong' }, 401)
  assert.ok((await json('/login', { name: user.user, password })).token)
  assert.ok(!(await json('/admin')).users[0].password)
  await json('/vault', { op: 'init', password })
  const { id } = await json('/vault', { op: 'seal', p: 'test.txt', password })
  assert.notEqual(
    await fs.readFile(path.join(storage, 'vault', id), 'utf8'),
    'original',
  )
  await json('/vault', { op: 'list', password: 'not-correct-guess' }, 403)
  const decrypted = await fetch(root + '/vault', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ op: 'read', id, password }),
  })
  assert.equal(await decrypted.text(), 'original')
  await json('/admin', { op: 'quota', id: 'owner', quota: 1 })
  await put('limit.txt', 'more', 507)
  await json('/admin', { op: 'quota', id: 'owner', quota: 0 })
  const data = Buffer.from('phone backup')
  const hash = createHash('sha256').update(data).digest('hex')
  const dir = '相册备份/手机A/旅拍'
  const start = await json('/begin', {
    backup: true,
    dir,
    name: 'asset.jpg',
    size: data.length,
    hash,
  })
  const r = await fetch(root + '/chunk?id=' + start.id + '&offset=0', {
    method: 'PUT',
    body: data,
  })
  const saved = await r.json()
  assert.equal(saved.path, dir + '/asset.jpg')
  assert.ok((await json('/verify', { path: saved.path, hash })).verified)
  const { dest } = await json('/ops', { op: 'migrate', id: 'owner', dir: base })
  assert.equal(
    await fs.readFile(path.join(dest, 'files', 'test.txt'), 'utf8'),
    'original',
  )
  await put('other.txt', 'new')
  assert.equal(
    await fs.readFile(path.join(dest, 'files', 'other.txt'), 'utf8'),
    'new',
  )
  await json('/ops', {
    op: 'configure',
    backupDir: base,
    hour: 0,
    trashDays: 0,
    partDays: 7,
    upload: 0,
    download: 0,
  })
  const result = await json('/ops', { op: 'backup' })
  const restored = path.join(base, 'restore')
  execFileSync(process.execPath, [
    'snapshot.js',
    'restore',
    result.dest,
    restored,
  ])
  assert.equal(
    await fs.readFile(path.join(restored, 'files', 'other.txt'), 'utf8'),
    'new',
  )
  const records = await json('/history')
  assert.ok(records.some((e) => e.event === '上传'))
  const testRange = await fetch(root + '/file?name=other.txt', {
    headers: { Range: 'bytes=1-' },
  })
  assert.equal(await testRange.text(), 'ew')
  assert.equal(
    (
      await fetch(root + '/file?name=other.txt', {
        headers: { 'If-Match': '"no"' },
      })
    ).status,
    412,
  )
  const browser = await chromium.launch({
    channel: 'chrome',
    args: ['--no-proxy-server'],
  })
  t.after(() => browser.close())
  const page = await browser.newPage({ viewport: { width: 1200, height: 830 } })
  const errors = []
  page.on('pageerror', (e) => errors.push(e.message))
  page.setDefaultTimeout(10000)
  await page.setExtraHTTPHeaders(app.headers)
  await page.goto(root)
  await page.getByText('网格', { exact: true }).click()
  await page.waitForSelector('.tiles .row')
  await page.getByText('目录树', { exact: true }).click()
  await page.waitForSelector('section#panel summary')
  await page.keyboard.press('Escape')
  await page.getByText('A.heic', { exact: true }).click()
  await page.waitForFunction(
    () => document.querySelector('section#panel img')?.naturalWidth > 0,
  )
  await page.keyboard.press('Escape')
  await page.click('#rows .row:has-text("other.txt") button')
  const ready = page.waitForEvent('download')
  await page.getByText('断点下载', { exact: true }).click()
  const dl = await ready
  assert.equal(await fs.readFile(await dl.path(), 'utf8'), 'new')
  await page.click('#overview')
  await page.waitForSelector('.meters strong', { timeout: 30000 })
  assert.ok(
    await page.evaluate(
      () => document.documentElement.scrollWidth <= innerWidth,
    ),
  )
  if (process.env.VISUAL) {
    await page.screenshot({ path: 'manage.png' })
    await page.click('#myFiles')
    await page.screenshot({ path: 'grid.png' })
  }
  assert.deepEqual(errors, [])
  const stopped = once(child, 'exit')
  child.kill()
  await stopped
  const snapshotDir = path.join(base, 'snapshot-2')
  execFileSync(
    process.execPath,
    ['snapshot.js', 'backup', storage, snapshotDir],
    { env: { ...process.env, PORT: port } },
  )
  assert.equal(
    await fs.readFile(path.join(snapshotDir, 'files', 'other.txt'), 'utf8'),
    'new',
  )
})
