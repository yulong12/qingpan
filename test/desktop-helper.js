import { readFile } from 'node:fs/promises'
import path from 'node:path'
import { setTimeout as wait } from 'node:timers/promises'
export async function desktop(dir, password = 'test-only-credential') {
  for (let i = 0; i < 100; i++) {
    let ep
    try {
      ep = JSON.parse(await readFile(path.join(dir, '.desktop.json'), 'utf8'))
      const key = { 'X-QingPan-App': ep.key }
      const details = await (
        await fetch(ep.url + '/client', { headers: key })
      ).json()
      if (!details.desktop) {
        await wait(80)
        continue
      }
      const response = await fetch(
        ep.url + (details.setup ? '/setup' : '/login'),
        {
          method: 'POST',
          headers: { ...key, 'Content-Type': 'application/json' },
          body: JSON.stringify({ name: 'testAdmin', password }),
        },
      )
      const { token } = await response.json()
      if (!token) throw Error('desktop login failed')
      const headers = { ...key, authorization: 'Bearer ' + token }
      return {
        root: ep.url,
        key,
        headers,
        fetch: (url, opts = {}) =>
          fetch(url, { ...opts, headers: { ...headers, ...opts.headers } }),
      }
    } catch (err) {
      if (ep && err.message === 'desktop login failed') throw err
      await wait(80)
    }
  }
  throw Error('Desktop server did not start')
}
