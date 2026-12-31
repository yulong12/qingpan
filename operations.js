import {
  db,
  table,
  users,
  library,
  home,
  rootOf,
  hashFile,
  audit,
  check,
  exclusive,
  disk,
} from './library.js'
import * as fs from 'node:fs/promises'
import path from 'node:path'
import { randomUUID } from 'node:crypto'
import { DatabaseSync, backup } from 'node:sqlite'
import si from 'systeminformation'
import os from 'node:os'
import { setTimeout as sleep } from 'node:timers/promises'

export const settings = table('config')
export const options = () => ({
  trashDays: 0,
  partDays: 7,
  upload: 0,
  download: 0,
  hour: 2,
  backupDir: '',
  ...settings.get('options'),
})
export const alerts = table('alerts')
export function alertAdmin(event, detail) {
  const id = event + ':' + detail
  const existing = alerts.get(id)
  if (existing && Date.now() - existing.time < 3600000) return
  alerts.set(id, { id, event, detail, time: Date.now() })
}
const active = new Set()
let maintenance = false
export async function writing(fn) {
  check(!maintenance, '正在维护，请稍后重试', 503)
  const id = randomUUID()
  active.add(id)
  try {
    return await fn()
  } finally {
    active.delete(id)
  }
}
async function maintain(fn) {
  check(!maintenance, '已有维护任务在运行', 409)
  maintenance = true
  try {
    while (active.size) await sleep(150)
    return await fn()
  } finally {
    maintenance = false
  }
}
const slots = new Map()
export function pace(direction, uid) {
  const rate = options()[direction] * 1024
  return async function* (stream) {
    for await (const chunk of stream) {
      if (rate) {
        const key = direction + uid
        const until =
          Math.max(Date.now(), slots.get(key) || 0) +
          (chunk.length * 1000) / rate
        slots.set(key, until)
        await sleep(Math.max(0, until - Date.now()))
      }
      yield chunk
    }
  }
}
export function history(user, event, p, bytes, state = '完成') {
  const log = table('history:' + user.id)
  const id = randomUUID()
  log.set(id, { id, event, path: p, bytes, state, time: Date.now() })
}
const folders = ['files', 'trash', 'versions', 'vault', 'uploads']
async function validateLocation(p) {
  check(
    typeof p === 'string' &&
      path.isAbsolute(p) &&
      !p.startsWith('\\') &&
      !p.startsWith('//'),
    '请输入本机已存在的绝对目录',
  )
  const dir = await fs.realpath(p)
  check((await fs.stat(dir)).isDirectory())
  for (const r of [home, ...users.all().map(rootOf)]) {
    const rel = path.relative(r, dir)
    check(
      rel === '..' || rel.startsWith('..' + path.sep) || path.isAbsolute(rel),
      '请选择数据目录外的位置',
    )
  }
  return dir
}
async function verifiedCopy(src, dst) {
  const s = await fs.lstat(src)
  if (s.isDirectory()) {
    await fs.mkdir(dst, { recursive: true })
    for (const name of await fs.readdir(src))
      await verifiedCopy(path.join(src, name), path.join(dst, name))
  } else {
    check(s.isFile() && s.nlink === 1, '跳过迁移，存在链接或特殊项目')
    await fs.copyFile(src, dst, fs.constants.COPYFILE_EXCL)
    check((await hashFile(src)) === (await hashFile(dst)), '迁移校验失败')
    await fs.utimes(dst, new Date(), s.mtime)
  }
}
export async function migrate(id, p) {
  return maintain(async () => {
    const u = users.get(id)
    check(u)
    const src = (await library(u)).root
    const dest = path.join(
      await validateLocation(p),
      'QingPan-' + id + '-' + randomUUID().slice(0, 8),
    )
    await fs.mkdir(dest)
    for (const n of folders)
      await verifiedCopy(path.join(src, n), path.join(dest, n))
    await fs.writeFile(path.join(dest, '.drive-id'), id)
    users.set(id, { ...u, volume: dest })
    audit(u, '切换存储目录', dest)
    return { dest }
  })
}
export async function configure(input) {
  const settingsNext = {}
  for (const [key, max] of Object.entries({
    trashDays: 3650,
    partDays: 3650,
    upload: 1048576,
    download: 1048576,
    hour: 23,
  })) {
    check(
      Number.isInteger(input[key]) && input[key] >= 0 && input[key] <= max,
      '配置数值无效',
    )
    settingsNext[key] = input[key]
  }
  settingsNext.backupDir = input.backupDir
    ? await validateLocation(input.backupDir)
    : ''
  settings.set('options', settingsNext)
  audit(users.get('owner'), '更新维护计划')
}
async function manifest(root, prefix = '') {
  const list = []
  for (const e of await fs.readdir(root, { withFileTypes: true })) {
    const p = path.join(root, e.name),
      rel = prefix + e.name
    if (e.isDirectory())
      list.push([rel + '/', null], ...(await manifest(p, rel + '/')))
    else {
      check(e.isFile())
      list.push([rel, await hashFile(p)])
    }
  }
  return list.sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0))
}
export async function snapshot(destination) {
  return maintain(async () => {
    const output = await validateLocation(
      destination ? path.dirname(destination) : options().backupDir,
    )
    const dest = path.join(
      output,
      destination ? path.basename(destination) : 'QingPan-backup-' + Date.now(),
    )
    await fs.mkdir(dest)
    const accounts = users.all()
    for (const u of accounts) {
      const from = (await library(u)).root
      const to = u.id === 'owner' ? dest : path.join(dest, 'users', u.id)
      for (const n of folders)
        await verifiedCopy(path.join(from, n), path.join(to, n))
    }
    const filename = path.join(dest, 'drive.db')
    await backup(db, filename)
    const clone = new DatabaseSync(filename)
    try {
      for (const u of accounts) {
        delete u.volume
        clone
          .prepare("UPDATE records SET value=? WHERE scope='users' AND id=?")
          .run(JSON.stringify(u), u.id)
      }
      clone.exec(
        "DELETE FROM records WHERE scope IN ('devices','shares','config','alerts')",
      )
    } finally {
      clone.close()
    }
    await fs.writeFile(
      path.join(dest, 'snapshot-checksums.json'),
      JSON.stringify(await manifest(dest)),
    )
    if (!destination) settings.set('lastBackup', { dest, time: Date.now() })
    audit(users.get('owner'), '备份完成', dest)
    return { dest }
  })
}
export async function cleanup() {
  const config = options()
  for (const user of users.all()) {
    const lib = await library(user)
    if (config.trashDays)
      for (const entry of lib.trash.all()) {
        if (Date.now() - entry.time > config.trashDays * 86400000)
          await exclusive(user.id, () =>
            lib.action({ op: 'purge', paths: [entry.id] }),
          )
      }
    if (config.partDays) {
      const cutoff = Date.now() - config.partDays * 86400000
      for (const v of lib.chunks.all())
        if (v.updated < cutoff) {
          await exclusive(user.id + v.id, async () => {
            if (lib.chunks.get(v.id)?.updated < cutoff) {
              await fs.rm(path.join(lib.parts, v.id), { force: true })
              lib.chunks.del(v.id)
            }
          })
        }
      const cache = path.join(lib.root, 'cache')
      for (const n of await fs.readdir(cache).catch(() => [])) {
        if (!/^[a-f0-9]{64}\.jpg(\.part)?$/.test(n)) continue
        const f = path.join(cache, n),
          s = await fs.lstat(f)
        if (s.isFile() && s.mtimeMs < cutoff) await fs.unlink(f)
      }
      for (const n of await fs.readdir(lib.parts)) {
        if (!/^[a-f0-9-]{36}$/.test(n)) continue
        const f = path.join(lib.parts, n),
          s = await fs.lstat(f)
        if (s.isFile() && s.mtimeMs < cutoff) await fs.unlink(f)
      }
    }
  }
}
let health = [],
  volumes = [],
  metrics = {},
  sampled = 0
export async function healthCheck() {
  if (Date.now() - sampled > 300000) {
    sampled = Date.now()
    const info = await Promise.all([
      si.diskLayout().catch(() => []),
      si.fsSize().catch(() => []),
    ])
    health = info[0].map((d) => ({
      name: d.name,
      status: d.smartStatus || '未知',
      size: d.size,
      temperature: d.temperature,
    }))
    volumes = info[1].map((d) => ({
      name: d.mount,
      free: d.available,
      size: d.size,
    }))
    for (const d of health)
      if (/fail|bad|critical|unhealthy/i.test(d.status))
        alertAdmin('硬盘健康告警', d.name + ' ' + d.status)
  }
  for (const u of users.all()) {
    const free = await disk(rootOf(u)).catch(() => -1)
    if (free < 5368709120)
      alertAdmin(free < 0 ? '磁盘离线' : '磁盘可用空间小于 5 GiB', u.name)
  }
}
export async function monitor() {
  await healthCheck()
  const [cpu, net] = await Promise.all([
    si.currentLoad().catch(() => null),
    si.networkStats('*').catch(() => []),
  ])
  metrics = {
    cpu: cpu?.currentLoad,
    ram: os.totalmem() - os.freemem(),
    total: os.totalmem(),
    rx: net.reduce((s, n) => s + Math.max(0, n.rx_sec || 0), 0),
    tx: net.reduce((s, n) => s + Math.max(0, n.tx_sec || 0), 0),
  }
  return {
    health,
    volumes,
    metrics,
    alerts: alerts.all().reverse(),
    config: options(),
    last: settings.get('lastBackup'),
  }
}
export function startTasks() {
  let running = false,
    lastClean = 0
  async function tick() {
    if (running || maintenance) return
    running = true
    try {
      const now = new Date(),
        config = options()
      if (
        config.backupDir &&
        now.getHours() === config.hour &&
        new Date(settings.get('lastBackup')?.time || 0).toDateString() !==
          now.toDateString()
      )
        await snapshot()
      if (Date.now() - lastClean > 3600000) {
        await writing(cleanup)
        lastClean = Date.now()
      }
      await healthCheck()
    } catch (e) {
      alertAdmin('维护任务失败', e.message)
    } finally {
      running = false
    }
  }
  setInterval(tick, 60000).unref()
}
