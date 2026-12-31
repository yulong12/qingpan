import * as fs from 'node:fs/promises'
import { createReadStream, createWriteStream } from 'node:fs'
import { pipeline } from 'node:stream/promises'
import { randomUUID, createHash, randomInt } from 'node:crypto'
import path from 'node:path'
import { DatabaseSync } from 'node:sqlite'
import yazl from 'yazl'
import exifr from 'exifr'

export const home = path.resolve(process.env.DATA_DIR || 'storage')
await fs.mkdir(home, { recursive: true })
export const db = new DatabaseSync(path.join(home, 'drive.db'))
db.exec(
  'CREATE TABLE IF NOT EXISTS records (scope TEXT, id TEXT, value TEXT, PRIMARY KEY(scope,id))',
)
db.exec(
  "CREATE INDEX IF NOT EXISTS by_hash ON records(scope,json_extract(value,'$.hash'))",
)
const readRecord = db.prepare(
  'SELECT value FROM records WHERE scope=? AND id=?',
)
export function table(scope) {
  return {
    get: (id) => JSON.parse(readRecord.get(scope, id)?.value || 'null'),
    all: () =>
      db
        .prepare('SELECT value FROM records WHERE scope=?')
        .all(scope)
        .map((r) => JSON.parse(r.value)),
    set: (id, v) =>
      db
        .prepare('INSERT OR REPLACE INTO records VALUES(?,?,?)')
        .run(scope, id, JSON.stringify(v)),
    del: (id) =>
      db.prepare('DELETE FROM records WHERE scope=? AND id=?').run(scope, id),
  }
}
export const users = table('users'),
  devices = table('devices'),
  logs = table('logs')
export const sha = (s) => createHash('sha256').update(s).digest('hex')
export function check(ok, message = '参数不正确', status = 400) {
  if (!ok) throw Object.assign(Error(message), { status })
}
export function pin() {
  let p
  do p = String(randomInt(10000000, 100000000))
  while (users.all().some((u) => u.code === p))
  return p
}
if (!users.get('owner')) {
  const old = await fs
    .readFile(path.join(home, 'pair.json'), 'utf8')
    .then(JSON.parse)
    .catch(() => null)
  users.set('owner', {
    id: 'owner',
    name: '我的网盘',
    code: old?.code || pin(),
    write: true,
  })
  if (old)
    await fs.rename(
      path.join(home, 'pair.json'),
      path.join(home, 'pair.legacy'),
    )
}
export function audit(user, event, detail = '') {
  const id = randomUUID()
  logs.set(id, { id, time: Date.now(), user: user.name, event, detail })
  db.exec(
    "DELETE FROM records WHERE rowid IN (SELECT rowid FROM records WHERE scope='logs' ORDER BY rowid DESC LIMIT -1 OFFSET 1000)",
  )
}
export function valid(s) {
  return (
    typeof s === 'string' &&
    s.length &&
    Buffer.byteLength(s) <= 240 &&
    !/[<>:"/\\|?*\x00-\x1f]|[. ]$/.test(s) &&
    !/^(con|prn|aux|nul|com\d|lpt\d)(\.|$)/i.test(s)
  )
}
const info = async (f) =>
  fs.lstat(f).catch((e) => {
    if (e.code !== 'ENOENT') throw e
  })
const join = (a, b) => (a ? a + '/' + b : b)
const parent = (s) => s.split('/').slice(0, -1).join('/')
const base = (s) => s.split('/').at(-1)
export const hashFile = async (f) => {
  const h = createHash('sha256')
  for await (const b of createReadStream(f)) h.update(b)
  return h.digest('hex')
}
async function captureTime(filename, size) {
  const file = await fs.open(filename, 'r')
  try {
    const head = Buffer.alloc(Math.min(size, 524288))
    const { bytesRead } = await file.read(head, 0, head.length, 0)
    return await exifr.parse(head.subarray(0, bytesRead), ['DateTimeOriginal'])
  } finally {
    await file.close()
  }
}
const locks = new Map()
export async function exclusive(id, fn) {
  const before = locks.get(id) || Promise.resolve()
  const current = before.catch(() => {}).then(fn)
  locks.set(id, current)
  try {
    return await current
  } finally {
    if (locks.get(id) === current) locks.delete(id)
  }
}
export async function usage(dir) {
  let total = 0
  for (const entry of await fs.readdir(dir, { withFileTypes: true })) {
    const f = path.join(dir, entry.name)
    if (entry.isDirectory()) total += await usage(f)
    else if (entry.isFile()) total += (await fs.stat(f)).size
  }
  return total
}
export function rootOf(user) {
  return (
    user.volume ||
    (user.id === 'owner' ? home : path.join(home, 'users', user.id))
  )
}
export const disk = async (dir = home) => {
  const s = await fs.statfs(dir)
  return s.bavail * s.bsize
}
export const reserve = Number(process.env.RESERVE_MB || 100) * 1048576
export async function library(user) {
  const root = rootOf(user)
  if (user.volume)
    check(
      (await fs
        .readFile(path.join(root, '.drive-id'), 'utf8')
        .catch(() => '')) === user.id,
      '存储磁盘未就绪',
      503,
    )
  const versions = path.join(root, 'versions'),
    vault = path.join(root, 'vault')
  const history = table('versions:' + user.id)
  const used = async () =>
    (await Promise.all([files, bin, versions, vault].map(usage))).reduce(
      (a, b) => a + b,
      0,
    )
  async function space(bytes, alreadyWritten = false) {
    check(Number.isSafeInteger(bytes) && bytes >= 0)
    if (!alreadyWritten)
      check(bytes <= (await disk(root)) - reserve, '磁盘空间不足', 507)
    const quota = users.get(user.id)?.quota
    if (quota) check(bytes + (await used()) <= quota, '已超过账号容量配额', 507)
  }
  const files = path.join(root, 'files'),
    bin = path.join(root, 'trash'),
    parts = path.join(root, 'uploads')
  const trash = table('trash:' + user.id),
    meta = table('meta:' + user.id),
    chunks = table('uploads:' + user.id)
  for (const dir of [files, bin, parts, versions, vault]) {
    await fs.mkdir(dir, { recursive: true })
    check((await fs.lstat(dir)).isDirectory())
  }
  async function resolve(rel, missing = false) {
    check(typeof rel === 'string' && rel.length < 4096)
    let f = files
    if (rel === '') return f
    const names = rel.split('/')
    for (const [i, n] of names.entries()) {
      check(valid(n), '文件名无效或过长')
      f = path.join(f, n)
      const s = await info(f)
      if (!s && missing && i === names.length - 1) return f
      check(s, '文件或目录不存在', 404)
      check(
        s.isDirectory() ||
          (i === names.length - 1 && s.isFile() && s.nlink === 1),
        '不支持链接或特殊文件',
      )
    }
    return f
  }
  async function unique(dir, name) {
    check(valid(name), '文件名无效或过长')
    const { name: b, ext } = path.parse(name)
    for (let n = 0; ; n++) {
      const candidate = n ? b + ' (' + n + ')' + ext : name
      check(valid(candidate), '重名文件名过长')
      if (!(await info(path.join(dir, candidate)))) return candidate
    }
  }
  async function entries(dir = '', deep = false) {
    const result = []
    async function walk(abs, prefix) {
      const names = (await fs.readdir(abs)).filter(valid)
      for (let i = 0; i < names.length; i += 32) {
        const group = names.slice(i, i + 32)
        const stats = await Promise.all(
          group.map((n) => info(path.join(abs, n))),
        )
        for (const [idx, n] of group.entries()) {
          const f = path.join(abs, n),
            rel = join(prefix, n),
            s = stats[idx]
          if (!s || !(s.isDirectory() || (s.isFile() && s.nlink === 1)))
            continue
          const data = meta.get(rel) || {}
          const time = Math.floor(s.mtimeMs)
          result.push({
            name: n,
            path: rel,
            dir: s.isDirectory(),
            size: s.isDirectory() ? 0 : s.size,
            time,
            live: data.live,
            star: !!data.star,
            recent: data.recent || 0,
            taken: data.time === time ? data.taken : undefined,
          })
          if (s.isDirectory() && deep) await walk(f, rel)
        }
      }
    }
    await walk(await resolve(dir), dir)
    return result.sort(
      (a, b) => Number(b.dir) - Number(a.dir) || b.time - a.time,
    )
  }
  function remap(from, to, copy = false) {
    if (!copy)
      for (const v of history.all()) {
        if (v.path === from || v.path.startsWith(from + '/')) {
          if (to)
            history.set(v.id, { ...v, path: to + v.path.slice(from.length) })
        }
      }
    for (const m of meta.all()) {
      if (m.path !== from && !m.path.startsWith(from + '/')) continue
      if (!copy) meta.del(m.path)
      if (to) {
        const p = to + m.path.slice(from.length)
        meta.set(p, { ...m, path: p })
      }
    }
  }
  async function action({ op, paths = [], target = '', name }) {
    check(Array.isArray(paths) && paths.length <= 500)
    if (op === 'mkdir') {
      check(valid(name))
      const dir = await resolve(target)
      await fs.mkdir(path.join(dir, name))
      audit(user, op, join(target, name))
      return
    }
    check(paths.length && paths.every((p) => typeof p === 'string' && p))
    for (const p of new Set(paths)) {
      if (op === 'restore' || op === 'purge') {
        const item = trash.get(p)
        check(item, '回收站记录不存在')
        const src = path.join(bin, item.id)
        if (op === 'restore') {
          const to = await resolve(parent(item.path)).catch(() => files)
          const dest = path.join(to, await unique(to, item.name))
          await fs.rename(src, dest)
          remap(
            ':' + item.id,
            path.relative(files, dest).split(path.sep).join('/'),
          )
        } else {
          await fs.rm(src, { recursive: true })
          for (const v of history.all())
            if (
              v.path === ':' + item.id ||
              v.path.startsWith(':' + item.id + '/')
            ) {
              await fs.rm(path.join(versions, v.id), { force: true })
              history.del(v.id)
            }
          remap(':' + item.id, null)
        }
        trash.del(p)
        audit(user, op, item.path)
        continue
      }
      const src = await resolve(p)
      if (op === 'star' || op === 'recent') {
        const m = meta.get(p) || { path: p }
        if (op === 'star') m.star = !m.star
        else m.recent = Date.now()
        meta.set(p, m)
        continue
      }
      if (op === 'trash') {
        const id = randomUUID()
        const stat = await fs.stat(src)
        await fs.rename(src, path.join(bin, id))
        trash.set(id, {
          id,
          path: p,
          name: base(p),
          dir: stat.isDirectory(),
          size: stat.size,
          time: Date.now(),
        })
        remap(p, ':' + id)
      } else {
        check(['rename', 'move', 'copy'].includes(op))
        const destDir = op === 'rename' ? parent(p) : target
        const dir = await resolve(destDir)
        const rel = path.relative(src, dir)
        check(rel === '..' || rel.startsWith('..' + path.sep), '不能移入自身')
        const newName = op === 'rename' ? name : await unique(dir, base(p))
        check(valid(newName))
        const dest = path.join(dir, newName)
        check(!(await info(dest)), '目标已存在', 409)
        if (op === 'copy') {
          const s = await fs.stat(src)
          await space(s.isDirectory() ? await usage(src) : s.size)
          await fs.cp(src, dest, {
            recursive: true,
            force: false,
            errorOnExist: true,
            preserveTimestamps: true,
            filter: async (f) => {
              const s = await fs.lstat(f)
              check(
                s.isDirectory() || (s.isFile() && s.nlink === 1),
                '不支持复制链接',
              )
              return true
            },
          })
        } else await fs.rename(src, dest)
        remap(p, join(destDir, newName), op === 'copy')
      }
      audit(user, op, p)
    }
  }
  async function zip(paths, res) {
    check(Array.isArray(paths) && paths.length && paths.length <= 500)
    const z = new yazl.ZipFile()
    const selected = new Set()
    for (const p of paths) {
      check(p)
      const f = await resolve(p)
      const items = (await fs.stat(f)).isDirectory()
        ? [{ path: p, dir: true }, ...(await entries(p, true))]
        : [{ path: p }]
      for (const e of items) {
        if (selected.has(e.path)) continue
        selected.add(e.path)
        if (e.dir) z.addEmptyDirectory(e.path)
        else z.addFile(await resolve(e.path), e.path, { compress: false })
      }
    }
    z.on('error', (e) => res.destroy(e))
    res.writeHead(200, {
      'Content-Type': 'application/zip',
      'Content-Disposition': 'attachment; filename="drive.zip"',
    })
    z.outputStream.pipe(res)
    z.end()
  }
  async function duplicate(hash, size, folder = null) {
    const matches = db
      .prepare(
        "SELECT value FROM records WHERE scope=? AND json_extract(value,'$.hash')=?",
      )
      .all('meta:' + user.id, hash)
    for (const row of matches) {
      const m = JSON.parse(row.value)
      if (folder !== null && parent(m.path) !== folder) continue
      if (m.size !== size || m.path.startsWith(':')) continue
      const f = await resolve(m.path).catch(() => null)
      if (f && (await hashFile(f)) === hash)
        return { name: base(m.path), path: m.path, duplicate: true, hash }
    }
  }
  async function finish(temp, item) {
    const hash = await hashFile(temp)
    check(!item.hash || hash === item.hash, '完整性校验失败', 422)
    return exclusive(user.id, async () => {
      if (item.hash) {
        const existing = await duplicate(
          hash,
          item.size,
          item.backup ? item.dir : null,
        )
        if (existing) {
          await fs.unlink(temp)
          return existing
        }
      }
      await space(item.size, true)
      const dir = await resolve(item.dir)
      const name = await unique(dir, item.name),
        dest = path.join(dir, name)
      await fs.rename(temp, dest)
      const p = join(item.dir, name)
      const stat = await fs.stat(dest)
      let taken = item.taken
      if (/\.(jpe?g|heic|png|webp)$/i.test(name)) {
        const exif = await captureTime(dest, stat.size).catch(() => null)
        taken = exif?.DateTimeOriginal?.getTime?.() || taken
      }
      meta.set(p, {
        path: p,
        hash,
        size: stat.size,
        time: Math.floor(stat.mtimeMs),
        taken,
        live: item.live,
      })
      audit(user, '上传', p)
      return { name, path: p, hash }
    })
  }
  async function begin({ name, dir = '', size, hash, taken, backup, live }) {
    check(
      valid(name) &&
        Number.isSafeInteger(size) &&
        size >= 0 &&
        typeof hash === 'string' &&
        /^[a-f0-9]{64}$/.test(hash),
    )
    if (backup === true) {
      check(
        typeof dir === 'string' &&
          dir.startsWith('相册备份/') &&
          dir.split('/').length <= 10,
      )
      await exclusive(user.id, async () => {
        let parent = ''
        for (const segment of dir.split('/')) {
          check(valid(segment))
          const target = path.join(await resolve(parent), segment)
          if (!(await info(target))) await fs.mkdir(target)
          parent = join(parent, segment)
        }
      })
    }
    await resolve(dir)
    const id = sha(JSON.stringify([dir, name, hash, size]))
    return exclusive(user.id + id, async () => {
      const existing = await duplicate(hash, size, backup ? dir : null)
      if (existing) return existing
      await space(size, true)
      const temp = path.join(parts, id)
      const offset = (await info(temp))?.size || 0
      check(size - offset <= (await disk(root)) - reserve, '磁盘空间不足', 507)
      chunks.set(id, {
        id,
        name,
        dir,
        size,
        hash,
        backup: backup === true,
        live: typeof live === 'string' ? live.slice(0, 100) : undefined,
        taken: Number(taken) || null,
        updated: Date.now(),
      })
      return { id, offset }
    })
  }
  async function receive(
    req,
    id,
    offset,
    cancel = false,
    limit = async function* (s) {
      yield* s
    },
  ) {
    check(/^[a-f0-9]{64}$/.test(id))
    return exclusive(user.id + id, async () => {
      const item = chunks.get(id)
      check(item, '上传已结束，请重试', 409)
      const f = path.join(parts, id)
      if (cancel) {
        await fs.rm(f, { force: true })
        chunks.del(id)
        return {}
      }
      const length = Number(req.headers['content-length'])
      check(length >= 0 && length <= 8388608 && offset + length <= item.size)
      check(((await info(f))?.size || 0) === offset, '请重新同步进度', 409)
      check(length <= (await disk(root)) - reserve, '磁盘空间不足', 507)
      await pipeline(req, limit, createWriteStream(f, { flags: 'a' }))
      chunks.set(id, { ...item, updated: Date.now() })
      if (offset + length < item.size) return { offset: offset + length }
      try {
        const result = await finish(f, item)
        chunks.del(id)
        return result
      } catch (e) {
        if (e.status === 422 || e.status === 507) {
          await fs.rm(f, { force: true })
          chunks.del(id)
        }
        throw e
      }
    })
  }
  async function upload(req, name, dir, hash, taken) {
    check(valid(name), '文件名无效或过长')
    await resolve(dir)
    const size = Number(req.headers['content-length'])
    check(Number.isSafeInteger(size) && size >= 0, '缺少文件长度', 411)
    check(size <= (await disk(root)) - reserve, '磁盘空间不足', 507)
    const temp = path.join(parts, randomUUID())
    try {
      await pipeline(req, createWriteStream(temp, { flags: 'wx' }))
      return await finish(temp, { dir, name, size, hash, taken })
    } finally {
      await fs.rm(temp, { force: true })
    }
  }
  async function version(p, op, id, req) {
    const f = await resolve(p)
    const stat = await fs.stat(f)
    check(stat.isFile())
    if (op === 'list')
      return history
        .all()
        .filter((v) => v.path === p)
        .reverse()
    const v = history.get(id || '')
    if (op === 'delete' || op === 'restore')
      check(v && v.path === p, '版本不存在', 404)
    if (op === 'delete') {
      await fs.unlink(path.join(versions, v.id))
      history.del(v.id)
    } else {
      check(['save', 'restore', 'replace'].includes(op))
      const newSize =
        op === 'replace'
          ? Number(req.headers['content-length'])
          : op === 'restore'
            ? v.size
            : stat.size
      await space(newSize)
      const key = randomUUID(),
        old = path.join(versions, key),
        temp = path.join(parts, key)
      try {
        if (op === 'replace')
          await pipeline(req, createWriteStream(temp, { flags: 'wx' }))
        if (op === 'restore') {
          const source = path.join(versions, v.id)
          check((await hashFile(source)) === v.hash, '备份版本校验失败')
          await fs.copyFile(source, temp)
        }
        await fs.copyFile(f, old)
        history.set(key, {
          id: key,
          path: p,
          size: stat.size,
          time: Date.now(),
          hash: await hashFile(old),
        })
        if (op !== 'save') {
          await fs.rename(temp, f)
          meta.set(p, {
            path: p,
            size: newSize,
            hash: await hashFile(f),
            star: meta.get(p)?.star,
          })
        }
      } finally {
        await fs.rm(temp, { force: true })
      }
    }
    audit(user, '版本 ' + op, p)
    return {}
  }
  return {
    entries,
    resolve,
    trash,
    action,
    upload,
    begin,
    receive,
    zip,
    unique,
    files,
    root,
    parts,
    user,
    space,
    used,
    history,
    version,
    vault,
    chunks,
    meta,
  }
}
