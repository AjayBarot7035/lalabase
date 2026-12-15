import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'

const source = readFileSync(new URL('../../../app/javascript/controllers/account_return_controller.js', import.meta.url), 'utf8')
  .replace(/^import .*\n/gm, '')
  .replace('export default class', 'class AccountReturnController')

function accountPage({ stored, entry = false, blocked = false, navigation = 'navigate' } = {}) {
  const storage = new Map([['account-return:alice', stored]])
  const Controller = runInNewContext(`${source}\nAccountReturnController`, {
    Controller: class {},
    document: { documentElement: { hasAttribute: () => false } },
    performance: { getEntriesByType: () => [{ type: navigation }] },
    get sessionStorage() {
      if (blocked) throw new Error('Storage disabled')
      return { getItem: key => storage.get(key), setItem: (key, value) => storage.set(key, value) }
    }
  })
  const link = () => ({
    href: '/home',
    title: 'Home',
    dataset: {
      accountReturn: 'home', accountReturnUser: 'alice', accountReturnEntry: entry ? 'true' : undefined,
      accountReturnLabels: JSON.stringify({ home: 'Home', ticket: 'To ticket', numbered_ticket: 'To ticket #%{number}' })
    },
    getAttribute(name) { return this[name] },
    setAttribute(name, value) { this[name] = value },
    querySelector() { return this }
  })
  const controller = new Controller()
  const desktop = link()
  const mobile = link()
  Object.assign(controller, { hasLinkTarget: true, linkTarget: desktop, linkTargets: [desktop, mobile] })
  controller.connect()
  return { desktop, mobile, storage }
}

const ticket = JSON.stringify({ key: 'ticket', number: '42', path: '/tickets?ticket_id=abc#last' })

test('restores both links in the current language, including after a hard reload', () => {
  for (const navigation of ['navigate', 'reload']) {
    const { desktop, mobile } = accountPage({ stored: ticket, entry: navigation === 'reload', navigation })
    for (const link of [desktop, mobile]) {
      assert.equal(link.href, '/tickets?ticket_id=abc#last')
      assert.equal(link.textContent, 'To ticket #42')
      assert.equal(link.title, link.textContent)
    }
  }
})

test('direct entry replaces this tab’s previous destination with the server fallback', () => {
  const { desktop, storage } = accountPage({ stored: ticket, entry: true })
  assert.equal(desktop.href, '/home')
  assert.deepEqual(JSON.parse(storage.get('account-return:alice')), { path: '/home', key: 'home' })
})

test('keeps the server link if storage is disabled, corrupt or contains an unsafe destination', () => {
  assert.equal(accountPage({ blocked: true }).desktop.href, '/home')
  assert.equal(accountPage({ stored: '{' }).desktop.href, '/home')
  for (const path of ['//example.org', '/\\example.org', '/\n/example.org', 'https://example.org', 'javascript:void(0)']) {
    const { desktop } = accountPage({ stored: JSON.stringify({ key: 'ticket', path }) })
    assert.equal(desktop.href, '/home')
    assert.equal(desktop.title, 'Home')
  }
})
