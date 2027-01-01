import {
  users,
  devices,
  pin,
  check,
  table,
  hashFile,
  library,
  sha,
  audit,
  exclusive,
} from './library.js'
import {
  randomUUID,
  randomBytes,
  scrypt,
  timingSafeEqual,
  createCipheriv,
  createDecipheriv,
} from 'node:crypto'
import { promisify } from 'node:util'
import { createReadStream, createWriteStream } from 'node:fs'
import { pipeline } from 'node:stream/promises'
import * as fs from 'node:fs/promises'
import path from 'node:path'

const derive = (password, salt) =>
  promisify(scrypt)(password, salt, 32, {
    N: 32768,
    r: 8,
    p: 2,
    maxmem: 64 * 1024 * 1024,
  })
export async function passwordHash(password) {
  check(
    typeof password === 'string' &&
      password.length >= 10 &&
      password.length <= 128,
    '密码长度为 10 至 128 位',
  )
  const salt = randomBytes(16).toString('hex')
  const digest = (await derive(password, salt)).toString('hex')
  return { salt, digest }
}
export async function setPassword(id, password) {
  const hash = await passwordHash(password)
  const user = users.get(id)
  check(user)
  users.set(id, { ...user, password: hash, code: pin() })
  for (const d of devices.all()) if (d.user === id) devices.del(d.id)
  audit(user, '设置账号密码')
}
export async function login({ name, password }) {
  check(
    typeof name === 'string' &&
      typeof password === 'string' &&
      password.length <= 128,
  )
  const user = users.all().find((u) => !u.disabled && u.name === name)
  const digest = await derive(password, user?.password?.salt || 'unknown')
  if (
    user?.password &&
    timingSafeEqual(digest, Buffer.from(user.password.digest, 'hex'))
  )
    return user
}
const shares = table('shares')
export async function share(lib, { op, p, hours, id }, url) {
  const user = lib.user
  if (op === 'create') {
    check(Number.isInteger(hours) && hours >= 1 && hours <= 168 && user.write)
    const f = await lib.resolve(p)
    check((await fs.stat(f)).isFile())
    const code = randomBytes(24).toString('hex')
    const row = {
      id: sha(code),
      user: user.id,
      p,
      hash: await hashFile(f),
      expires: Date.now() + hours * 3600000,
    }
    shares.set(row.id, row)
    audit(user, '生成分享', p)
    return { link: url + '/shared/' + code }
  }
  if (op === 'cancel') {
    check(shares.get(id)?.user === user.id)
    shares.del(id)
    audit(user, '撤销分享')
  }
  return shares
    .all()
    .filter((x) => x.user === user.id && x.expires > Date.now())
    .map(({ id, p, expires }) => ({ id, p, expires }))
}
export async function shared(code) {
  const item = shares.get(sha(code))
  const user = item && users.get(item.user)
  check(
    user && !user.disabled && user.write && item.expires > Date.now(),
    '链接无效或已过期',
    404,
  )
  const f = await (await library(user)).resolve(item.p)
  check((await hashFile(f)) === item.hash, '文件已改变，分享失效', 410)
  audit(user, '分享下载', item.p)
  return f
}
const keys = table('vault-keys')
async function unlock(user, password, create) {
  const saved = keys.get(user.id)
  check(
    typeof password === 'string' &&
      password.length >= 10 &&
      password.length <= 128,
    '保险箱密码需 10 至 128 位',
  )
  const salt = saved?.salt || randomBytes(16).toString('hex')
  const key = await derive(password, salt)
  if (!saved) {
    check(create, '请先创建保险箱')
    keys.set(user.id, { salt, proof: sha(key) })
  }
  check(keys.get(user.id).proof === sha(key), '保险箱密码不正确', 403)
  return key
}
function decryptor(key, v) {
  const cipher = createDecipheriv('aes-256-gcm', key, Buffer.from(v.iv, 'hex'))
  cipher.setAAD(Buffer.from(v.id))
  cipher.setAuthTag(Buffer.from(v.tag, 'hex'))
  return cipher
}
export async function vault(
  lib,
  req,
  res,
  { op, id, p, password, name },
  send,
) {
  const { user } = lib
  const index = table('vault:' + user.id)
  if (op === 'status') return send(200, { exists: !!keys.get(user.id) })
  check(user.write || ['list', 'read'].includes(op), '只读账号', 403)
  const key = await unlock(user, password, op === 'init')
  if (op === 'init' || op === 'list')
    return send(
      200,
      index.all().map(({ id, name, size, time }) => ({ id, name, size, time })),
    )
  if (op === 'seal' || op === 'upload') {
    const source = op === 'seal' ? await lib.resolve(p) : null
    const s = source ? await fs.stat(source) : null
    const size = s ? s.size : Number(req.headers['content-length'])
    check(!s || s.isFile())
    await lib.space(size)
    id = randomUUID()
    const file = path.join(lib.vault, id)
    const iv = randomBytes(12)
    const cipher = createCipheriv('aes-256-gcm', key, iv)
    cipher.setAAD(Buffer.from(id))
    const filename = source ? path.basename(p) : name
    check(
      typeof filename === 'string' &&
        filename.length > 0 &&
        filename.length < 250 &&
        !/[\\/\x00-\x1f]/.test(filename),
    )
    try {
      await pipeline(
        source ? createReadStream(source) : req,
        cipher,
        createWriteStream(file, { flags: 'wx' }),
      )
      const v = {
        id,
        name: filename,
        size,
        time: Date.now(),
        iv: iv.toString('hex'),
        tag: cipher.getAuthTag().toString('hex'),
      }
      index.set(id, v)
    } catch (e) {
      await fs.rm(file, { force: true })
      throw e
    }
    audit(user, '加密存储')
    return send(200, { id })
  }
  const v = index.get(id)
  check(v, '找不到加密文件', 404)
  const f = path.join(lib.vault, v.id)
  if (op === 'remove') {
    await fs.unlink(f)
    index.del(id)
    audit(user, '删除加密文件')
    return send(200, {})
  }
  check(op === 'read')
  // Authenticate the entire ciphertext before emitting any plaintext.
  await pipeline(
    createReadStream(f),
    decryptor(key, v),
    async function (stream) {
      for await (const chunk of stream) void chunk
    },
  )
  res.writeHead(200, {
    'Content-Type': 'application/octet-stream',
    'Content-Length': v.size,
    'Content-Disposition':
      "attachment; filename*=UTF-8''" + encodeURIComponent(v.name),
  })
  return pipeline(createReadStream(f), decryptor(key, v), res)
}
