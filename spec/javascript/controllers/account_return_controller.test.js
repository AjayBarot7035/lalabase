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

// One tab: the work page remembers where the reader leaves from, and the account
// page that Turbo renders next reads it. Both share the module, as in the browser.
function tab({ storage = new Map(), location = { pathname: '/tickets', search: '', hash: '' }, ticket = null } = {}) {
  const Controller = runInNewContext(`${source}\nAccountReturnController`, {
    Controller: class {},
    URLSearchParams,
    window: { location },
    document: {
      documentElement: { hasAttribute: () => false },
      getElementById: id => (ticket && id === `ticket-content-${ticket.id}` ? { dataset: { ticketNumber: ticket.number } } : null),
      querySelector: () => (ticket && !ticket.id ? { dataset: { ticketNumber: ticket.number } } : null)
    },
    performance: { getEntriesByType: () => [{ type: 'navigate' }] },
    sessionStorage: { getItem: key => storage.get(key), setItem: (key, value) => storage.set(key, value) }
  })

  const leave = ({ source: key = 'tickets', user = 'alice', url = 'https://app.test/users/edit' } = {}) => {
    const work = new Controller()
    work.layerTarget = {
      dataset: { accountReturnSource: key, accountReturnUser: user },
      querySelectorAll: () => [{ href: 'https://app.test/users/edit' }, { href: 'https://app.test/users/preferences/edit' }]
    }
    work.remember({ detail: { url } })
  }

  const arrive = ({ user = 'alice', entry = true } = {}) => {
    const link = {
      href: '/home', title: 'Home',
      dataset: {
        accountReturn: 'home', accountReturnUser: user, accountReturnEntry: entry ? 'true' : undefined,
        accountReturnLabels: JSON.stringify({ home: 'Home', tickets: 'To tickets', ticket: 'To ticket', numbered_ticket: 'To ticket #%{number}' })
      },
      getAttribute(name) { return this[name] },
      setAttribute(name, value) { this[name] = value },
      querySelector() { return this }
    }
    const page = new Controller()
    Object.assign(page, { hasLinkTarget: true, linkTarget: link, linkTargets: [link] })
    page.connect()
    return link
  }

  return { leave, arrive, storage }
}

test('takes the open ticket, its number and the fragment from the page the account was opened on', () => {
  const location = { pathname: '/org/1/projects/2/tickets', search: '?ticket_id=abc&sort=title', hash: '#comment-3' }
  const { leave, arrive, storage } = tab({ location, ticket: { id: 'abc', number: '42' } })
  leave()
  const link = arrive()

  assert.equal(link.href, '/org/1/projects/2/tickets?ticket_id=abc&sort=title#comment-3')
  assert.equal(link.textContent, 'To ticket #42')
  assert.equal(link.dataset.accountReturn, 'ticket')
  assert.equal(JSON.parse(storage.get('account-return:alice')).number, '42')
})

test('names the list when no ticket is open, and a ticket without a number plainly', () => {
  const list = tab()
  list.leave()
  assert.equal(list.arrive().textContent, 'To tickets')

  const unnumbered = tab({ location: { pathname: '/t', search: '?ticket_id=abc', hash: '' }, ticket: { id: 'abc', number: '4a' } })
  unnumbered.leave()
  assert.equal(unnumbered.arrive().textContent, 'To ticket')
})

test('forgets the page when the visit goes anywhere but an account link', () => {
  const { leave, arrive } = tab({ ticket: { number: '7' } })
  leave({ source: 'ticket' })
  leave({ url: 'https://app.test/org/1/inbox' })
  assert.equal(arrive().href, '/home')
})

test('never hands one person’s way back to another in the same tab', () => {
  const storage = new Map([['account-return:bob', JSON.stringify({ key: 'tickets', path: '/bob' })]])
  const { leave, arrive } = tab({ storage })
  leave({ user: 'bob' })
  const link = arrive({ user: 'alice', entry: false })

  assert.equal(link.href, '/home')
  assert.deepEqual(JSON.parse(storage.get('account-return:alice')), { path: '/home', key: 'home' })
  assert.equal(JSON.parse(storage.get('account-return:bob')).path, '/bob')
})

test('keeps the server link for a stored key it has no label for', () => {
  const { desktop } = accountPage({ stored: JSON.stringify({ key: 'unknown', path: '/somewhere' }) })
  assert.equal(desktop.href, '/home')
  assert.equal(desktop.title, 'Home')
})
