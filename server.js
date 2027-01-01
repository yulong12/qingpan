import {
  imageFile,
  thumbnail,
  photoGroups,
  unpack,
  documentText,
} from './media.js'
import {
  share,
  shared,
  passwordHash,
  login,
  setPassword,
  vault,
} from './privacy.js'
import {
  monitor,
  settings,
  options,
  startTasks,
  writing,
  configure,
  cleanup,
  snapshot,
  migrate,
  alertAdmin,
  pace,
  history,
  alerts,
} from './operations.js'
import { home, table, rootOf, hashFile } from './library.js'
import http from 'node:http'
import https from 'node:https'
import os from 'node:os'
import path from 'node:path'
import { BlockList } from 'node:net'
import { randomUUID, randomBytes, createHmac } from 'node:crypto'
import { readFile, stat, writeFile } from 'node:fs/promises'
import { createReadStream } from 'node:fs'
import { pipeline } from 'node:stream/promises'
import Bonjour from 'bonjour-service'
import {
  users,
  devices,
  logs,
  sha,
  check,
  pin,
  library,
  exclusive,
  audit,
  disk,
  reserve,
} from './library.js'
const port = Number(process.env.PORT || 8787)
const local = '127.0.0.1'
const privateNet = new BlockList()
privateNet.addSubnet('10.0.0.0', 8)
privateNet.addSubnet('172.16.0.0', 12)
privateNet.addSubnet('192.168.0.0', 16)
const adapters = Object.entries(os.networkInterfaces()).flatMap(
  ([name, list]) =>
    list.filter(
      (i) =>
        i.family === 'IPv4' &&
        privateNet.check(i.address) &&
        (process.env.LAN_IP
          ? i.address === process.env.LAN_IP
          : !/vpn|virtual|vmware|vethernet|tunnel|tailscale|docker|wsl/i.test(
              name,
            )),
    ),
)
const lan = adapters[0]
if (!lan && process.env.LAN_IP) throw Error('LAN_IP 必须是本机私网 IPv4 地址')
const allowed = new BlockList()
if (lan) allowed.addSubnet(lan.address, Number(lan.cidr.split('/')[1]))

if (Boolean(process.env.TLS_KEY) !== Boolean(process.env.TLS_CERT))
  throw Error('需同时指定 TLS_KEY 和 TLS_CERT')
const tls = process.env.TLS_KEY
  ? {
      key: await readFile(process.env.TLS_KEY),
      cert: await readFile(process.env.TLS_CERT),
    }
  : null
const scheme = tls ? 'https' : 'http'
const url = scheme + '://' + (lan?.address || local) + ':' + port
const types = {
  '/': 'text/html; charset=utf-8',
  '/app.js': 'text/javascript; charset=utf-8',
  '/style.css': 'text/css',
  '/icon.png': 'image/png',
  '/app.webmanifest': 'application/manifest+json',
}
const media = {
  pdf: 'application/pdf',
  jpeg: 'image/jpeg',
  jpg: 'image/jpeg',
  png: 'image/png',
  webp: 'image/webp',
  avif: 'image/avif',
  gif: 'image/gif',
  heic: 'image/heic',
  heif: 'image/heif',
  mov: 'video/quicktime',
  mp4: 'video/mp4',
  m4v: 'video/mp4',
  webm: 'video/webm',
  mp3: 'audio/mpeg',
  m4a: 'audio/mp4',
  ogg: 'audio/ogg',
  wav: 'audio/wav',
  flac: 'audio/flac',
}
const failures = new Map()
setInterval(() => failures.clear(), 60000).unref()
async function body(req) {
  check(req.headers['content-type'] === 'application/json')
  const parts = []
  let size = 0
  for await (const b of req) {
    size += b.length
    check(size <= 262144)
    parts.push(b)
  }
  try {
    return JSON.parse(Buffer.concat(parts))
  } catch {
    check(false)
  }
}
async function serve(req, res, f, preview, uid = 'public') {
  const s = await stat(f)
  check(s.isFile())
  const etag = '"' + sha([s.size, s.mtimeMs, s.ctimeMs].join(':')) + '"'
  res.setHeader('ETag', etag)
  if (req.headers['if-match'] && req.headers['if-match'] !== etag) {
    res.writeHead(412)
    return res.end()
  }
  const mime = media[path.extname(f).slice(1).toLowerCase()]
  const inline = preview && typeof mime === 'string'
  const h = {
    'Content-Type': inline ? mime : 'application/octet-stream',
    'Content-Disposition':
      (inline ? 'inline' : 'attachment') +
      "; filename*=UTF-8''" +
      encodeURIComponent(path.basename(f)).replaceAll("'", '%27'),
    'Accept-Ranges': 'bytes',
  }
  let start = 0,
    end = s.size - 1
  if (req.headers.range) {
    const match = /^bytes=(\d*)-(\d*)$/.exec(req.headers.range)
    if (match) {
      start = match[1]
        ? Number(match[1])
        : Math.max(0, s.size - Number(match[2]))
      if (match[1] && match[2]) end = Math.min(end, Number(match[2]))
    }
    if (!match || start > end) {
      res.writeHead(416, { 'Content-Range': 'bytes */' + s.size })
      return res.end()
    }
    h['Content-Range'] = 'bytes ' + start + '-' + end + '/' + s.size
  }
  res.setHeader('Content-Length', end - start + 1)
  res.writeHead(req.headers.range ? 206 : 200, {
    ...h,
    'Content-Length': end - start + 1,
  })
  if (req.method === 'HEAD' || !s.size) return res.end()
  return pipeline(
    createReadStream(f, { start, end }),
    pace('download', uid),
    res,
  )
}
const desktopKey = randomBytes(32).toString('hex')
const roleOf = (u) =>
  u.id === 'owner' || u.role === 'admin' ? 'admin' : 'user'
const needsSetup = () => !users.get('owner').password
async function setup({ name, password }) {
  return exclusive('first-admin', async () => {
    check(needsSetup(), '管理员已经初始化', 409)
    check(
      typeof name === 'string' &&
        name.trim() &&
        name.trim().length <= 40 &&
        !users.all().some((u) => u.id !== 'owner' && u.name === name.trim()),
      '请使用不重复的管理员账号',
    )
    const hash = await passwordHash(password)
    const owner = {
      ...users.get('owner'),
      name: name.trim(),
      password: hash,
      role: 'admin',
    }
    users.set('owner', owner)
    audit(owner, '首次建立管理员')
    return owner
  })
}
async function manage(
  actor,
  { op, id, name, write, quota, password, role = 'user' },
) {
  const target = users.get(id || '')
  if (actor.id !== 'owner') {
    check(
      op !== 'role' && role !== 'admin',
      '只有主管理员可以分配管理员角色',
      403,
    )
    if (target && roleOf(target) === 'admin')
      check(id === actor.id && op === 'password', '不能管理其他管理员', 403)
    if (op === 'revoke')
      check(
        roleOf(users.get(devices.get(id)?.user || '') || {}) !== 'admin',
        '不能撤销其他管理员',
        403,
      )
  }
  if (op === 'role') {
    check(
      actor.id === 'owner' &&
        target &&
        id !== 'owner' &&
        ['admin', 'user'].includes(role) &&
        target.password,
      '请先设置账号密码',
    )
    users.set(id, { ...target, role, write: role === 'admin' || target.write })
    for (const d of devices.all()) if (d.user === id) devices.del(d.id)
    audit(actor, '修改账号角色', target.name + ' ' + role)
    return
  }
  if (op === 'password') return setPassword(id, password)
  if (op === 'quota') {
    const u = users.get(id)
    check(u && Number.isSafeInteger(quota) && quota >= 0)
    users.set(id, { ...u, quota })
  } else if (op === 'revoke') {
    const d = devices.get(id)
    check(d)
    devices.del(id)
    const u = users.get(d.user)
    users.set(u.id, { ...u, code: pin() })
  } else if (op === 'create') {
    check(
      typeof name === 'string' &&
        name.trim() &&
        name.length <= 40 &&
        !users.all().some((u) => u.name === name.trim()),
      '请输入未使用的账号名',
    )
    id = randomUUID()
    check(['admin', 'user'].includes(role))
    check(password || role === 'user', '管理员必须设置密码')
    const hash = password ? await passwordHash(password) : undefined
    check(!users.all().some((u) => u.name === name.trim()), '账号已存在', 409)
    users.set(id, {
      id,
      name: name.trim(),
      role,
      password: hash,
      code: pin(),
      write: role === 'admin' || !!write,
    })
  } else {
    const u = users.get(id)
    check(u)
    if (op === 'rotate') users.set(id, { ...u, code: pin() })
    else if (op === 'permission' && roleOf(u) !== 'admin')
      users.set(id, { ...u, write: !!write })
    else if (op === 'disable' && id !== 'owner') {
      users.set(id, { ...u, disabled: !u.disabled, code: pin() })
      for (const d of devices.all()) if (d.user === id) devices.del(d.id)
    } else check(false)
  }
  audit(actor, op, id)
}
async function handle(req, res) {
  const peer = req.socket.remoteAddress
  const loopback = req.socket.localAddress === local && peer === local
  const origin = scheme + '://' + req.headers.host
  function send(status, data) {
    res.writeHead(status, { 'Content-Type': 'application/json; charset=utf-8' })
    res.end(JSON.stringify(data))
  }
  res.setHeader('Cache-Control', 'no-store')
  res.setHeader('X-Content-Type-Options', 'nosniff')
  res.setHeader(
    'Content-Security-Policy',
    "default-src 'self'; frame-ancestors 'none'; object-src 'none'; base-uri 'none'; form-action 'self'",
  )
  check(
    (loopback
      ? [local + ':' + port, 'localhost:' + port].includes(req.headers.host)
      : privateNet.check(peer) && allowed.check(peer) && origin === url) &&
      (!req.headers.origin || req.headers.origin === origin) &&
      !['cross-site', 'same-site'].includes(req.headers['sec-fetch-site']),
    '禁止访问',
    403,
  )
  const desktop = loopback && req.headers['x-qingpan-app'] === desktopKey
  const u = new URL(req.url, origin),
    route = u.pathname,
    q = u.searchParams
  const get = req.method === 'GET',
    post = req.method === 'POST',
    put = req.method === 'PUT'
  if (get && route === '/desktop-check' && loopback) {
    const nonce = q.get('nonce')
    check(/^[a-f0-9]{32}$/.test(nonce))
    return send(200, {
      proof: createHmac('sha256', desktopKey).update(nonce).digest('hex'),
    })
  }
  if (get && route === '/client')
    return send(200, {
      desktop,
      setup: desktop && needsSetup(),
      passwordLogin: !!tls || loopback,
    })
  if (get && Object.hasOwn(types, route)) {
    const data = await readFile(
      new URL(
        './public/' + (route === '/' ? 'index.html' : route.slice(1)),
        import.meta.url,
      ),
    )
    res.writeHead(200, { 'Content-Type': types[route] })
    return res.end(data)
  }
  if (get && /^\/(sha2|_md|_u64|utils)\.js$/.test(route)) {
    const data = await readFile(
      new URL('./node_modules/@noble/hashes' + route, import.meta.url),
    )
    res.writeHead(200, { 'Content-Type': 'text/javascript' })
    return res.end(data)
  }
  if (get && route.startsWith('/shared/'))
    return serve(req, res, await shared(route.slice(8)), false)
  if ((route === '/pair' || route === '/login' || route === '/setup') && post) {
    if (route === '/setup') check(desktop, '请在 Windows 客户端初始化', 403)
    if (route === '/login')
      check(tls || loopback, '密码登录请先开启 HTTPS', 403)
    const count = failures.get(peer) || 0
    check(count < 6, '请一分钟后重试', 429)
    const owner =
      route === '/setup'
        ? await setup(await body(req))
        : route === '/login'
          ? await login(await body(req))
          : users
              .all()
              .find((u) => !u.disabled && u.code === req.headers['x-code'])
    if (!owner) {
      failures.set(peer, count + 1)
      audit(users.get('owner'), '登录失败', peer)
      if (count >= 2) alertAdmin('连续登录失败', peer)
      check(false, route === '/login' ? '账号或密码错误' : '配对码错误', 401)
    }
    failures.delete(peer)
    const token = randomUUID(),
      id = sha(token)
    const appSession = desktop && route !== '/pair'
    devices.set(id, {
      desktop: appSession,
      expires: appSession ? Date.now() + 8 * 3600000 : undefined,
      id,
      user: owner.id,
      peer,
      time: Date.now(),
      agent: req.headers['user-agent']?.slice(0, 120),
    })
    audit(owner, route === '/pair' ? '配对' : '账号登录', peer)
    res.setHeader(
      'Set-Cookie',
      (appSession ? 'desktopDrive=' : 'drive=') +
        token +
        (appSession
          ? '; Path=/; HttpOnly; SameSite=Strict'
          : '; Path=/; Max-Age=31536000; HttpOnly; SameSite=Strict') +
        (tls ? '; Secure' : ''),
    )
    return send(200, { token })
  }
  const token =
    req.headers.authorization?.replace(/^Bearer /, '') ||
    req.headers.cookie
      ?.split('; ')
      .find((v) => v.startsWith(desktop ? 'desktopDrive=' : 'drive='))
      ?.split('=')[1] ||
    ''
  const device = devices.get(sha(token))
  const user = device && users.get(device.user)
  check(
    user &&
      !user.disabled &&
      (!device.desktop || desktop) &&
      (!device.expires || device.expires > Date.now()),
    '请先登录',
    401,
  )
  const admin = desktop && device.desktop && roleOf(user) === 'admin'
  if (route === '/ops' || route === '/admin')
    check(admin, '需要 Windows 管理员账号登录', 403)
  if (route === '/ops') {
    check(admin, '仅限服务器本机', 403)
    if (get) return send(200, await monitor())
    check(post)
    const input = await body(req)
    if (input.op === 'stop') {
      check(user.id === 'owner', '仅主管理员可停止服务', 403)
      audit(user, '停止服务')
      devices.del(device.id)
      res.once('finish', () => {
        Promise.all(
          servers.map((s) => new Promise((resolve) => s.close(resolve))),
        ).then(() => process.exit(0))
      })
      return send(200, {})
    }
    if (input.op === 'backup') return send(200, await snapshot())
    if (input.op === 'migrate')
      return send(200, await migrate(input.id, input.dir))
    if (input.op === 'configure') await configure(input)
    else if (input.op === 'cleanup') await writing(cleanup)
    else if (input.op === 'dismiss') alerts.del(input.id)
    else check(false)
    return send(200, {})
  }
  if (route === '/admin') {
    check(admin, '仅限服务器本机', 403)
    if (post)
      await exclusive('accounts', () =>
        body(req).then((input) => manage(user, input)),
      )
    return send(200, {
      users: users.all().map(({ password, ...u }) => ({
        ...u,
        role: roleOf(u),
        path: rootOf(u),
        passwordSet: !!password,
      })),
      devices: devices
        .all()
        .filter((d) => !d.expires || d.expires > Date.now()),
      logs: logs.all().reverse(),
      url,
    })
  }
  if (route === '/logout' && post) {
    if (device) devices.del(device.id)
    res.setHeader(
      'Set-Cookie',
      (desktop ? 'desktopDrive' : 'drive') + '=; Path=/; Max-Age=0',
    )
    return send(200, {})
  }
  const lib = await library(user)
  const name = q.get('name'),
    dir = q.get('dir') || ''
  if (route === '/files' && get) {
    const free = await disk(lib.root)
    return send(200, {
      entries: await lib.entries(dir, q.has('deep')),
      trash: lib.trash.all().reverse(),
      free,
      quota: user.quota || 0,
      uid: user.id,
      secure: !!tls || loopback,
      role: roleOf(user),
      desktop,
      admin: !!admin,
      alerts: admin ? alerts.all().length : 0,
      low: free < Math.max(reserve * 2, 5368709120),
      user: user.name,
      write: user.write,
      ...(desktop && device.desktop ? { code: user.code, url } : {}),
    })
  }
  if (get && route === '/history')
    return send(
      200,
      table('history:' + user.id)
        .all()
        .reverse(),
    )
  if (post && route === '/share')
    return send(200, await share(lib, await body(req), url))
  if (get && route === '/photos') return send(200, await photoGroups(lib))
  if (get && route === '/document')
    return send(200, { text: await documentText(await lib.resolve(name)) })
  if (get && route === '/details') {
    const f = await lib.resolve(name),
      s = await stat(f)
    return send(200, {
      created: s.birthtimeMs,
      hash: s.isFile() ? await hashFile(f) : null,
      versions: lib.history.all().filter((v) => v.path === name),
    })
  }
  if (route === '/verify' && post) {
    const { path: p, hash } = await body(req)
    const f = await lib.resolve(p)
    check((await hashFile(f)) === hash, '备份不完整', 409)
    return send(200, { verified: true })
  }
  if ((post || put) && route === '/vault') {
    check(tls || loopback, '保险箱需要 HTTPS', 403)
    const params = put
      ? {
          op: 'upload',
          name,
          password: Buffer.from(
            req.headers['x-vault'] || '',
            'base64',
          ).toString('utf8'),
        }
      : await body(req)
    return exclusive(user.id, () => vault(lib, req, res, params, send))
  }
  if (route === '/file' && (get || req.method === 'HEAD')) {
    check(name)
    const f = await lib.resolve(name)
    if (
      q.has('view') &&
      imageFile.test(f) &&
      (q.has('thumb') || /\.hei[cf]$/i.test(f))
    ) {
      return serve(
        req,
        res,
        await thumbnail(lib, f, !q.has('thumb')),
        true,
        user.id,
      )
    }
    if (get && !q.has('thumb') && !req.headers.range) {
      await lib.action({ op: 'recent', paths: [name] })
      audit(user, q.has('view') ? '预览' : '下载', name)
    }
    if (get && !q.has('view')) {
      res.once('finish', () => {
        if (res.statusCode === 200 || res.statusCode === 206)
          history(
            user,
            '下载',
            name,
            Number(res.getHeader('Content-Length')) || 0,
          )
      })
    }
    return serve(req, res, f, q.has('view'), user.id)
  }
  if (route === '/zip' && get) return lib.zip(q.getAll('path'), res)
  if (route === '/action' && post) {
    const params = await body(req)
    check(user.write || ['recent', 'star'].includes(params.op), '只读账号', 403)
    await exclusive(user.id, () => lib.action(params))
    return send(200, {})
  }
  check(user.write, '只读账号', 403)
  if (route === '/version' && (post || put)) {
    const input = put ? { op: 'replace' } : await body(req)
    return send(
      200,
      await exclusive(user.id, () =>
        lib.version(name, input.op, input.id, req),
      ),
    )
  }
  if (route === '/extract' && post) {
    await exclusive(user.id, () => unpack(lib, name))
    audit(user, 'ZIP 解压', name)
    return send(200, {})
  }
  if (route === '/begin' && post) {
    const input = await body(req),
      result = await lib.begin(input)
    if (result.duplicate)
      history(user, '上传', result.path, input.size, '重复，已跳过')
    return send(200, result)
  }
  if (route === '/chunk' && (put || req.method === 'DELETE')) {
    const id = q.get('id'),
      entry = lib.chunks.get(id)
    try {
      const result = await lib.receive(
        req,
        id,
        Number(q.get('offset')),
        req.method === 'DELETE',
        pace('upload', user.id),
      )
      if (result.path || req.method === 'DELETE')
        history(
          user,
          '上传',
          result.path || entry?.name,
          entry?.size,
          result.path ? '完成' : '取消',
        )
      return send(200, result)
    } catch (e) {
      if (entry) history(user, '上传', entry.name, entry.size, '中断或失败')
      throw e
    }
  }
  if (route === '/file' && put)
    return send(
      201,
      await lib.upload(
        req,
        name,
        dir,
        req.headers['x-sha256'],
        Number(q.get('taken')) || null,
      ),
    )
  check(false, '请求无效')
}
startTasks()
await library(users.get('owner'))
const endpointFile = path.join(home, '.desktop.json')
const servers = []

for (const host of [local, ...(lan ? [lan.address] : [])]) {
  const handler = (req, res) =>
    (['POST', 'PUT', 'DELETE'].includes(req.method) && req.url !== '/ops'
      ? writing(() => handle(req, res))
      : handle(req, res)
    ).catch((e) => {
      if (res.headersSent) return res.destroy()
      const status =
        e.status ||
        { EEXIST: 409, ENOENT: 404, ENOSPC: 507, ENOTDIR: 400 }[e.code] ||
        500
      if (status === 500) console.error(e)
      res.writeHead(status, {
        'Content-Type': 'application/json; charset=utf-8',
      })
      res.end(
        JSON.stringify({
          error: e.status
            ? e.message
            : status === 409
              ? '名称已存在'
              : '操作失败，请检查目录和磁盘空间',
        }),
      )
    })
  const server = tls
    ? https.createServer(tls, handler)
    : http.createServer(handler)
  servers.push(server)
  server.requestTimeout = 0
  server.setTimeout(120000, (s) => s.destroy())
  server.listen(port, host, async () => {
    if (host === local)
      await writeFile(
        endpointFile,
        JSON.stringify({
          url: scheme + '://' + local + ':' + port,
          key: desktopKey,
        }),
        { mode: 0o600 },
      )
    console.log(scheme + '://' + host + ':' + port)
  })
}
if (lan && process.env.DISCOVERY !== 'off' && !process.env.NODE_TEST_CONTEXT) {
  const mdns = new Bonjour({ interface: lan.address }, (e) =>
    console.warn('Bonjour', e.message),
  )
  mdns.server.mdns.on('error', (e) =>
    console.warn('无法广播设备，可手动输入地址', e.message),
  )
  const service = mdns.publish({
    name: 'QingPan-' + lan.address.replaceAll('.', '-'),
    host: 'qingpan-' + lan.address.replaceAll('.', '-') + '.local',
    type: 'qingpan',
    port,
    disableIPv6: true,
    txt: { url },
  })
  const records = service.records.bind(service)
  service.records = () =>
    records().filter((r) => r.type !== 'A' || r.data === lan.address)
}
