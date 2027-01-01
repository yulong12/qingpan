import path from 'node:path'
import * as fs from 'node:fs/promises'
import { createReadStream } from 'node:fs'
import { createHash } from 'node:crypto'
import { DatabaseSync } from 'node:sqlite'
import { connect } from 'node:net'

const [command, source, destination] = process.argv.slice(2)
if (!['backup', 'restore'].includes(command) || !source || !destination)
  throw Error('node snapshot.js backup|restore 源目录 新目录')
const root = await fs.realpath(source)
const out = path.join(
  await fs.realpath(path.dirname(path.resolve(destination))),
  path.basename(destination),
)
const rel = path.relative(root, out)
if (
  !rel ||
  (!rel.startsWith('..' + path.sep) && rel !== '..' && !path.isAbsolute(rel))
)
  throw Error('请选择源目录以外的新目录')
const manifest = 'snapshot-checksums.json'
const verify = command === 'restore'
if (!verify) {
  const running = await new Promise((resolve) => {
    const socket = connect(Number(process.env.PORT || 8787), '127.0.0.1')
    socket.once('connect', () => {
      socket.destroy()
      resolve(true)
    })
    socket.once('error', () => resolve(false))
  })
  if (running) throw Error('备份前请先停止网盘服务')
}
await fs.access(path.join(root, 'drive.db'))
if (!verify) {
  const metadata = new DatabaseSync(path.join(root, 'drive.db'), {
    readOnly: true,
  })
  const hasVolumes = metadata
    .prepare(
      "SELECT 1 FROM records WHERE scope='users' AND json_extract(value,'$.volume') IS NOT NULL",
    )
    .get()
  metadata.close()
  if (hasVolumes) {
    process.env.DATA_DIR = root
    const { snapshot } = await import('./operations.js')
    await snapshot(out)
    console.log('多硬盘备份已校验', out)
    process.exit(0)
  }
}
async function checksum(f) {
  const h = createHash('sha256')
  for await (const b of createReadStream(f)) h.update(b)
  return h.digest('hex')
}
async function scan(dir, prefix = '') {
  const rows = []
  for (const e of await fs.readdir(dir, { withFileTypes: true })) {
    if (!prefix && [manifest, 'pair.legacy','.desktop.json'].includes(e.name)) continue
    const p = path.join(dir, e.name),
      name = prefix + e.name
    if (e.isDirectory())
      rows.push([name + '/', null], ...(await scan(p, name + '/')))
    else if (e.isFile()) rows.push([name, await checksum(p)])
    else throw Error('拒绝链接 ' + name)
  }
  return rows.sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0))
}
const rows = await scan(root)
const serialized = JSON.stringify(rows)
if (
  verify &&
  serialized !== (await fs.readFile(path.join(root, manifest), 'utf8'))
)
  throw Error('备份校验失败')
await fs.mkdir(out)
for (const [p, hash] of rows) {
  if (hash === null) await fs.mkdir(path.join(out, p))
  else {
    await fs.copyFile(
      path.join(root, p),
      path.join(out, p),
      fs.constants.COPYFILE_EXCL,
    )
    await fs.utimes(
      path.join(out, p),
      new Date(),
      (await fs.stat(path.join(root, p))).mtime,
    )
  }
}
if (JSON.stringify(await scan(out)) !== serialized)
  throw Error('拷贝校验失败，请不要启用该目录')
if (!verify) await fs.writeFile(path.join(out, manifest), serialized)
else {
  const db = new DatabaseSync(path.join(out, 'drive.db'))
  db.exec(
    "DELETE FROM records WHERE scope IN ('devices','shares','config','alerts')",
  )
  db.close()
}
console.log('已完成校验', out, rows.length, '项')
