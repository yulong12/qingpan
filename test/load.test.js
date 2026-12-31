import test from 'node:test'
import { mkdtemp, mkdir, writeFile, rm } from 'node:fs/promises'
import path from 'node:path'
import os from 'node:os'
import assert from 'node:assert/strict'
test('批量目录索引 2000 个文件', async (t) => {
  const tmp = await mkdtemp(path.join(os.tmpdir(), 'qing-batch-'))
  process.env.DATA_DIR = tmp
  const { library, users, db } = await import('../library.js')
  t.after(async () => {
    db.close()
    await rm(tmp, { recursive: true, force: true, maxRetries: 3 })
  })
  const lib = await library(users.get('owner'))
  for (let i = 0; i < 10; i++) {
    const d = path.join(lib.files, 'album' + i)
    await mkdir(d)
    for (let n = 0; n < 200; n += 25)
      await Promise.all(
        Array.from({ length: 25 }, (_, j) =>
          writeFile(path.join(d, n + j + '.txt'), 'test'),
        ),
      )
  }
  const results = []
  for (let i = 0; i < 3; i++) {
    const started = performance.now()
    const items = await lib.entries('', true)
    results.push(Math.round(performance.now() - started))
    assert.equal(items.length, 2010)
  }
  t.diagnostic('索引耗时 ' + results.join(' / ') + ' ms')
})
