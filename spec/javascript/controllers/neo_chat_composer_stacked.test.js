// What: the reply field of a conversation puts the "+" of its files beside one
//   line of text and below several (neo_chat_composer_controller.js#syncStacked,
//   the class message-files-box--stacked on the box around the field).
// Type: node:test, the real controller in a vm with a fake field that lays its
//   text out like a browser: one-line layout narrower than the stacked one (the
//   "+" takes room on the left), padding and rows count, an explicit height
//   holds the field open. The page: "moves the "+" below the text" in
//   spec/system/conversation_message_files_spec.rb.
// Why: the choice is measured in the one-line layout with one row and no
//   height of its own. Measured in the stacked layout, a text that fits there
//   but not beside the "+" would flip between the two with every key; measured
//   with the height autogrow gave the field, or the two rows of a refused reply,
//   one line would stack.
import { test } from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { runInNewContext } from "node:vm"

const source = readFileSync(new URL("../../../app/javascript/controllers/neo_chat_composer_controller.js", import.meta.url), "utf8")
  .replace(/^import .*\n/gm, "")
  .replace("export default class", "class ComposerController")

const STACKED = "message-files-box--stacked"
const LINE = 20
const PAD_TOP = 8
// Characters per line: beside the "+" (pl-10) and across the whole width (pl-2.5).
const BESIDE = 40
const ACROSS = 46

function classList() {
  const names = new Set()
  return {
    names,
    add: (name) => names.add(name),
    remove: (name) => names.delete(name),
    contains: (name) => names.has(name),
    toggle: (name, on) => (on ? names.add(name) : names.delete(name))
  }
}

function fixture({ value = "", rows = 1, height = "", stacked = false, box = true, placeholder = "" } = {}) {
  const boxElement = { classList: classList() }
  if (stacked) boxElement.classList.add(STACKED)
  const isStacked = () => boxElement.classList.contains(STACKED)
  const field = {
    value,
    rows,
    placeholder,
    style: { height, overflowY: "" },
    closest: (selector) => (box && selector === ".message-files-box" ? boxElement : null),
    computed: () => ({ paddingTop: `${PAD_TOP}px`, paddingBottom: isStacked() ? "44px" : "8px", lineHeight: `${LINE}px` }),
    // A browser lays the placeholder out while the field is empty.
    lines() {
      const text = this.value === "" ? this.placeholder : this.value
      const perLine = isStacked() ? ACROSS : BESIDE
      return text.split("\n").reduce((sum, line) => sum + Math.max(1, Math.ceil(line.length / perLine)), 0)
    },
    get scrollHeight() {
      const { paddingBottom } = this.computed()
      const content = PAD_TOP + parseFloat(paddingBottom) + Math.max(this.lines(), this.rows) * LINE
      const fixed = this.style.height.endsWith("px") ? parseFloat(this.style.height) : 0
      return Math.max(content, fixed)
    },
    get offsetHeight() { return this.scrollHeight + 2 },
    get clientHeight() { return this.scrollHeight }
  }
  const Controller = runInNewContext(`${source}\nComposerController`, {
    Controller: class {},
    getComputedStyle: (element) => element.computed()
  })
  const controller = new Controller()
  controller.element = { querySelector: () => null }
  controller.hasFieldTarget = true
  controller.fieldTarget = field
  controller.hasSendTarget = false
  return { controller, field, isStacked }
}

test("keeps one line beside the \"+\", also where it was stacked before", () => {
  const { controller, isStacked } = fixture({ value: "Eine Zeile", stacked: true })

  controller.syncStacked()
  assert.equal(isStacked(), false)
})

test("stacks a second line", () => {
  const { controller, isStacked } = fixture({ value: "Eine Zeile\nZweite Zeile" })

  controller.syncStacked()
  assert.equal(isStacked(), true)
})

test("stacks a line one character longer than fits beside the \"+\", and not the one that just fits", () => {
  const fits = fixture({ value: "x".repeat(BESIDE) })
  fits.controller.syncStacked()
  assert.equal(fits.isStacked(), false)

  const over = fixture({ value: "x".repeat(BESIDE + 1) })
  over.controller.syncStacked()
  assert.equal(over.isStacked(), true)
})

test("measures beside the \"+\": a line that fits across the width but not beside it stays stacked", () => {
  const { controller, isStacked } = fixture({ value: "x".repeat(BESIDE + 3) })

  controller.syncStacked()
  assert.equal(isStacked(), true)
  controller.syncStacked()
  assert.equal(isStacked(), true)
})

test("measures one line without the height autogrow gave the field or the two rows of a refused reply", () => {
  const grown = fixture({ value: "Eine Zeile", height: "120px" })
  grown.controller.syncStacked()
  assert.equal(grown.isStacked(), false)

  const refused = fixture({ value: "Eine Zeile", rows: 2 })
  refused.controller.syncStacked()
  assert.equal(refused.isStacked(), false)
})

test("puts the field's own rows and height back after measuring", () => {
  const { controller, field } = fixture({ value: "Eine Zeile\nZweite Zeile", rows: 2, height: "64px" })

  controller.syncStacked()
  assert.equal(field.rows, 2)
  assert.equal(field.style.height, "64px")
})

test("keeps an empty field beside the \"+\", whatever its placeholder needs", () => {
  const { controller, isStacked } = fixture({ value: "", stacked: true, placeholder: "y".repeat(BESIDE * 3) })

  controller.syncStacked()
  assert.equal(isStacked(), false)
})

test("stacks a field drawn with several lines as it connects (a refused reply)", () => {
  const { controller, isStacked } = fixture({ value: "Eine Zeile\nZweite Zeile", rows: 2 })

  controller.connect()
  assert.equal(isStacked(), true)
})

test("stacks while typing, before the field grows", () => {
  const { controller, field, isStacked } = fixture({ value: "Eine Zeile" })

  controller.autogrow()
  assert.equal(isStacked(), false)
  field.value = "Eine Zeile\nZweite Zeile"
  controller.autogrow()
  assert.equal(isStacked(), true)
  assert.equal(field.style.height, `${PAD_TOP + 44 + 2 * LINE + 2}px`)
})

test("leaves a field without the box of the files alone (the assistant's composer)", () => {
  const { controller, field } = fixture({ value: "Eine Zeile\nZweite Zeile", rows: 3, box: false })

  controller.syncStacked()
  assert.equal(field.rows, 3)
  assert.equal(field.style.height, "")
})
