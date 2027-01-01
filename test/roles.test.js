import test from 'node:test'
import assert from 'node:assert/strict'
import { spawn } from 'node:child_process'
import { mkdtemp, rm, readFile } from 'node:fs/promises'
import path from 'node:path'
import os from 'node:os'
import { once } from 'node:events'
import { chromium } from 'playwright-core'

test('Windows 首次登录、账号权限、Web 隔离、会话失效', async (t) => {
  const folder = await mkdtemp(path.join(os.tmpdir(), 'qing-roles-'))
  const child = spawn(process.execPath, ['server.js'], {
    env: { ...process.env, PORT: '21904', DATA_DIR: folder, DISCOVERY: 'off' },
    windowsHide: true,
    stdio: ['ignore', 'pipe', 'inherit'],
  })
  t.after(async () => {
    if (child.exitCode === null) {
      child.kill()
      await once(child, 'exit')
    }
    await rm(folder, { recursive: true, force: true })
  })
  await once(child.stdout, 'data')
  const { url, key } = JSON.parse(
    await readFile(path.join(folder, '.desktop.json')),
  )
  const local = { 'x-qingpan-app': key }
  const post = (route, payload, extra = {}) =>
    fetch(url + route, {
      method: 'POST',
      headers: { 'content-type': 'application/json', ...extra },
      body: JSON.stringify(payload),
    })
  const request = (route, headers) => fetch(url + route, { headers })
  const owner = { name: '测试管理员', password: 'test-admin-credentials' }
  const normal = { name: '测试用户', password: 'test-user-credentials' }
  assert.equal((await request('/files')).status, 401)
  assert.equal((await request('/admin')).status, 401)
  assert.equal((await post('/setup', owner)).status, 403)
  assert.equal(
    (await post('/setup', { ...owner, password: 'short' }, local)).status,
    400,
  )
  const browser = await chromium.launch({
    channel: 'chrome',
    args: ['--no-proxy-server'],
  })
  t.after(() => browser.close())
  const page = await browser.newPage({
    extraHTTPHeaders: local,
    viewport: { width: 1200, height: 790 },
  })
  page.setDefaultTimeout(4500)
  const errors = []
  page.on('pageerror', (e) => errors.push(e.message))
  await page.goto(url)
  await page.waitForSelector('#signin')
  if (process.env.VISUAL)
    await page.screenshot({ path: 'windows/work/setup.png' })
  await page.fill('#username', owner.name)
  await page.fill('#password', owner.password)
  await page.fill('#repeat', owner.password)
  await page.click('#submitAccount')
  await page.waitForSelector('#management')
  assert.equal((await post('/setup', owner, local)).status, 409)
  if (process.env.VISUAL)
    await page.screenshot({ path: 'windows/work/admin.png' })
  await page.click('#accounts')
  await page.getByText('＋ 新建账号', { exact: true }).click()
  await page.fill('section#panel input[type=text]', normal.name)
  await page.fill('section#panel input[type=password]', normal.password)
  await page.click('section#panel button:text-is("创建账号")')
  await page.waitForSelector('section#panel strong:text("测试用户")')

  await page.click('#myFiles')
  await page.getByText('＋ 新建文件夹', { exact: true }).click()
  await page.fill('#panel input', '测试目录')
  await page.click('#panel .primary')
  await page.getByText('测试目录', { exact: true }).click()
  await page.waitForSelector('#bar button:text("测试目录")')
  await page.click('#myTransfers')
  await page.click('#myFiles')
  await page.waitForSelector('#bar button:text("测试目录")')
  await page.fill('#search', '保留搜索')
  for (const id of ['myTransfers', 'logs', 'schedule', 'accounts', 'myFiles']) {
    await page.click('#' + id)
    await page.waitForSelector('#' + id + '[aria-current=page]')
    assert.equal(await page.locator('dialog[open]').count(), 0)
    assert.equal(await page.isVisible('#drive'), id === 'myFiles')
    if (id === 'logs') await page.fill('#panel input', '筛选日志')
    if (id === 'schedule') await page.fill('#panel input[type=text]', 'draft')
  }
  assert.equal(await page.inputValue('#search'), '保留搜索')
  await page.click('#logs')
  assert.equal(await page.inputValue('#panel input'), '筛选日志')
  await page.click('#schedule')
  assert.equal(await page.inputValue('#panel input[type=text]'), 'draft')
  if (process.env.PAGES_VISUAL)
    await page.screenshot({ path: 'windows/work/schedule.png' })
  await page.click('#pair')
  await page.waitForSelector('section#panel b')
  await page.click('#panel .back')
  await page.waitForSelector('#panel .settings')
  await page.click('#stopService')
  const confirmation = page.locator('#confirmation[open]')
  assert.equal(await confirmation.locator('h2').innerText(), '轻盘 · 停止服务')
  assert.doesNotMatch(await confirmation.innerText(), /127\.0\.0\.1/)
  assert.equal(await page.locator(':focus').innerText(), '取消')
  await page.keyboard.press('Escape')
  await confirmation.waitFor({ state: 'detached' })
  assert.equal(await page.isVisible('#panel .settings'), true)
  await page.click('#signout')
  await confirmation.getByText('取消', { exact: true }).click()
  await confirmation.waitFor({ state: 'detached' })
  assert.equal(await page.isVisible('#rail'), true)
  await page.click('#signout')
  await confirmation.getByText('退出登录', { exact: true }).click()
  await page.waitForSelector('#signin')
  await page.fill('#username', normal.name)
  await page.fill('#password', normal.password)
  await page.click('#submitAccount')
  await page.waitForSelector('#myFiles')
  assert.equal(await page.isVisible('#management'), false)
  assert.equal(await page.textContent('#role'), '普通账号')
  const session = async (creds, extra = local) => {
    const r = await post('/login', creds, extra)
    assert.equal(r.status, 200)
    return { ...extra, authorization: 'Bearer ' + (await r.json()).token }
  }
  const standard = await session(normal),
    admin = await session(owner),
    web = await session(owner, {})
  for (const auth of [standard, web]) {
    assert.equal((await request('/admin', auth)).status, 403)
    assert.equal((await request('/ops', auth)).status, 403)
    assert.equal(
      (await post('/admin', { op: 'role', id: 'owner', role: 'user' }, auth))
        .status,
      403,
    )
  }
  const profile = await (await request('/files', admin)).json()
  const paired = await post('/pair', {}, { 'x-code': profile.code })
  assert.equal(
    (
      await request('/admin', {
        ...local,
        authorization: 'Bearer ' + (await paired.json()).token,
      })
    ).status,
    403,
  )
  assert.equal(
    (await request('/admin', { authorization: admin.authorization })).status,
    401,
  )
  const user = await (await request('/files', standard)).json()
  assert.notEqual(user.uid, profile.uid)
  assert.equal(
    (await post('/admin', { id: user.uid, op: 'role', role: 'admin' }, admin))
      .status,
    200,
  )
  assert.equal((await request('/files', standard)).status, 401)
  const promoted = await session(normal)
  assert.equal((await request('/admin', promoted)).status, 200)
  assert.equal(
    (await post('/admin', { op: 'role', id: 'owner', role: 'user' }, promoted))
      .status,
    403,
  )
  assert.equal(
    (await post('/admin', { op: 'role', id: user.uid, role: 'user' }, admin))
      .status,
    200,
  )
  assert.equal((await request('/admin', promoted)).status, 401)
  assert.deepEqual(errors, [])
})
