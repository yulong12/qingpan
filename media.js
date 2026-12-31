import sharp from 'sharp'
import decode from 'heic-decode'
import yauzl from 'yauzl'
import * as fs from 'node:fs/promises'
import { createWriteStream } from 'node:fs'
import { pipeline } from 'node:stream/promises'
import { promisify } from 'node:util'
import path from 'node:path'
import exifr from 'exifr'
import { crc32 } from 'node:zlib'
import { randomUUID } from 'node:crypto'
import { check, sha, valid, exclusive, table, hashFile } from './library.js'

export const imageFile = /\.(jpg|jpeg|png|webp|gif|heic|heif|avif|bmp)$/i
async function source(file) {
  const constraints = { limitInputPixels: 100000000, failOn: 'error' }
  if (!/\.hei[cf]$/i.test(file)) return sharp(file, constraints).rotate()
  check((await fs.stat(file)).size < 100 * 1024 ** 2, '原图过大，请下载查看')
  const buffer = await fs.readFile(file)
  const { width, height } = await sharp(buffer, constraints).metadata()
  check(width * height <= 100000000, '图片过大')
  const result = await decode({ buffer })
  return sharp(Buffer.from(result.data), {
    raw: { width: result.width, height: result.height, channels: 4 },
  })
}
const jobs = []
let active = 0
async function bounded(fn) {
  if (active >= 2) await new Promise((resolve) => jobs.push(resolve))
  else active++
  try {
    return await fn()
  } finally {
    if (jobs.length) jobs.shift()()
    else active--
  }
}
export async function thumbnail(lib, file, large = false) {
  check(imageFile.test(file))
  const s = await fs.stat(file)
  const id = sha([file, s.size, s.mtimeMs, s.ctimeMs, large].join('|'))
  const cache = path.join(lib.root, 'cache')
  const target = path.join(cache, id + '.jpg')
  return exclusive('image:' + id, async () => {
    if (await fs.stat(target).catch(() => null)) return target
    return bounded(async () => {
      await fs.mkdir(cache, { recursive: true })
      const temp = target + '.part'
      const w = large ? 3200 : 360
      try {
        const img = await source(file)
        await img
          .resize(w, w, { fit: 'inside', withoutEnlargement: true })
          .jpeg({ quality: large ? 90 : 76 })
          .toFile(temp)
        await fs.rename(temp, target)
        return target
      } catch {
        await fs.rm(temp, { force: true })
        check(false, '此图无法转换，请下载原件', 415)
      }
    })
  })
}
async function signature(lib, item) {
  const key = sha([item.path, item.time, item.size].join('|'))
  const index = table('images:' + lib.user.id)
  if (index.get(key)) return index.get(key)
  const f = await lib.resolve(item.path)
  const thumb = await thumbnail(lib, f)
  const pixels = await sharp(thumb)
    .resize(9, 8, { fit: 'fill' })
    .greyscale()
    .raw()
    .toBuffer()
  let bits = ''
  for (let i = 0; i < 72; i++)
    if (i % 9 !== 8) bits += pixels[i] > pixels[i + 1] ? '1' : '0'
  const head = await fs.open(f, 'r')
  let gps
  try {
    const b = Buffer.alloc(Math.min(1024 * 1024, item.size))
    await head.read(b, 0, b.length, 0)
    gps = await exifr.gps(b).catch(() => null)
  } finally {
    await head.close()
  }
  const location =
    Number.isFinite(gps?.latitude) && Number.isFinite(gps?.longitude)
      ? gps.latitude.toFixed(2) + ', ' + gps.longitude.toFixed(2)
      : '无位置'
  const sig = { path: item.path, hash: await hashFile(f), bits, location }
  index.set(key, sig)
  return sig
}
export async function photoGroups(lib) {
  const photos = (await lib.entries('', true)).filter(
    (i) => !i.dir && imageFile.test(i.name),
  )
  const places = new Map(),
    exact = new Map(),
    near = [],
    skipped = []
  const buckets = new Map()
  for (const item of photos) {
    let s
    try {
      s = await signature(lib, item)
    } catch {
      skipped.push(item.path)
      continue
    }
    for (const [map, k] of [
      [places, s.location],
      [exact, s.hash],
    ]) {
      if (!map.has(k)) map.set(k, [])
      map.get(k).push(s.path)
    }
    if (exact.get(s.hash).length > 1) continue
    const keys = Array.from(
      { length: 8 },
      (_, i) => i + ':' + s.bits.slice(i * 8, i * 8 + 8),
    )
    const candidates = new Set(keys.flatMap((k) => buckets.get(k) || []))
    let matched = false
    for (const g of candidates) {
      let dist = 0
      for (let i = 0; i < 64 && dist <= 6; i++)
        dist += Number(s.bits[i] !== g.bits[i])
      if (dist <= 6) {
        g.items.push(s.path)
        matched = true
        break
      }
    }
    if (!matched) {
      const g = { bits: s.bits, items: [s.path] }
      near.push(g)
      for (const k of keys) {
        if (!buckets.has(k)) buckets.set(k, [])
        buckets.get(k).push(g)
      }
    }
  }
  return {
    places: [...places],
    duplicates: [...exact.values()].filter((g) => g.length > 1),
    similar: near.map((g) => g.items).filter((g) => g.length > 1),
    skipped,
  }
}
async function inspectZip(file, max, callback) {
  const zip = await promisify(yauzl.open)(file, {
    lazyEntries: true,
    autoClose: false,
    strictFileNames: true,
  })
  try {
    check(zip.entryCount <= 5000, '压缩包项目过多')
    const entries = []
    let bytes = 0
    await new Promise((resolve, reject) => {
      zip
        .on('error', reject)
        .on('end', resolve)
        .on('entry', (e) => {
          try {
            const names = e.fileName.replace(/\/$/, '').split('/')
            check(
              names.every(valid) &&
                names.length <= 40 &&
                !e.isEncrypted() &&
                ((e.externalFileAttributes >>> 16) & 0xf000) !== 0xa000,
              '不支持加密或特殊路径',
            )
            bytes += e.uncompressedSize
            check(bytes <= max, '解压后体积超过限制', 413)
            entries.push(e)
            zip.readEntry()
          } catch (err) {
            reject(err)
          }
        })
      zip.readEntry()
    })
    if (callback) await callback(zip, entries, bytes)
  } finally {
    zip.close()
  }
}
export async function unpack(lib, rel) {
  check(/\.zip$/i.test(rel))
  const file = await lib.resolve(rel)
  const dest = path.join(
    path.dirname(file),
    await lib.unique(
      path.dirname(file),
      path.basename(file).slice(0, -4) || '解压文件',
    ),
  )
  const tmp = path.join(lib.parts, randomUUID())
  await fs.mkdir(tmp)
  try {
    await inspectZip(file, 4 * 1024 ** 3, async (zip, items, size) => {
      await lib.space(size)
      for (const e of items) {
        const p = path.join(tmp, e.fileName)
        if (e.fileName.endsWith('/')) {
          await fs.mkdir(p, { recursive: true })
          continue
        }
        await fs.mkdir(path.dirname(p), { recursive: true })
        const stream = await promisify(zip.openReadStream.bind(zip))(e)
        let checksum = 0
        stream.on('data', (b) => {
          checksum = crc32(b, checksum)
        })
        await pipeline(stream, createWriteStream(p, { flags: 'wx' }))
        check(checksum === e.crc32, 'ZIP 校验失败')
      }
    })
    await fs.rename(tmp, dest)
  } finally {
    await fs.rm(tmp, { recursive: true, force: true })
  }
}
export async function documentText(f) {
  check(
    (await fs.stat(f)).size < 30 * 1024 ** 2,
    '预览文件过大，请下载查看',
    413,
  )
  const ext = path.extname(f).toLowerCase()
  if (['.xlsx', '.docx'].includes(ext)) await inspectZip(f, 100 * 1024 ** 2)
  if (ext === '.docx') {
    const { default: word } = await import('mammoth')
    return (await word.extractRawText({ path: f })).value.slice(0, 500000)
  }
  if (ext === '.doc') {
    const { default: Word } = await import('word-extractor')
    return (await new Word().extract(f)).getBody().slice(0, 500000)
  }
  if (ext === '.xlsx' || ext === '.xls') {
    const excel = await import('@e965/xlsx')
    const book = excel.read(await fs.readFile(f), {
      type: 'buffer',
      sheetRows: 501,
      cellHTML: false,
      cellFormula: false,
    })
    const rows = []
    for (const sheet of book.SheetNames.slice(0, 12)) {
      rows.push('【' + sheet + '】')
      const ws = book.Sheets[sheet]
      if (!ws['!ref']) continue
      const range = excel.utils.decode_range(ws['!ref'])
      range.e.c = Math.min(range.e.c, range.s.c + 59)
      ws['!ref'] = excel.utils.encode_range(range)
      rows.push(
        excel.utils
          .sheet_to_csv(ws, { FS: '\t', blankrows: false })
          .slice(0, 100000),
      )
    }
    return rows.join('\n').slice(0, 500000)
  }
  check(['.txt', '.csv', '.md'].includes(ext))
  return (await fs.readFile(f, 'utf8')).slice(0, 500000)
}
