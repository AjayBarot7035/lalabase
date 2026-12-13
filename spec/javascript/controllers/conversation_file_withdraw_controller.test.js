// What: the link that takes one's own file of a message back
//   (conversation_file_withdraw_controller.js) swallows every click while the
//   DELETE it started is on its way, and only that one.
// Type: node:test, the real controller in a vm with a fake document and fake
//   forms; the events come as Turbo sends them. The page:
//   spec/system/conversation_file_withdraw_spec.rb.
// Why: Turbo turns the link into a hidden form of its own after the question,
//   so there is no submitter to disable. A second click while the first request
//   ran asked again and sent a second DELETE, whose 404 Turbo drew in place of
//   the conversation. And Turbo stops the submission in flight BEFORE it asks:
//   a click on the link while a reply with files uploaded cancelled the reply,
//   also on "no". A link of a file that is gone (another tab took it back) drew
//   the 404 page over the draft.
import { test } from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { runInNewContext } from "node:vm"

const source = readFileSync(new URL("../../../app/javascript/controllers/conversation_file_withdraw_controller.js", import.meta.url), "utf8")
  .replace(/^import .*\n/gm, "")
  .replace("export default class", "class WithdrawController")

const ADDRESS = "https://example.com/org/1/conversations/2/posts/3/files/4"

function fixture({ busyForm = false } = {}) {
  const listeners = {}
  const document = {
    addEventListener: (name, listener) => { (listeners[name] ||= new Set()).add(listener) },
    removeEventListener: (name, listener) => { listeners[name]?.delete(listener) },
    querySelector: (selector) => (selector === 'form[aria-busy="true"]' && busyForm ? {} : null)
  }
  class HTMLFormElement {
    constructor(action) { this.action = action }
  }
  const Controller = runInNewContext(`${source}\nWithdrawController`, { Controller: class {}, document, HTMLFormElement, URL })
  const attributes = {}
  const controller = new Controller()
  const link = {
    removed: false,
    href: `${ADDRESS}?conversation_view=${"a".repeat(32)}`,
    setAttribute: (name, value) => { attributes[name] = value },
    removeAttribute: (name) => { delete attributes[name] },
    remove() { this.removed = true }
  }
  controller.element = link
  controller.connect()
  const send = (name, action, detail = {}) => {
    const event = { target: new HTMLFormElement(action), detail, prevented: false, preventDefault() { this.prevented = true } }
    listeners[name]?.forEach((listener) => listener(event))
    return event
  }
  const click = () => {
    const event = { prevented: false, stopped: false, preventDefault() { this.prevented = true }, stopImmediatePropagation() { this.stopped = true } }
    controller.click(event)
    return event
  }
  return { controller, attributes, listeners, send, click, link }
}

const answer = (status) => ({ fetchResponse: { response: { status }, succeeded: status < 300 } })

test("lets the first click through", () => {
  const { click } = fixture()

  assert.equal(click().prevented, false)
})

test("swallows a click while its own DELETE runs, and says it is busy", () => {
  const { send, click, attributes } = fixture()
  send("turbo:submit-start", ADDRESS)

  const event = click()
  assert.equal(event.prevented, true)
  assert.equal(event.stopped, true)
  assert.equal(attributes["aria-disabled"], "true")
})

test("is free again after a DELETE that failed, and stays busy after one that succeeded", () => {
  const failed = fixture()
  failed.send("turbo:submit-start", ADDRESS)
  failed.send("turbo:submit-end", ADDRESS, { success: false })
  assert.equal(failed.click().prevented, false)
  assert.equal(failed.attributes["aria-disabled"], undefined)

  const done = fixture()
  done.send("turbo:submit-start", ADDRESS)
  done.send("turbo:submit-end", ADDRESS, { success: true })
  assert.equal(done.click().prevented, true)
})

test("leaves alone the submissions of other forms, another file among them", () => {
  const { send, click } = fixture()
  send("turbo:submit-start", "https://example.com/org/1/conversations/2/posts/3/files/5")
  send("turbo:submit-start", "https://example.com/org/1/conversations/2/posts")

  assert.equal(click().prevented, false)
})

test("stops listening once it leaves the page", () => {
  const { controller, listeners } = fixture()
  controller.disconnect()

  assert.equal(listeners["turbo:submit-start"].size, 0)
  assert.equal(listeners["turbo:submit-end"].size, 0)
  assert.equal(listeners["turbo:before-fetch-response"].size, 0)
})

test("swallows a click while another form of the page sends, so a reply that uploads is not stopped", () => {
  const { click } = fixture({ busyForm: true })

  const event = click()
  assert.equal(event.prevented, true)
  assert.equal(event.stopped, true)
})

test("draws no answer of its own DELETE that refuses, and leaves: the page and its draft stay", () => {
  const { send, link } = fixture()
  send("turbo:submit-start", ADDRESS)

  const event = send("turbo:before-fetch-response", ADDRESS, answer(404))
  assert.equal(event.prevented, true)
  assert.equal(link.removed, true)
})

test("lets Turbo draw the answer of a DELETE that succeeded, and every answer of another form", () => {
  const { send, link } = fixture()

  assert.equal(send("turbo:before-fetch-response", ADDRESS, answer(200)).prevented, false)
  assert.equal(send("turbo:before-fetch-response", "https://example.com/org/1/conversations/2/posts", answer(404)).prevented, false)
  assert.equal(link.removed, false)
})
