import test from 'node:test'
import assert from 'node:assert/strict'
import { spawn } from 'node:child_process'
import { mkdtemp, rm, readFile, readdir } from 'node:fs/promises'
import os from 'node:os'
import path from 'node:path'
import { chromium } from 'playwright-core'
import { once } from 'node:events'

test('局域网配对、批量上传、文件下载和同名保护', async (t) => {
  const dir = await mkdtemp(path.join(os.tmpdir(), 'drive-'))
  const port = 21876
  const server = spawn(process.execPath, ['server.js'], {
    env: { ...process.env, PORT: port, DATA_DIR: dir },
    stdio: ['ignore', 'ignore', 'inherit'],
    windowsHide: true,
  })
  t.after(async () => {
    if (server.exitCode === null) {
      server.kill()
      await once(server, 'exit')
    }
    await rm(dir, { recursive: true, force: true })
  })
  const local = 'http://127.0.0.1:' + port
  let info
  for (let i = 0; i < 40; i++) {
    await new Promise((r) => setTimeout(r, 100))
    try {
      info = await (await fetch(local + '/files')).json()
      break
    } catch {}
  }
  assert.ok(info?.code)
  const lan = info.url
  assert.notEqual(lan, local)
  assert.equal((await fetch(lan + '/files')).status, 401)
  assert.equal(
    (
      await fetch(local + '/files', {
        headers: { origin: 'http://example.org' },
      })
    ).status,
    403,
  )
  const pair = (code) =>
    fetch(lan + '/pair', { method: 'POST', headers: { 'X-Code': code } })
  assert.equal((await pair('0')).status, 401)
  const { token } = await (await pair(info.code)).json()
  const headers = { authorization: 'Bearer ' + token }
  const file = (name) => lan + '/file?name=' + encodeURIComponent(name)
  for (const name of ['../x', 'D:\\test', 'CON.txt', 'a:b']) {
    assert.equal(
      (await fetch(file(name), { method: 'PUT', headers, body: 'x' })).status,
      400,
    )
  }
  const browser = await chromium.launch({
    channel: 'chrome',
    args: ['--no-proxy-server'],
  })
  t.after(() => browser.close())
  const page = await browser.newPage({ viewport: { width: 375, height: 760 } })
  page.setDefaultTimeout(5000)
  const errors = []
  page.on('pageerror', (e) => errors.push(e.message))
  await page.goto(lan)
  await page.fill('#code', info.code)
  await page.press('#code', 'Enter')
  await page.waitForSelector('#upload')
  assert.equal(await page.isVisible('#pair'), false)
  const name = '照片 + #.jpg'
  const chooser = page.waitForEvent('filechooser')
  await page.click('#upload')
  await (
    await chooser
  ).setFiles(
    ['first', 'second'].map((s) => ({
      name,
      mimeType: 'image/jpeg',
      buffer: Buffer.from(s),
    })),
  )
  await page.waitForFunction(
    () => document.querySelectorAll('#rows .row').length === 2,
  )
  assert.equal(await readFile(path.join(dir, 'files', name), 'utf8'), 'first')
  assert.equal(
    await (await fetch(file('照片 + # (1).jpg'), { headers })).text(),
    'second',
  )
  assert.equal((await fetch(file(name))).status, 401)
  await page.reload()
  await page.fill('#search', '(1)')
  assert.equal(await page.locator('#rows .row').count(), 1)
  const download = page.waitForEvent('download')
  await page.click('#rows a')
  assert.equal(await readFile(await (await download).path(), 'utf8'), 'second')
  await page.fill('#search', '')
  let unblock, notify
  const wait = new Promise((resolve) => (unblock = resolve))
  const reached = new Promise((resolve) => (notify = resolve))
  let first = true
  await page.route('**/chunk?*', async (route) => {
    if (first && route.request().url().includes('offset=4194304')) {
      first = false
      notify()
      await wait
      return route.abort()
    }
    return route.continue()
  })
  const buffer = Buffer.alloc(4500000, 42)
  await page.setInputFiles('#picker', {
    name: '大文件.bin',
    mimeType: 'application/octet-stream',
    buffer,
  })
  await Promise.race([
    reached,
    new Promise((_, reject) =>
      setTimeout(() => reject(Error('没有收到第二块')), 5000).unref(),
    ),
  ])
  await page.click('#queue button:text("暂停")')
  unblock()
  await page.click('#queue button:text("继续")')
  await page.waitForSelector('#rows span:text("大文件.bin")')
  assert.ok(
    (await readFile(path.join(dir, 'files', '大文件.bin'))).equals(buffer),
  )
  await page.setInputFiles('#picker', {
    name: '重复文件.bin',
    mimeType: 'application/octet-stream',
    buffer,
  })
  await page.waitForSelector('#queue div:text("已跳过重复文件")')
  assert.equal(await page.locator('#rows .row').count(), 3)
  assert.ok(
    await page.evaluate(
      () => document.documentElement.scrollWidth <= innerWidth,
    ),
  )
  assert.deepEqual(errors, [])
  assert.deepEqual(await readdir(path.join(dir, 'uploads')), [])
})
