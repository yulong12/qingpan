import { sha256 } from './sha2.js'
const $ = (id) => document.getElementById(id)
const icons = {
  phone: 'M7 2h10q2 0 2 2v16q0 2-2 2H7q-2 0-2-2V4q0-2 2-2M11 18h2',
  upload: 'M12 16V3m-6 6 6-6 6 6M3 15v5h18v-5',
  download: 'M12 3v13m-6-6 6 6 6-6M3 16v5h18v-5',
  search: 'M17 10a7 7 0 1 1-14 0 7 7 0 1 1 14 0m-2 5 6 6',
  disk: 'M2 13l4-9h12l4 9v7H2zM2 13h20m-5 3.5h1',
  refresh: 'M20 10a8 8 0 1 0-1 7M20 4v6h-6',
  file: 'M5 2h9l5 5v15H5zM14 2v6h5M9 13h6m-6 4h4',
}
const icon = (k) =>
  '<svg viewBox="0 0 24 24" stroke="currentColor" stroke-width="1.8" stroke-linejoin="round" stroke-linecap="round" fill="none"><path d="' +
  icons[k] +
  '"/></svg>'
document.querySelectorAll('i').forEach((i) => (i.innerHTML = icon(i.dataset.i)))
const groups = ['全部', '图片', '视频', '文档', '音频', '其他']
function category(name) {
  const ext = name.toLowerCase().split('.').pop()
  return (
    [
      'jpg jpeg png gif webp heic heif bmp avif',
      'mov mp4 avi mkv m4v webm',
      'pdf txt doc docx ppt pptx xls xlsx csv md pages',
      'wav mp3 flac aac m4a ogg',
      '',
    ].findIndex((s, i) => i === 4 || s.split(' ').includes(ext)) + 1
  )
}
function size(bytes) {
  let i = 0
  while (bytes >= 1024 && i < 4) {
    bytes /= 1024
    i++
  }
  return Number(bytes.toFixed(1)) + ' ' + ['B', 'KB', 'MB', 'GB', 'TB'][i]
}
let view = localStorage.getItem('view') || 'list'
let sort = localStorage.getItem('sort') || 'time'
let entries = [],
  filter = 0
const endpoint = (name) => '/file?name=' + encodeURIComponent(name)
function row(name) {
  const el = document.createElement('div')
  el.className = 'row'
  el.innerHTML =
    '<i>' +
    icon('file') +
    '</i><div><span></span><small class="meta"></small></div>'
  el.querySelector('span').textContent = name
  return el
}

let panel = $('panel')
let client = {}
const native = window.webkit?.messageHandlers?.drive
let data,
  dir = '',
  mode = '文件',
  selecting = false
const selected = new Set()
const parent = (p) => p.split('/').slice(0, -1).join('/')
const el = (tag, text = '', cls = '') =>
  Object.assign(document.createElement(tag), {
    textContent: text,
    className: cls,
  })
function button(text, fn, cls = '') {
  const b = el('button', text, cls)
  b.onclick = async () => {
    try {
      await fn()
    } catch (e) {
      notice(e.message)
      await refresh()
    }
  }
  return b
}

let activePage = 'myFiles'
const positions = new Map()
let logQuery = '',
  settingsDraft = {}
const pages = {
  myFiles: showDrive,
  myTransfers: transferLog,
  overview: dashboard,
  accounts: admin,
  schedule: maintenance,
  logs: logView,
}
function confirmAction(message, action = '确认') {
  if (!client.desktop) return window.confirm(message)
  if ($('confirmation')) return false
  const dialog = el('dialog')
  dialog.id = 'confirmation'
  dialog.setAttribute('aria-labelledby', 'confirmTitle')
  dialog.setAttribute('aria-describedby', 'confirmMessage')
  const title = el(
    'h2',
    action === '确认' ? '轻盘 · 确认操作' : '轻盘 · ' + action,
  )
  title.id = 'confirmTitle'
  const description = el('p', message)
  description.id = 'confirmMessage'
  const actions = el('div')
  const cancel = button('取消', () => dialog.close())
  cancel.autofocus = true
  actions.append(
    cancel,
    button(
      action,
      () => dialog.close('yes'),
      action === '停止服务' ? 'stop' : 'primary',
    ),
  )
  dialog.append(title, description, actions)
  document.body.append(dialog)
  return new Promise((resolve) => {
    dialog.onclose = () => {
      dialog.remove()
      resolve(dialog.returnValue === 'yes')
    }
    dialog.showModal()
  })
}
function notice(message) {
  if (!client.desktop) return alert(message)
  const status = $('feedback')
  status.textContent = message
  status.hidden = false
}
function activate(id) {
  if (!panel.dataset.detail) positions.set(activePage, scrollY)
  activePage = id
  $('feedback').hidden = true
  for (const key of Object.keys(pages)) {
    if (key === id) $(key).setAttribute('aria-current', 'page')
    else $(key).removeAttribute('aria-current')
  }
}
function restorePosition() {
  window.scrollTo(0, positions.get(activePage) || 0)
}
function showDrive() {
  activate('myFiles')
  panel.hidden = true
  delete panel.dataset.detail
  panel.replaceChildren()
  $('drive').hidden = false
  restorePosition()
}
function closeView() {
  if (!client.desktop) return panel.close()
  if (!panel.hidden) return pages[activePage]()
}
function openView(title, page) {
  if (!client.desktop) {
    panel.replaceChildren(button('×', closeView, 'close'), el('h2', title))
    if (!panel.open) panel.showModal()
    return panel
  }
  activate(page || activePage)
  $('drive').hidden = true
  const next = el('section')
  next.id = 'panel'
  next.dataset.page = activePage
  if (!page) {
    next.dataset.detail = 'true'
    next.append(button('← 返回' + $(activePage).textContent, closeView, 'back'))
  }
  next.append(el('h2', title))
  panel.replaceWith(next)
  panel = next
  window.scrollTo(0, 0)
  return next
}
panel.onclose = () => panel.replaceChildren()
document.addEventListener('keydown', (event) => {
  if (
    event.key === 'Escape' &&
    client.desktop &&
    !$('confirmation') &&
    panel.dataset.detail
  )
    closeView()
})
async function loadPage(title, page, route) {
  const target = openView(title, page)
  const loading = el('p', '正在加载…')
  target.append(loading)
  try {
    const result = await api(route)
    if (!loading.isConnected) return
    loading.remove()
    requestAnimationFrame(() => {
      if (target === panel && !target.hidden && client.desktop)
        restorePosition()
    })
    return result
  } catch (e) {
    if (!loading.isConnected) return
    loading.textContent = e.message
    target.append(button('重试', pages[page]))
    if (e.status === 401) await refresh()
  }
}
function editField(title, label, value, save) {
  if (!client.desktop) {
    const result = prompt(label, value)
    if (result !== null) return save(result)
    return
  }
  const target = openView(title)
  const field = input(label, value)
  const submit = button(
    '保存',
    async () => {
      if (!field.value.trim()) return notice('请填写内容')
      await save(field.value.trim())
      if (target === panel && !target.hidden) await closeView()
    },
    'primary',
  )
  field.onkeydown = (e) => {
    if (e.key === 'Enter' && !e.isComposing) submit.click()
  }
  target.append(el('p', label), field, submit)
  field.select()
}
async function api(route, body) {
  const r = await fetch(
    '/' + route,
    body
      ? {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify(body),
        }
      : {},
  )
  const payload = await r.json()
  if (!r.ok)
    throw Object.assign(Error(payload.error || '连接失败'), {
      status: r.status,
    })
  return payload
}
function navigate(next, path = '') {
  mode = next
  dir = path
  selecting = false
  filter = 0
  selected.clear()
  $('search').value = ''
  render()
}
async function act(op, paths, extra = {}) {
  const origin = panel
  await api('action', { op, paths, ...extra })
  if (origin === panel) closeView()
  selecting = false
  selected.clear()
  await refresh()
}
function download(paths) {
  if (native) {
    native.postMessage({
      action: 'download',
      paths,
      zip: !!entries.find((e) => e.path === paths[0])?.dir,
    })
    return
  }
  const a = el('a')
  a.href =
    paths.length === 1 && !entries.find((e) => e.path === paths[0])?.dir
      ? endpoint(paths[0])
      : '/zip?' + new URLSearchParams(paths.map((p) => ['path', p]))
  a.download = ''
  a.click()
}
function operations(paths) {
  const single = paths.length === 1
  const e = single && entries.find((e) => e.path === paths[0])
  openView(single ? e.name : '已选 ' + paths.length + ' 项')
  const add = (text, fn, cls) => panel.append(button(text, fn, cls))
  add('下载', () => download(paths))
  if (single) {
    add('详细信息与版本', () => details(e))
    if (!e.dir) {
      if (!native) add('断点下载', () => resumeDownload(e))
      if (data.write) {
        add('生成限时分享', () => sharing(e))
        if (data.secure) add('加密复制到保险箱', () => safeBox(e))
        if (/\.zip$/i.test(e.name))
          add('解压到当前目录', async () => {
            await api('extract?name=' + encodeURIComponent(e.path), {})
            closeView()
            await refresh()
          })
      }
    }
    add(e.star ? '取消收藏' : '加入收藏', () => act('star', paths))
    if (native && !e.dir)
      add('保存到离线文件', () =>
        native.postMessage({ action: 'offline', paths }),
      )
  }
  if (!data.write) return
  if (single)
    add('重命名', () => {
      return editField('重命名', '新名称', e.name, (name) => {
        if (name && name !== e.name) return act('rename', paths, { name })
      })
    })
  for (const [op, title] of [
    ['move', '移动'],
    ['copy', '复制'],
  ]) {
    add(title + '到…', () => {
      openView(title + '到')
      const select = el('select')
      for (const path of [
        '',
        ...entries.filter((e) => e.dir).map((e) => e.path),
      ]) {
        if (paths.some((p) => path === p || path.startsWith(p + '/'))) continue
        select.add(new Option(path || '根目录', path))
      }
      select.value = dir
      panel.append(
        select,
        button(
          '确认' + title,
          () => act(op, paths, { target: select.value }),
          'primary',
        ),
      )
    })
  }
  add(
    '移入回收站',
    async () => {
      if (await confirmAction('将 ' + paths.length + ' 项移入回收站？'))
        return act('trash', paths)
    },
    'danger',
  )
}
function preview(e) {
  const type = category(e.name)
  if (e.dir) return navigate('文件', e.path)
  if (/\.(pdf|docx?|xlsx?|pptx?|txt|csv|md)$/i.test(e.name)) return documentPreview(e)
  if (![1, 2, 4].includes(type)) return operations([e.path])
  openView(e.name)
  const viewer = el(type === 1 ? 'img' : type === 2 ? 'video' : 'audio')
  viewer.controls = true
  viewer.playsInline = true
  viewer.onerror = () =>
    viewer.replaceWith(el('p', '当前设备不支持此格式，请下载后查看。'))
  viewer.src = endpoint(e.path) + '&view'
  panel.append(
    viewer,
    button('下载', () => download([e.path])),
    button('更多操作', () => operations([e.path])),
  )
  if (type === 1) {
    const movie = entries.find(
      (m) =>
        !m.dir &&
        category(m.name) === 2 &&
        ((e.live && m.live === e.live) ||
          (!e.live &&
            /\.mov$/i.test(m.name) &&
            m.path.replace(/\.[^.]+$/, '') === e.path.replace(/\.[^.]+$/, ''))),
    )
    if (movie)
      panel.append(
        button('播放动态照片', async () => {
          const video = el('video')
          video.playsInline = true
          video.controls = true
          video.src = endpoint(movie.path) + '&view'
          viewer.hidden = true
          video.onended = () => {
            video.remove()
            viewer.hidden = false
          }
          video.onerror = () => {
            video.remove()
            viewer.hidden = false
            notice('当前设备无法播放此视频编码')
          }
          panel.insertBefore(video, viewer)
          await video.play()
        }),
      )
  }
  api('action', { op: 'recent', paths: [e.path] }).catch(() => {})
  e.recent = Date.now()
}
async function admin() {
  const a = await loadPage('账号与设备', 'accounts', 'admin')
  if (!a) return
  const change = async (params) => {
    const origin = panel
    await api('admin', params)
    await refresh()
    if (origin === panel && !panel.hidden) await admin()
  }
  panel.append(button('＋ 新建账号', () => newAccount(change), 'primary'))
  for (const u of a.users) {
    const box = el('section')
    box.append(
      el(
        'strong',
        u.name + ' · ' + (u.role === 'admin' ? '管理员' : '普通账号'),
      ),
      el(
        'p',
        u.disabled
          ? '已停用'
          : (u.write ? '读写' : '只读') + ' · 配对码 ' + u.code,
      ),
    )
    box.append(
      el('small', u.path),
      button('密码设置', () => changePassword(u)),
      button('配额 · ' + (u.quota ? size(u.quota) : '不限'), () => {
        return editField(
          '设置配额 · ' + u.name,
          '容量上限，GiB（0 不限制）',
          String((u.quota || 0) / 1073741824),
          (gb) => {
            const quota = Math.floor(Number(gb) * 1073741824)
            if (!Number.isSafeInteger(quota) || quota < 0)
              throw Error('请输入有效容量')
            return change({ op: 'quota', id: u.id, quota })
          },
        )
      }),
      button('迁移存储', () =>
        editField(
          '迁移存储 · ' + u.name,
          '输入已有的本机目录，例如 D:/网盘。将创建独立子目录，校验后切换，原目录保留。',
          '',
          async (dir) => {
            if (
              dir &&
              (await confirmAction('迁移期间暂时停止写入，是否继续？'))
            ) {
              const result = await api('ops', { op: 'migrate', dir, id: u.id })
              await refresh()
              if (activePage === 'accounts') await admin()
              notice('已切换至 ' + result.dest)
            }
          },
        ),
      ),
    )
    box.append(button('更换配对码', () => change({ op: 'rotate', id: u.id })))
    if (u.id !== 'owner' && data.uid === 'owner')
      box.append(
        button(u.role === 'admin' ? '改为普通账号' : '设为管理员', async () => {
          if (await confirmAction('更改角色将注销该账号所有设备，是否继续？'))
            return change({
              op: 'role',
              id: u.id,
              role: u.role === 'admin' ? 'user' : 'admin',
            })
        }),
      )
    if (u.id !== 'owner' && (u.role !== 'admin' || data.uid === 'owner'))
      box.append(
        u.role === 'admin'
          ? el('span')
          : button(u.write ? '设为只读' : '允许读写', () =>
              change({ op: 'permission', id: u.id, write: !u.write }),
            ),
        button(u.disabled ? '恢复账号' : '停用并断开', async () => {
          if (await confirmAction('确认更改账号状态？'))
            return change({ op: 'disable', id: u.id })
        }),
      )
    for (const d of a.devices.filter((d) => d.user === u.id)) {
      box.append(
        el('p', d.peer + ' · ' + new Date(d.time).toLocaleString()),
        el('small', d.agent),
        button(
          '撤销设备',
          async () => {
            if (await confirmAction('断开此设备并更换该账号配对码？'))
              return change({ op: 'revoke', id: d.id })
          },
          'danger',
        ),
      )
    }
    panel.append(box)
  }
  panel.append(button('操作日志', pages.logs))
}
function newAccount(change) {
  openView('新建账号')
  const name = input('账号名称'),
    password = input('初始密码（至少 10 位）', '', 'password')
  name.maxLength = 40
  const role = el('select')
  role.add(new Option('普通账号', 'user'))
  if (data.uid === 'owner') role.add(new Option('管理员账号', 'admin'))
  const write = el('select')
  write.add(new Option('读写文件', 'yes'))
  write.add(new Option('只读文件', 'no'))
  role.onchange = () => {
    write.hidden = role.value === 'admin'
  }
  panel.append(
    el('p', '新账号拥有独立的文件库。'),
    name,
    password,
    role,
    write,
    button(
      '创建账号',
      () => {
        if (password.value.length < 10) return notice('请设置至少 10 位的密码')
        return change({
          op: 'create',
          name: name.value,
          password: password.value,
          role: role.value,
          write: write.value === 'yes',
        })
      },
      'primary',
    ),
  )
}
function profile() {
  openView(data.user)
  panel.append(
    el('p', (data.write ? '读写' : '只读') + ' · ' + location.host),
    el('strong', '剩余 ' + size(data.free)),
  )
  panel.append(
    button('传输历史', transferLog),
    button('我的分享', () => sharing()),
    button('私密保险箱', () => safeBox()),
  )
  if (data.quota) panel.append(el('p', '容量上限 ' + size(data.quota)))
  if (data.admin)
    panel.append(
      button(
        '服务器管理' + (data.alerts ? ' · ' + data.alerts + ' 条提醒' : ''),
        dashboard,
        'accent',
      ),
    )
  const totals = groups.map(() => 0)
  for (const e of entries) if (!e.dir) totals[category(e.name)] += e.size
  totals[0] = totals.reduce((a, b) => a + b)
  groups.forEach((g, i) => panel.append(el('p', g + ' · ' + size(totals[i]))))
  if (data.admin) panel.append(button('管理账号和设备', admin, 'primary'))
  if (!native && !data.desktop)
    panel.append(
      button('断开配对', async () => {
        await api('logout', {})
        location.reload()
      }),
    )
}
function render(limit = 150) {
  if (!data) return
  if (!Number.isInteger(limit)) limit = 150
  const trash = mode === '回收站',
    album = mode === '相册',
    search = $('search').value.trim().toLowerCase()
  const list = (trash ? data.trash : entries).filter((e) => {
    if (!e.name.toLowerCase().includes(search)) return false
    const type = e.dir ? 0 : category(e.name)
    if (album)
      return (
        (type === 1 || type === 2) && (!dir || e.path.startsWith(dir + '/'))
      )
    if (trash) return true
    if (filter && filter !== type) return false
    if (mode === '收藏') return e.star
    if (mode === '最近') return e.recent
    return search ? true : parent(e.path) === dir
  })
  if (!album && mode !== '最近')
    list.sort(
      (a, b) =>
        Number(b.dir) - Number(a.dir) ||
        (sort === 'name'
          ? a.name.localeCompare(b.name, 'zh-CN', { numeric: true })
          : sort === 'type'
            ? a.name.split('.').pop().localeCompare(b.name.split('.').pop())
            : b[sort] - a[sort]),
    )
  if (mode === '最近') list.sort((a, b) => b.recent - a.recent)
  if (album) list.sort((a, b) => (b.taken || b.time) - (a.taken || a.time))
  $('count').textContent = list.length
  $('upload').hidden = !data.write
  document.querySelector('.hint').hidden = !data.write
  document
    .querySelector('nav')
    .replaceChildren(
      ...['文件', '相册', '收藏', '最近', '回收站', '我的'].map((n) =>
        button(
          n,
          () => (n === '我的' ? profile() : navigate(n)),
          n === mode ? 'current' : '',
        ),
      ),
    )
  document.querySelector('.tools h2').textContent =
    mode === '文件' ? '全部文件' : mode
  const bar = $('bar')
  bar.replaceChildren()
  if (album) {
    const albums = el('select')
    albums.ariaLabel = '选择相册'
    albums.add(new Option('所有照片和视频', ''))
    for (const folder of entries.filter((e) => e.dir))
      albums.add(new Option(folder.path, folder.path))
    albums.value = dir
    albums.onchange = () => navigate('相册', albums.value)
    bar.append(albums)
    if (data.write)
      bar.append(
        button(
          '＋ 新建相册',
          async () => {
            return editField(
              '新建相册',
              '相册名称（对应根目录下的文件夹）',
              '',
              async (name) => {
                if (name) {
                  await act('mkdir', [], { name, target: '' })
                  navigate('相册', name)
                }
              },
            )
          },
          'accent',
        ),
      )
  }
  if (mode === '文件') {
    bar.append(button('根目录', () => navigate('文件')))
    if (dir) {
      const parts = dir.split('/')
      parts.forEach((s, i) =>
        bar.append(
          el('span', '/'),
          button(s, () => navigate('文件', parts.slice(0, i + 1).join('/'))),
        ),
      )
    }
    if (data.write)
      bar.append(
        button(
          '＋ 新建文件夹',
          () => {
            return editField(
              '新建文件夹',
              '文件夹名称',
              '',
              (name) => name && act('mkdir', [], { name, target: dir }),
            )
          },
          'accent',
        ),
      )
  }
  if (!trash && !album)
    bar.append(
      button(selecting ? '完成' : '多选', () => {
        selecting = !selecting
        selected.clear()
        render()
      }),
    )
  if (album) bar.append(button('照片整理', photoTools))
  if (!album && !trash) {
    if (mode === '文件') bar.append(button('目录树', tree, 'showTree'))
    if (mode !== '最近') {
      const order = el('select')
      order.ariaLabel = '排序'
      for (const [k, v] of Object.entries({
        time: '时间 ↓',
        size: '大小 ↓',
        name: '名称 ↑',
        type: '类型 ↑',
      }))
        order.add(new Option(v, k))
      order.value = sort
      order.onchange = () => {
        sort = order.value
        localStorage.setItem('sort', sort)
        render()
      }
      bar.append(order)
    }
    bar.append(
      button(view === 'list' ? '网格' : '列表', () => {
        view = view === 'list' ? 'grid' : 'list'
        localStorage.setItem('view', view)
        render()
      }),
    )
  }
  $('tabs').hidden = trash || album
  $('tabs').replaceChildren(
    ...groups.map((g, i) =>
      button(
        g,
        () => {
          selected.clear()
          filter = i
          render()
        },
        filter === i ? 'active' : '',
      ),
    ),
  )
  $('batch').hidden = !selecting
  $('batch').replaceChildren(
    button('全选', () => {
      for (const e of list) selected.add(e.path)
      render()
    }),
    button('取消全选', () => {
      selected.clear()
      render()
    }),
    button(
      '操作 (' + selected.size + ')',
      () => {
        if (selected.size) operations([...selected])
      },
      'accent',
    ),
  )
  const rows = $('rows')
  rows.className = album ? 'album' : !trash && view === 'grid' ? 'tiles' : ''
  rows.replaceChildren()
  let date = ''
  for (const e of list.slice(0, limit)) {
    if (album) {
      const stamp = new Date(e.taken || e.time).toLocaleDateString('zh-CN')
      if (stamp !== date) {
        date = stamp
        rows.append(el('h3', date))
      }
      const tile = button('', () => preview(e))
      const img = el(category(e.name) === 1 ? 'img' : 'video')
      img.loading = 'lazy'
      img.muted = true
      img.playsInline = true
      img.preload = 'metadata'
      img.src =
        endpoint(e.path) +
        '&view&thumb' +
        (img.tagName === 'VIDEO' ? '#t=0.1' : '')
      tile.append(img, el('span', e.name))
      rows.append(tile)
      continue
    }
    const r = row((e.star ? '★ ' : '') + e.name)
    if (!trash && !e.dir && category(e.name) === 1) {
      const pic = el('img')
      pic.loading = 'lazy'
      pic.alt = ''
      pic.src = endpoint(e.path) + '&thumb&view'
      pic.onerror = () => pic.remove()
      pic.onclick = () => preview(e)
      r.querySelector('i').replaceWith(pic)
    }
    if (e.dir)
      r.querySelector('i').innerHTML =
        '<svg viewBox="0 0 24 24" fill="currentColor"><path d="M2 4h8l2 3h10v13H2Z"/></svg>'
    r.querySelector('small').textContent =
      (e.dir ? '文件夹' : size(e.size)) +
      ' · ' +
      new Date(e.time).toLocaleString('zh-CN', { hour12: false }) +
      (trash || search || mode !== '文件' ? ' · /' + parent(e.path) : '')
    if (trash) {
      if (data.write)
        r.append(
          button('恢复', () => act('restore', [e.id])),
          button(
            '彻底删除',
            async () => {
              if (await confirmAction('永久删除「' + e.name + '」？无法恢复。'))
                return act('purge', [e.id])
            },
            'danger',
          ),
        )
    } else {
      const target = r.querySelector('div')
      const toggle = () => {
        selected.has(e.path) ? selected.delete(e.path) : selected.add(e.path)
        render()
      }
      target.tabIndex = 0
      target.role = 'button'
      target.onclick = () => (selecting ? toggle() : preview(e))
      target.onkeydown = (ev) => {
        if (ev.key === 'Enter') target.click()
      }
      if (selecting) {
        const c = el('input')
        c.type = 'checkbox'
        c.checked = selected.has(e.path)
        c.onchange = toggle
        c.ariaLabel = '选择 ' + e.name
        r.prepend(c)
      } else {
        if (!e.dir) {
          const a = el('a')
          a.href = endpoint(e.path)
          a.download = e.name
          a.ariaLabel = '下载 ' + e.name
          a.innerHTML = '<i>' + icon('download') + '</i>'
          a.onclick = (ev) => {
            e.recent = Date.now()
            if (native) {
              ev.preventDefault()
              download([e.path])
            }
          }
          r.append(a)
        }
        const more = button('•••', () => operations([e.path]))
        more.ariaLabel = '管理 ' + e.name
        r.append(more)
      }
    }
    rows.append(r)
  }
  if (list.length > limit)
    rows.append(
      button(
        '加载更多 · 剩余 ' + (list.length - limit) + ' 项',
        () => render(limit + 150),
        'moreItems',
      ),
    )
  if (!list.length) {
    const empty = el(
      'div',
      search || filter
        ? '没有匹配的文件'
        : mode === '文件'
          ? '暂无文件，上传后将在这里显示'
          : mode + '暂无内容',
      'empty',
    )
    empty.innerHTML =
      '<svg viewBox="0 0 100 76"><ellipse cx="50" cy="66" rx="45" ry="6" fill="#f1f5fb"/><path d="M13 59V20Q13 15 18 15H41L49 23H82Q87 23 87 28V59Z" fill="#a6c5f8"/><rect x="28" y="8" width="45" height="48" rx="5" fill="#ecf4ff" stroke="#c4d9fa"/><path d="M10 35Q9 30 15 30H85Q91 30 90 35L85 61Q84 65 79 65H21Q16 65 15 61Z" fill="#d4e5ff"/></svg>' +
      empty.textContent
    rows.append(empty)
  }
}
async function refresh() {
  try {
    data = await api('files?deep')
    entries = data.entries
    $('manager').hidden = !data.admin
    if (data.desktop) {
      document.body.className = 'desktop'
      $('signin').hidden = true
      if ($('rail').hidden) activate('myFiles')
      $('rail').hidden = false
      $('identity').textContent = data.user
      $('role').textContent = data.admin ? '管理员' : '普通账号'
      $('management').hidden = !data.admin
      $('stopService').hidden = data.uid !== 'owner'
      $('stopService').onclick = async () => {
        if (
          !(await confirmAction(
            '停止服务后，所有设备将断开连接。下次打开轻盘时会重新启动。',
            '停止服务',
          ))
        )
          return
        try {
          await api('ops', { op: 'stop' })
          document.body.className = 'signing'
          const notice = el('section', '', 'stopped')
          notice.append(
            el('h2', '服务已停止'),
            el('p', '请关闭此窗口，再次启动轻盘即可恢复服务。'),
          )
          document.body.replaceChildren(notice)
        } catch (e) {
          notice(e.message)
        }
      }
      for (const [id, open] of Object.entries(pages)) $(id).onclick = open
      $('signout').onclick = async () => {
        if (!(await confirmAction('确定退出当前账号？', '退出登录'))) return
        try {
          await api('logout', {})
        } finally {
          location.reload()
        }
      }
    }
    $('manager').textContent = data.alerts ? '管理 · ' + data.alerts : '管理'
    $('manager').onclick = dashboard
    if (dir && !entries.some((e) => e.dir && e.path === dir)) dir = ''
    $('login').hidden = true
    $('drive').hidden = data.desktop && !panel.hidden
    $('state').className = 'online'
    $('state').textContent = '局域网已连接'
    $('free').textContent =
      '可用空间 ' + size(data.free) + (data.low ? ' · 空间不足' : '')
    $('pair').hidden = !data.code
    if (data.code) {
      $('pin').textContent = data.code
      $('url').textContent = data.url
    }
    $('error').textContent = ''
    render()
  } catch (e) {
    $('state').className = ''
    if (e.status === 401) {
      $('drive').hidden = true
      if (client.desktop) {
        showSignIn()
        return
      }
      $('login').hidden = false
      $('state').textContent = '等待配对'
      if (native) native.postMessage({ action: 'expired' })
    } else {
      $('state').textContent = '连接失败'
      $('error').replaceChildren(e.message, button('重试', refresh))
    }
  }
}
document.querySelector('#login form').onsubmit = async (ev) => {
  ev.preventDefault()
  try {
    const r = await fetch('/pair', {
      method: 'POST',
      headers: { 'X-Code': $('code').value },
    })
    if (!r.ok) throw Error((await r.json()).error || '无法连接')
    $('code').value = ''
    $('err').textContent = ''
    await refresh()
  } catch (e) {
    $('err').textContent = e.message
  }
}
$('pair').onclick = () => {
  if (!client.desktop) return document.querySelector('dialog').showModal()
  const target = openView('连接 iPhone')
  target.append(
    el('p', '连接同一 Wi-Fi，在轻盘 App 中输入服务器地址'),
    el('strong', data.url),
    el('p', '也可以在局域网中查找服务器，核对地址后输入配对码。'),
    el('b', data.code),
    el('p', '此码仅授权本账号的文件访问，不能用于登录管理员后台。'),
  )
}
$('close').onclick = () => document.querySelector('dialog').close()
$('refresh').onclick = refresh
$('search').oninput = () => {
  selected.clear()
  render()
}
$('upload').onclick = () =>
  native ? native.postMessage({ action: 'upload', dir }) : $('picker').click()

const lanes = [Promise.resolve(), Promise.resolve(), Promise.resolve()]
let nextLane = 0
const assigned = new Map()
const retries = new Set()
window.addEventListener('online', () => {
  for (const resume of retries) resume()
})
const block = 4 * 1024 * 1024
function enqueue(files) {
  if (!data?.write) return
  for (const file of files) {
    const target = dir
    const r = row(file.name),
      msg = r.querySelector('small')
    const laneKey = target + '/' + file.name.toLowerCase()
    if (!assigned.has(laneKey)) assigned.set(laneKey, nextLane++ % lanes.length)
    const lane = assigned.get(laneKey)
    let hash,
      id,
      ctl,
      attempts = 0,
      timer
    function retry() {
      if (r.isConnected && !ctl.signal.aborted) schedule()
    }
    const pause = button('暂停', () => {
      ctl.abort()
      pause.hidden = true
      resume.hidden = false
      msg.textContent = '已暂停'
    })
    const resume = button('继续', schedule)
    const cancel = button('取消', async () => {
      ctl.abort()
      retries.delete(retry)
      clearTimeout(timer)
      r.remove()
      if (id) await fetch('/chunk?id=' + id, { method: 'DELETE' })
    })
    r.append(pause, resume, cancel)
    $('queue').append(r)
    function schedule() {
      clearTimeout(timer)
      retries.delete(retry)
      ctl = new AbortController()
      const signal = ctl.signal
      pause.hidden = false
      resume.hidden = true
      msg.textContent = '等待上传'
      lanes[lane] = lanes[lane].then(async () => {
        try {
          signal.throwIfAborted()
          if (!hash) {
            const h = sha256.create()
            for (let n = 0; n < file.size; n += block) {
              signal.throwIfAborted()
              msg.textContent =
                '校验中 ' + Math.floor((n * 100) / file.size) + '%'
              h.update(
                new Uint8Array(await file.slice(n, n + block).arrayBuffer()),
              )
            }
            hash = Array.from(h.digest(), (x) =>
              x.toString(16).padStart(2, '0'),
            ).join('')
          }
          signal.throwIfAborted()
          let result = await api('begin', {
            name: file.name,
            dir: target,
            hash,
            size: file.size,
            taken: file.lastModified,
          })
          signal.throwIfAborted()
          id = result.id
          const start = performance.now(),
            initial = result.offset
          while (!result.path) {
            const offset = result.offset
            signal.throwIfAborted()
            const resp = await fetch('/chunk?id=' + id + '&offset=' + offset, {
              method: 'PUT',
              body: file.slice(offset, offset + block),
              signal,
            })
            result = await resp.json()
            if (!resp.ok)
              throw Object.assign(Error(result.error || '传输失败'), {
                status: resp.status,
              })
            const n = result.offset ?? file.size
            msg.textContent =
              Math.floor((100 * n) / (file.size || 1)) +
              '% · ' +
              size(
                ((n - initial) * 1000) / Math.max(1, performance.now() - start),
              ) +
              '/s'
          }
          r.replaceChildren(
            el(
              'div',
              (result.duplicate ? '已跳过重复文件 · ' : '已保存 · ') +
                result.path,
            ),
          )
          setTimeout(() => r.remove(), 7000)
          await refresh()
        } catch (e) {
          if (signal.aborted) return
          if ((e instanceof TypeError || e.status === 503) && attempts++ < 4) {
            msg.textContent = '连接中断，等待重试'
            retries.add(retry)
            timer = setTimeout(retry, 1500 * 2 ** attempts)
            return
          }
          msg.textContent = e.message
          pause.hidden = true
          resume.hidden = false
          resume.textContent = '重试'
        }
      })
    }
    schedule()
  }
}
$('picker').onchange = (e) => {
  enqueue(e.target.files)
  e.target.value = ''
}
document.ondragover = (e) => {
  e.preventDefault()
  $('hero').classList.add('drag')
}
document.ondragleave = () => $('hero').classList.remove('drag')
document.ondrop = (e) => {
  e.preventDefault()
  document.ondragleave()
  if (!$('drive').hidden) enqueue(e.dataTransfer.files)
}
function showSignIn() {
  $('confirmation')?.close()
  document.body.className = 'signing'
  panel.hidden = true
  panel.replaceChildren()
  delete panel.dataset.detail
  activePage = 'myFiles'
  positions.clear()
  settingsDraft = {}
  logQuery = ''
  $('search').value = ''
  selected.clear()
  selecting = false
  mode = '文件'
  dir = ''
  filter = 0
  $('rail').hidden = true
  $('signin').hidden = false
  $('loginTitle').textContent = client.setup ? '创建管理员账号' : '登录轻盘'
  $('loginTip').textContent = client.setup
    ? '首次使用，请为主网盘设置登录信息。原有文件会保留。'
    : '登录后将根据账号权限显示可用功能。'
  $('password').autocomplete = client.setup
    ? 'new-password'
    : 'current-password'
  $('password').placeholder = client.setup ? '至少 10 位' : '输入密码'
  $('repeatLabel').hidden = !client.setup
  $('repeat').required = client.setup
  $('submitAccount').textContent = client.setup ? '创建管理员并登录' : '登录'
  $('username').focus()
}
$('accountForm').onsubmit = async (e) => {
  e.preventDefault()
  const password = $('password').value
  $('signinError').textContent = ''
  $('submitAccount').disabled = true
  try {
    if (client.setup && password !== $('repeat').value)
      throw Error('两次输入的密码不一致')
    await api(client.setup ? 'setup' : 'login', {
      name: $('username').value.trim(),
      password,
    })
    client.setup = false
    $('accountForm').reset()
    await refresh()
  } catch (e) {
    $('signinError').textContent = e.message
  } finally {
    $('submitAccount').disabled = false
  }
}
async function boot() {
  client = await api('client')
  $('passwordLogin').hidden = !client.passwordLogin
  if (client.desktop) {
    const section = el('section')
    section.id = 'panel'
    section.hidden = true
    panel.replaceWith(section)
    panel = section
    const art = $('art').cloneNode(true)
    art.removeAttribute('id')
    art
      .querySelectorAll('[id]')
      .forEach((node) => (node.id = 'login-' + node.id))
    art
      .querySelectorAll('[fill^="url("]')
      .forEach((node) =>
        node.setAttribute(
          'fill',
          node.getAttribute('fill').replace('url(#', 'url(#login-'),
        ),
      )
    document.querySelector('.artwork').append(art)
    if (client.setup) {
      showSignIn()
      return
    }
  }
  await refresh()
}
boot().catch((e) => {
  $('error').textContent = '无法连接轻盘服务，请重新打开应用。' + e.message
})

function input(title, value = '', type = 'text') {
  const field = el('input')
  field.type = type
  field.value = value
  field.placeholder = title
  field.ariaLabel = title
  return field
}
function saveBlob(blob, name) {
  const a = el('a')
  a.href = URL.createObjectURL(blob)
  a.download = name
  a.click()
  setTimeout(() => URL.revokeObjectURL(a.href), 60000)
}
function tree() {
  openView('目录树')
  panel.append(
    button('根目录', () => {
      closeView()
      navigate('文件')
    }),
  )
  const children = new Map()
  for (const e of entries.filter((e) => e.dir)) {
    const key = parent(e.path)
    if (!children.has(key)) children.set(key, [])
    children.get(key).push(e)
  }
  function walk(key, container) {
    for (const e of children.get(key) || []) {
      const folder = el('details')
      const title = el('summary', e.name)
      folder.open = dir === e.path || dir.startsWith(e.path + '/')
      folder.append(
        title,
        button('进入目录', () => {
          closeView()
          navigate('文件', e.path)
        }),
      )
      container.append(folder)
      walk(e.path, folder)
    }
  }
  walk('', panel)
}
async function details(e) {
  openView('文件详情')
  const out = el('div')
  panel.append(out)
  out.append(
    el('p', '/' + e.path),
    el('p', e.dir ? '文件夹' : size(e.size) + ' · ' + e.size + ' 字节'),
    el('p', '修改时间 ' + new Date(e.time).toLocaleString()),
  )
  const result = await api('details?name=' + encodeURIComponent(e.path))
  out.append(el('p', '创建时间 ' + new Date(result.created).toLocaleString()))
  if (e.dir) return
  out.append(el('small', 'SHA-256 · ' + result.hash), el('h3', '历史版本'))
  const url = 'version?name=' + encodeURIComponent(e.path)
  async function action(op, id) {
    await api(url, { op, id })
    await refresh()
    if (out.isConnected) await details(e)
  }
  if (data.write) {
    const file = input('新版本', '', 'file')
    file.hidden = true
    file.onchange = async () => {
      if (
        !file.files.length ||
        !(await confirmAction('替换当前文件并保留原版本？'))
      )
        return
      try {
        const r = await fetch('/' + url, { method: 'PUT', body: file.files[0] })
        if (!r.ok) throw Error((await r.json()).error)
        await refresh()
        if (out.isConnected) await details(e)
      } catch (err) {
        notice(err.message)
      }
    }
    out.append(
      file,
      button('上传新版本', () => file.click(), 'primary'),
      button('保存当前版本', () => action('save')),
    )
  }
  for (const v of result.versions) {
    const box = el('section')
    box.append(
      el('p', new Date(v.time).toLocaleString() + ' · ' + size(v.size)),
    )
    if (data.write)
      box.append(
        button('回滚', async () => {
          if (await confirmAction('恢复所选版本？当前内容会另存为一个版本。'))
            return action('restore', v.id)
        }),
        button(
          '永久删除此版本',
          async () => {
            if (await confirmAction('确认删除此版本？'))
              return action('delete', v.id)
          },
          'danger',
        ),
      )
    out.append(box)
  }
}
async function documentPreview(e) {
  openView(e.name)
  const pdf = /\.pdf$/i.test(e.name)
  const container = el(pdf ? 'iframe' : 'pre')
  container.title = e.name
  panel.append(
    container,
    button('下载', () => download([e.path])),
    button('更多操作', () => operations([e.path])),
  )
  if (pdf) container.src = endpoint(e.path) + '&view'
  else {
    container.textContent = '读取中…'
    try {
      container.textContent =
        (await api('document?name=' + encodeURIComponent(e.path))).text ||
        '文档为空'
    } catch {
      container.textContent = '无法读取文档，请下载原件。'
    }
  }
  await api('action', { op: 'recent', paths: [e.path] })
}
async function photoTools() {
  openView('照片整理')
  const out = el('div', '正在本地分析照片，首次处理可能较慢…')
  panel.append(out)
  const result = await api('photos')
  if (!out.isConnected) return
  out.replaceChildren()
  for (const [label, list] of [
    ['完全重复', result.duplicates],
    ['相似候选', result.similar],
    ['拍摄区域', result.places],
  ]) {
    out.append(el('h3', label + ' · ' + list.length + ' 组'))
    for (const [i, g] of list.entries()) {
      const section = el('details'),
        items = list === result.places ? g[1] : g
      section.append(
        el(
          'summary',
          (list === result.places ? g[0] : '第 ' + (i + 1) + ' 组') +
            ' · ' +
            items.length +
            ' 张',
        ),
      )
      for (const p of items) {
        const entry = entries.find((e) => e.path === p)
        if (!entry) continue
        const b = button(p, () => preview(entry))
        const img = el('img')
        img.src = endpoint(p) + '&view&thumb'
        img.loading = 'lazy'
        img.className = 'mini'
        b.prepend(img)
        section.append(b)
      }
      out.append(section)
    }
  }
  if (result.skipped.length)
    out.append(el('p', '无法识别 ' + result.skipped.length + ' 个文件'))
}
function changePassword(u) {
  const target = openView('设置密码 · ' + u.name)
  const password = input('至少 10 位', '', 'password')
  panel.append(
    password,
    button(
      '保存密码',
      async () => {
        await api('admin', {
          op: 'password',
          id: u.id,
          password: password.value,
        })
        if (u.id === data.uid) {
          notice('密码已更新，请重新登录。')
          location.reload()
          return
        }
        if (target === panel) await admin()
      },
      'primary',
    ),
  )
}
$('passwordLogin').onclick = () => {
  if (!client.passwordLogin)
    return notice('请使用服务器 HTTPS 地址，或使用配对码。')
  openView('账号密码登录')
  const name = input('账号名称'),
    password = input('密码', '', 'password')
  panel.append(
    name,
    password,
    button(
      '登录',
      async () => {
        await api('login', { name: name.value, password: password.value })
        closeView()
        await refresh()
      },
      'primary',
    ),
  )
}
async function sharing(e) {
  const target = openView(e ? '限时分享' : '我的分享')
  if (e) {
    const field = input('有效小时数', '24', 'number')
    panel.append(
      el(
        'p',
        '仅限同一局域网。拥有链接的设备可免登录下载，1 至 168 小时有效。',
      ),
      field,
      button(
        '生成链接',
        async () => {
          const { link } = await api('share', {
            op: 'create',
            p: e.path,
            hours: Number(field.value),
          })
          const text = input('分享地址', link)
          text.readOnly = true
          target.append(text)
          text.select()
        },
        'primary',
      ),
    )
  } else {
    const list = await api('share', { op: 'list' })
    if (target !== panel) return
    if (!list.length) panel.append(el('p', '暂无有效链接'))
    for (const s of list)
      panel.append(
        el('p', s.p + ' · ' + new Date(s.expires).toLocaleString() + ' 到期'),
        button('撤销链接', async () => {
          await api('share', { op: 'cancel', id: s.id })
          if (target === panel) await sharing()
        }),
      )
  }
}
async function safeBox(entry) {
  if (!data.secure) return notice('请通过 HTTPS 访问保险箱。')
  const origin = panel
  const { exists } = await api('vault', { op: 'status' })
  if (origin !== panel || (client.desktop && panel.hidden)) return
  let vaultPage = openView(exists ? '打开私密保险箱' : '创建私密保险箱')
  const field = input('保险箱独立密码，至少 10 位', '', 'password')
  panel.append(
    el(
      'p',
      '忘记密码无法恢复。加密文件内容，名称和大小仍可由服务器管理员查看。',
    ),
    field,
    button(
      exists ? '解锁' : '创建',
      async () => {
        const password = field.value
        field.value = ''
        const run = (op, id) =>
          api('vault', { op, id, password, p: entry?.path })
        if (!exists) await run('init')
        async function list() {
          const items = await run('list')
          if (vaultPage !== panel || panel.hidden || !panel.isConnected) return
          vaultPage = openView('私密保险箱')
          const picker = input('直接加密上传', '', 'file')
          picker.hidden = true
          picker.onchange = async () => {
            const file = picker.files[0]
            if (!file) return
            try {
              const r = await fetch(
                '/vault?name=' + encodeURIComponent(file.name),
                {
                  method: 'PUT',
                  headers: {
                    'X-Vault': btoa(
                      String.fromCharCode(
                        ...new TextEncoder().encode(password),
                      ),
                    ),
                  },
                  body: file,
                },
              )
              if (!r.ok) throw Error((await r.json()).error)
              if (picker.isConnected) await list()
            } catch (err) {
              notice(err.message)
            }
          }
          panel.append(picker, el('p', '离开此页面后重新上锁。'))
          if (data.write)
            panel.append(
              button('直接加密上传', () => picker.click(), 'primary'),
            )
          for (const item of items) {
            const box = el('section')
            box.append(
              el('p', item.name + ' · ' + size(item.size)),
              button('解密下载', async () => {
                if (native) {
                  native.postMessage({
                    action: 'vaultDownload',
                    id: item.id,
                    name: item.name,
                    password,
                  })
                  return
                }
                const response = await fetch('/vault', {
                  method: 'POST',
                  headers: { 'Content-Type': 'application/json' },
                  body: JSON.stringify({ op: 'read', id: item.id, password }),
                })
                if (!response.ok) throw Error('解密失败')
                saveBlob(await response.blob(), item.name)
              }),
            )
            if (data.write)
              box.append(
                button(
                  '移除',
                  async () => {
                    if (await confirmAction('永久删除此加密副本？')) {
                      await run('remove', item.id)
                      await list()
                    }
                  },
                  'danger',
                ),
              )
            panel.append(box)
          }
        }
        if (entry) {
          await run('seal')
          notice('加密副本已保存。原文件仍在普通目录。')
        }
        await list()
      },
      'primary',
    ),
  )
}
async function logView() {
  const result = await loadPage('操作日志', 'logs', 'admin')
  if (!result) return
  const items = result.logs
  const query = input('搜索账号、操作或路径', logQuery),
    out = el('div')
  const filtered = () =>
    items.filter((r) =>
      JSON.stringify(r).toLowerCase().includes(query.value.toLowerCase()),
    )
  query.oninput = () => {
    logQuery = query.value
    out.replaceChildren(
      records(
        ['时间', '账号', '操作', '详情'],
        filtered().map((l) => [
          new Date(l.time).toLocaleString(),
          l.user,
          l.event,
          l.detail,
        ]),
      ),
    )
  }
  panel.append(
    query,
    button('导出筛选结果', () =>
      saveBlob(
        new Blob([JSON.stringify(filtered(), null, 2)], {
          type: 'application/json',
        }),
        '轻盘日志.json',
      ),
    ),
    out,
  )
  query.oninput()
}
function records(headings, rows) {
  if (!rows.length)
    return el(
      'p',
      activePage === 'logs' && logQuery ? '暂无匹配记录' : '暂无记录',
      'empty',
    )
  const table = el('table')
  const head = table.createTHead().insertRow()
  for (const label of headings) head.append(el('th', label))
  const body = table.createTBody()
  for (const values of rows) {
    const row = body.insertRow()
    for (const value of values) row.insertCell().textContent = value ?? '—'
  }
  return table
}
async function transferLog() {
  const list = await loadPage('传输历史', 'myTransfers', 'history')
  if (!list) return
  panel.append(
    button('刷新记录', transferLog, 'accent'),
    records(
      ['时间', '操作', '文件路径', '大小', '状态'],
      list.map((l) => [
        new Date(l.time).toLocaleString(),
        l.event,
        l.path,
        size(l.bytes || 0),
        l.state,
      ]),
    ),
  )
}
async function dashboard() {
  const d = await loadPage('运行监控', 'overview', 'ops')
  if (!d) return
  const out = el('div')
  panel.append(out)
  const meters = el('div', '', 'meters'),
    warnings = el('div')
  out.append(
    meters,
    button('账号、配额与磁盘', admin, 'primary'),
    button('操作日志', pages.logs),
    button('备份与限速', pages.schedule),
    warnings,
  )
  function update({ metrics: m, health, volumes, alerts }) {
    meters.replaceChildren()
    for (const [label, value] of [
      ['CPU', Number.isFinite(m.cpu) ? m.cpu.toFixed(1) + '%' : '未知'],
      ['内存', size(m.ram) + ' / ' + size(m.total)],
      ['接收', size(m.rx) + '/s'],
      ['发送', size(m.tx) + '/s'],
    ]) {
      const item = el('div')
      item.append(el('small', label), el('strong', value))
      meters.append(item)
    }
    warnings.replaceChildren(el('h3', '磁盘状态'))
    for (const v of volumes)
      warnings.append(
        el('p', v.name + ' · 可用 ' + size(v.free) + ' / ' + size(v.size)),
      )
    if (!health.length) warnings.append(el('p', '未取得硬盘健康数据'))
    for (const h of health)
      warnings.append(
        el(
          'p',
          h.name +
            ' · SMART ' +
            h.status +
            (h.temperature ? ' · ' + h.temperature + ' °C' : ''),
        ),
      )
    warnings.append(el('h3', '提醒 · ' + alerts.length))
    for (const a of alerts)
      warnings.append(
        el(
          'p',
          new Date(a.time).toLocaleString() +
            ' · ' +
            a.event +
            ' · ' +
            a.detail,
        ),
        button('已读', async () => {
          await api('ops', { op: 'dismiss', id: a.id })
          if (out.isConnected) await dashboard()
        }),
      )
  }
  update(d)
  async function poll() {
    if (!out.isConnected) return
    try {
      const next = await api('ops')
      if (out.isConnected) update(next)
    } catch {
      out.textContent = '无法更新监控，请重新打开'
      return
    }
    setTimeout(poll, 5000)
  }
  setTimeout(poll, 5000)
}
async function maintenance() {
  const d = await loadPage('备份与限速', 'schedule', 'ops')
  if (!d) return
  const grid = el('div', '', 'settings')
  panel.append(grid)
  const fields = {}
  for (const [k, label] of Object.entries({
    backupDir: '定时备份目录（留空关闭）',
    hour: '每日执行时间（0–23 时）',
    trashDays: '回收站永久清理天数（0 关闭）',
    partDays: '未完成分块清理天数（0 关闭）',
    upload: '上传 KiB/s（0 不限）',
    download: '下载 KiB/s（0 不限）',
  })) {
    fields[k] = input(
      label,
      settingsDraft[k] ?? d.config[k],
      k === 'backupDir' ? 'text' : 'number',
    )
    fields[k].oninput = () => {
      settingsDraft[k] = fields[k].value
    }
    const group = el('div')
    group.append(el('p', label), fields[k])
    grid.append(group)
  }
  if (d.last) panel.append(el('p', '上次备份 ' + d.last.dest))
  panel.append(
    button(
      '保存设置',
      async () => {
        if (
          +fields.trashDays.value &&
          !(await confirmAction('到期的回收站项目将永久删除，确认启用？'))
        )
          return
        const values = Object.fromEntries(
          Object.entries(fields).map(([k, v]) => [
            k,
            k === 'backupDir' ? v.value : Number(v.value),
          ]),
        )
        await api('ops', { op: 'configure', ...values })
        for (const [key, value] of Object.entries(values)) {
          if (String(value) === settingsDraft[key]) delete settingsDraft[key]
        }
        if (grid.isConnected) notice('设置已保存')
      },
      'primary',
    ),
    button('按已保存设置立即备份', async () => {
      const result = await api('ops', { op: 'backup' })
      notice('备份完成 ' + result.dest)
    }),
  )
}
async function resumeDownload(e) {
  const origin = panel
  const head = await fetch(endpoint(e.path), { method: 'HEAD' })
  const tag = head.headers.get('ETag')
  if (!head.ok || !tag) throw Error('文件暂不可用')
  const key = [data.uid, e.path, tag].join('/')
  const db = await new Promise((resolve, reject) => {
    const request = indexedDB.open('qing-downloads', 1)
    request.onupgradeneeded = () => request.result.createObjectStore('parts')
    request.onsuccess = () => resolve(request.result)
    request.onerror = () => reject(request.error)
  })
  function part(method, ...args) {
    return new Promise((resolve, reject) => {
      const r = db
        .transaction('parts', 'readwrite')
        .objectStore('parts')
        [method](...args)
      r.onsuccess = () => resolve(r.result)
      r.onerror = () => reject(r.error)
    })
  }
  const r = row(e.name),
    msg = r.querySelector('small')
  const ctl = new AbortController()
  r.append(button('暂停', () => ctl.abort()))
  if (origin === panel) closeView()
  $('queue').append(r)
  try {
    const pieces = []
    for (let i = 0; i < e.size; i += block) {
      if (ctl.signal.aborted) return
      const id = key + ':' + i
      let blob = await part('get', id)
      if (!blob) {
        const resp = await fetch(endpoint(e.path), {
          headers: {
            Range: 'bytes=' + i + '-' + Math.min(e.size - 1, i + block - 1),
            'If-Match': tag,
          },
          signal: ctl.signal,
        })
        if (resp.status !== 206) throw Error('文件已改变，请刷新后重试')
        blob = await resp.blob()
        await part('put', blob, id)
      }
      pieces.push(blob)
      msg.textContent =
        '下载中 ' +
        Math.floor((100 * Math.min(i + block, e.size)) / e.size) +
        '%'
    }
    saveBlob(new Blob(pieces), e.name)
    for (let i = 0; i < e.size; i += block) await part('delete', key + ':' + i)
  } catch (err) {
    if (!ctl.signal.aborted) throw err
  } finally {
    db.close()
    r.remove()
  }
}
