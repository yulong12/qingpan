import { desktop } from './desktop-helper.js'
import test from 'node:test'
import assert from 'node:assert/strict'
import { spawn } from 'node:child_process'
import { mkdtemp, rm, readFile, symlink, writeFile } from 'node:fs/promises'
import { createHash } from 'node:crypto'
import os from 'node:os'
import path from 'node:path'
import { once } from 'node:events'
import { chromium } from 'playwright-core'
test('目录、回收站、流媒体、断点、去重、账号隔离和撤销', async (t) => {
  const dir = await mkdtemp(path.join(os.tmpdir(), 'qing-'))
  let proc
  const stop = async () => {
    if (proc?.exitCode === null) {
      proc.kill()
      await once(proc, 'exit')
    }
  }
  t.after(async () => {
    await stop()
    await rm(dir, { recursive: true, force: true })
  })
  const root = 'http://127.0.0.1:21877'
  let app
  const start = async () => {
    proc = spawn(process.execPath, ['server.js'], {
      env: { ...process.env, PORT: 21877, DATA_DIR: dir, DISCOVERY: 'off' },
      windowsHide: true,
      stdio: ['ignore', 'ignore', 'inherit'],
    })
    app = await desktop(dir)
    return (await app.fetch(root + '/files')).json()
  }
  const { url, code } = await start()
  const pair = async (code) => ({
    authorization:
      'Bearer ' +
      (
        await (
          await fetch(url + '/pair', {
            method: 'POST',
            headers: { 'X-Code': code },
          })
        ).json()
      ).token,
  })
  const headers = await pair(code)
  const post = async (route, args, status = 200, auth = headers) => {
    const r = await fetch((route === 'admin' ? root : url) + '/' + route, {
      method: 'POST',
      headers: {
        ...(route === 'admin' ? app.headers : auth),
        'Content-Type': 'application/json',
      },
      body: JSON.stringify(args),
    })
    const data = await r.json()
    assert.equal(r.status, status, JSON.stringify(data))
    return data
  }
  const action = (op, paths, extra = {}, status) =>
    post('action', { op, paths, ...extra }, status)
  await action('mkdir', [], { name: '资料' })
  await action('mkdir', [], { name: '视频', target: '资料' })
  await action('mkdir', [], { name: '..' }, 400)
  await action('move', ['资料'], { target: '资料/视频' }, 400)
  const bytes = Buffer.from('abcdef')
  const params = {
    hash: createHash('sha256').update(bytes).digest('hex'),
    size: 6,
    dir: '资料/视频',
    name: 'a.mp4',
  }
  const { id } = await post('begin', params)
  const chunk = (id, offset, body) =>
    fetch(url + '/chunk?id=' + id + '&offset=' + offset, {
      method: 'PUT',
      headers,
      body,
    })
  assert.equal((await chunk(id, 0, 'abc')).status, 200)
  await stop()
  await start()
  assert.equal((await post('begin', params)).offset, 3)
  assert.equal((await chunk(id, 0, 'abc')).status, 409)
  const p = (await (await chunk(id, 3, 'def')).json()).path
  assert.equal(p, '资料/视频/a.mp4')
  assert.ok((await post('begin', { ...params, name: 'b.mp4' })).duplicate)
  const bad = await post('begin', { ...params, hash: '0'.repeat(64) })
  assert.equal((await chunk(bad.id, 0, bytes)).status, 422)
  const media = url + '/file?view&name=' + encodeURIComponent(p)
  const r = await fetch(media, { headers: { ...headers, Range: 'bytes=1-3' } })
  assert.equal(r.status, 206)
  assert.equal(r.headers.get('content-type'), 'video/mp4')
  assert.equal(await r.text(), 'bcd')
  assert.equal(
    (await fetch(media, { headers: { ...headers, Range: 'bytes=99-' } }))
      .status,
    416,
  )
  await action('star', [p])
  await action('copy', [p], { target: '' })
  await action('rename', ['a.mp4'], { name: 'b.mp4' })
  await action('move', ['b.mp4'], { target: '资料' })
  const list = async (auth = headers) =>
    (await fetch(url + '/files?deep', { headers: auth })).json()
  assert.ok(
    (await list()).entries.some((e) => e.star && e.path === '资料/b.mp4'),
  )
  const z = await fetch(url + '/zip?path=' + encodeURIComponent('资料'), {
    headers,
  })
  assert.equal(
    Buffer.from(await z.arrayBuffer())
      .subarray(0, 2)
      .toString(),
    'PK',
  )
  await action('trash', ['资料'])
  assert.equal((await list()).entries.length, 0)
  await action('restore', [(await list()).trash[0].id])
  assert.equal((await fetch(media, { headers })).status, 200)
  await action('trash', ['资料/b.mp4'])
  await action('purge', [(await list()).trash[0].id])
  assert.equal((await list()).trash.length, 0)
  await symlink(
    path.join(dir, 'uploads'),
    path.join(dir, 'files', 'escape'),
    'junction',
  )
  await action('mkdir', [], { name: 'evil', target: 'escape' }, 400)
  assert.equal((await fetch(url + '/admin', { headers })).status, 403)
  const a = await post('admin', { op: 'create', name: '家人', write: false })
  const u = a.users.find((u) => u.name === '家人')
  const other = await pair(u.code)
  assert.equal((await list(other)).entries.length, 0)
  assert.equal((await fetch(media, { headers: other })).status, 404)
  await post('action', { op: 'mkdir', name: 'test' }, 403, other)
  const admin = await post('admin', { op: 'permission', id: u.id, write: true })
  await post('action', { op: 'mkdir', name: 'test' }, 200, other)
  assert.equal((await list(other)).entries.length, 1)
  await post('admin', {
    op: 'revoke',
    id: admin.devices.find((d) => d.user === u.id).id,
  })
  assert.equal((await fetch(url + '/files', { headers: other })).status, 401)
  const b = await chromium.launch({
    channel: 'chrome',
    args: ['--no-proxy-server'],
  })
  t.after(() => b.close())
  const page = await b.newPage({ viewport: { width: 1180, height: 830 } })
  page.setDefaultTimeout(4000)
  const errors = []
  page.on('pageerror', (e) => errors.push(e.message))
  await page.setExtraHTTPHeaders(app.headers)
  await page.goto(root)
  await page.click('#rows [role=button]')
  await page.waitForSelector('#bar button:text("资料")')
  await page.click('nav button:text("收藏")')
  await page.click('#rows [role=button]')
  await page.waitForSelector('section#panel video')
  await page.click('#myFiles')
  await page.click('nav button:text("我的")')
  await page.click('button:text("管理账号和设备")')
  await page.waitForSelector('section#panel strong:text("家人")')
  await page.click('#myFiles')
  await page.click('nav button:text-is("文件")')
  assert.ok(
    await page.evaluate(
      () => document.documentElement.scrollWidth <= innerWidth,
    ),
  )
  if (process.env.VISUAL) {
    await page.screenshot({ path: 'phone.png' })
    await page.setViewportSize({ width: 1280, height: 860 })
    await page.screenshot({ path: 'desktop.png' })
  }
  assert.deepEqual(errors, [])
})
