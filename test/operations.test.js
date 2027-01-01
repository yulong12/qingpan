import test from 'node:test'
import assert from 'node:assert/strict'
import { spawn, execFileSync } from 'node:child_process'
import { mkdtemp, rm, readFile, writeFile, access } from 'node:fs/promises'
import os from 'node:os'
import path from 'node:path'
import { once } from 'node:events'
import https from 'node:https'
import { DatabaseSync } from 'node:sqlite'

test('离线备份、内容校验和恢复后撤销旧凭据', async (t) => {
  const root = await mkdtemp(path.join(os.tmpdir(), 'qing-snapshot-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  const src = path.join(root, 'source'),
    bak = path.join(root, 'backup'),
    dst = path.join(root, 'restore')
  const env = { ...process.env, DATA_DIR: src, PORT: 21879 }
  const run = (...args) =>
    execFileSync(process.execPath, args, { env, stdio: 'pipe' })
  run(
    '--input-type=module',
    '-e',
    "import {library,users,devices} from './library.js';await library(users.get('owner'));devices.set('test',{id:'test'})",
  )
  await writeFile(path.join(src, 'files', '你好.txt'), '重要数据')
  run('snapshot.js', 'backup', src, bak)
  run('snapshot.js', 'restore', bak, dst)
  assert.equal(
    await readFile(path.join(dst, 'files', '你好.txt'), 'utf8'),
    '重要数据',
  )
  const db = new DatabaseSync(path.join(dst, 'drive.db'))
  assert.equal(
    db.prepare("SELECT COUNT(*) AS n FROM records WHERE scope='devices'").get()
      .n,
    0,
  )
  db.close()
  await writeFile(path.join(bak, 'files', '你好.txt'), '损坏')
  assert.throws(
    () => run('snapshot.js', 'restore', bak, path.join(root, 'bad')),
    /备份校验失败/,
  )
})
test('HTTPS 证书、回环访问及未认证局域网访问', async (t) => {
  if (
    !(await access('tls/ca.crt').then(
      () => true,
      () => false,
    ))
  )
    return t.skip('请先生成开发证书')
  const root = await mkdtemp(path.join(os.tmpdir(), 'qing-tls-'))
  const server = spawn(process.execPath, ['server.js'], {
    windowsHide: true,
    env: {
      ...process.env,
      PORT: 21878,
      DATA_DIR: root,
      TLS_CERT: 'tls/server.crt',
      TLS_KEY: 'tls/server.key',
      DISCOVERY: 'off',
    },
  })
  t.after(async () => {
    if (server.exitCode === null) {
      server.kill()
      await once(server, 'exit')
    }
    await rm(root, { recursive: true, force: true })
  })
  const ca = await readFile('tls/ca.crt')
  const read = (url) =>
    new Promise((resolve, reject) => {
      https
        .get(url + '/files', { ca }, (res) => {
          let data = ''
          res.on('data', (b) => (data += b))
          res.on('end', () =>
            resolve({ status: res.statusCode, ...JSON.parse(data) }),
          )
        })
        .on('error', reject)
    })
  await once(server.stdout, 'data')
  const data = await read('https://127.0.0.1:21878')
  assert.equal(data.status, 401)
  const endpoint = JSON.parse(
    await readFile(path.join(root, '.desktop.json'), 'utf8'),
  )
  assert.equal(endpoint.url, 'https://127.0.0.1:21878')
})
