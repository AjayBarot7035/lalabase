import { test } from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { runInNewContext } from "node:vm"

// The chips of a multi-value change in the ticket bulk panel (renderMulti). A chip is a
// button that drops its value, and its tooltip names the value it drops: a row of
// "Wert entfernen" over several chips said which button removes which value nowhere.
const source = readFileSync(new URL("../../../app/javascript/controllers/ticket_bulk_panel_controller.js", import.meta.url), "utf8")
  .replace(/^import .*\n/gm, "")
  .replace("export default class", "class TicketBulkPanelController")

function element() {
  return { dataset: {}, className: "", title: "", textContent: "" }
}

function renderChips({ add, remove, labels, removeLabel }) {
  const Controller = runInNewContext(`${source}\nTicketBulkPanelController`, {
    Controller: class {},
    document: { createElement: element }
  })
  const chips = {
    children: [],
    replaceChildren() { this.children = [] },
    appendChild(child) { this.children.push(child) }
  }
  const row = {
    dataset: { field: "tags" },
    querySelector: (selector) => (selector === "[data-chips]" ? chips : null),
    querySelectorAll: () => []
  }
  const panel = Object.create(Controller.prototype)
  panel.draft = { get: () => ({ kind: "multi", add, remove }) }
  panel.optionLabels = () => new Map(Object.entries(labels))
  panel.templateFor = () => ({ dataset: { removeLabel } })
  panel.renderMulti(row)
  return chips.children
}

test("each chip names the value it removes, in its tooltip and its text", () => {
  const chips = renderChips({
    add: ["b1"], remove: ["d2"], labels: { b1: "Backend", d2: "Doku" }, removeLabel: "Wert entfernen"
  })

  assert.deepEqual(chips.map((chip) => chip.title), ["Backend – Wert entfernen", "Doku – Wert entfernen"])
  assert.deepEqual(chips.map((chip) => chip.textContent), ["+ Backend", "− Doku"])
  assert.deepEqual(chips.map((chip) => chip.className), ["tbp-chip tbp-chip--add", "tbp-chip tbp-chip--remove"])
  assert.deepEqual(chips.map((chip) => chip.dataset.value), ["b1", "d2"])
})

test("a value without a label is named by the value itself", () => {
  const [chip] = renderChips({ add: ["neu"], remove: [], labels: {}, removeLabel: "Remove value" })

  assert.equal(chip.title, "neu – Remove value")
  assert.equal(chip.textContent, "+ neu")
})
