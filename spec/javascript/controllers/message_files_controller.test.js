// What: the tiles of chosen pictures in message_files_controller.js: which file gets a
//   tile, that each tile's address (URL.createObjectURL) is made once and given back
//   once the file leaves the list or the form goes, and that a picture that does not
//   draw becomes the line with its name, whichever tile of it fails first.
// Type: node:test, the real controller in a vm with a fake document and a fake URL; the
//   page: spec/system/conversation_message_files_spec.rb.
// Why: an address that is never given back keeps the file's bytes in the tab's memory
//   for as long as the page lives. A decode error arrives late: after the file was taken
//   out it put the file back into the map, and once a fix let only the first error act,
//   a tile drawn again in the meantime stayed a broken picture with no name.
import { test } from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { runInNewContext } from "node:vm"
import * as rules from "../../../app/javascript/lib/message_file_selection.js"

const source = readFileSync(new URL("../../../app/javascript/controllers/message_files_controller.js", import.meta.url), "utf8")
  .replace(/^import [\s\S]*?from "message_file_selection"\n/m, "")
  .replace(/^import .*\n/gm, "")
  .replace("export default class", "class MessageFilesController")

class FakeElement {
  constructor(tagName) {
    this.tagName = tagName.toUpperCase()
    this.className = ""
    this.dataset = {}
    this.attributes = {}
    this.children = []
    this.listeners = {}
    this.parent = null
    this.isConnected = false
    this.classList = { add: (name) => { this.className = `${this.className} ${name}`.trim() } }
  }

  append(...nodes) {
    for (const node of nodes) {
      node.parent = this
      this.children.push(node)
    }
  }

  setAttribute(name, value) { this.attributes[name] = String(value) }

  addEventListener(name, listener) { (this.listeners[name] ||= []).push(listener) }

  fire(name) {
    const listeners = this.listeners[name] || []
    this.listeners[name] = []
    listeners.forEach((listener) => listener({ type: name }))
  }

  find(tagName) {
    for (const child of this.children) {
      if (child.tagName === tagName.toUpperCase()) return child
      const found = child.find(tagName)
      if (found) return found
    }
    return null
  }

  replaceWith(node) {
    const siblings = this.parent.children
    siblings[siblings.indexOf(this)] = node
    node.parent = this.parent
    node.isConnected = true
    this.isConnected = false
    this.parent = null
  }
}

class FakeList extends FakeElement {
  constructor() {
    super("ul")
    this.isConnected = true
  }

  replaceChildren(...nodes) {
    for (const child of this.children) {
      child.isConnected = false
      child.parent = null
    }
    this.children = []
    this.append(...nodes)
    for (const node of nodes) node.isConnected = true
  }

  querySelectorAll() { return [] }
}

function fixture() {
  const made = []
  const revoked = []
  const FakeURL = {
    createObjectURL: (file) => {
      const address = `blob:https://example.com/${made.length + 1}`
      made.push({ file, address })
      return address
    },
    revokeObjectURL: (address) => { revoked.push(address) }
  }
  const document = {
    createElement: (tagName) => new FakeElement(tagName),
    addEventListener: () => {},
    removeEventListener: () => {}
  }
  const window = { addEventListener: () => {}, removeEventListener: () => {} }
  const Controller = runInNewContext(`${source}\nMessageFilesController`, {
    Controller: class {}, ...rules, document, window, URL: FakeURL, Map, Set, Array, Number, String
  })

  const controller = new Controller()
  controller.initialize()
  const holder = {
    messageFiles: [],
    dataset: { maxFiles: "20", maxFileBytes: "1000", maxTotalBytes: "5000", textRemove: "%{name} entfernen" }
  }
  const list = new FakeList()
  Object.assign(controller, {
    canWrite: true,
    hasHolderTarget: true,
    holderTarget: holder,
    hasListTarget: true,
    listTarget: list,
    hasInputTarget: false,
    hasBodyTarget: false,
    hasStatusTarget: false,
    hasReselectTarget: false,
    dispatch: () => {}
  })
  controller.connect()

  const tileOf = (file) => list.children.find((item) => item.title === file.name || item.find("span")?.textContent === file.name)
  const imageOf = (file) => tileOf(file)?.find("img") || null
  return { Controller, controller, holder, list, made, revoked, tileOf, imageOf }
}

// The form as a browser without a DataTransfer has it: the input is the field the picker
// fills, and no file can be taken out.
function readOnlyFixture(files) {
  const setup = fixture()
  Object.assign(setup.controller, {
    canWrite: false,
    hasInputTarget: true,
    inputTarget: { files, value: "", matches: () => false, focus: () => {} }
  })
  setup.controller.render()
  return setup
}

const picture = (name = "foto.png", type = "image/png") => ({ name, type, size: 10 })
const textFile = (name = "notiz.txt") => ({ name, type: "text/plain", size: 10 })

test("draws a picture of a listed type as a tile with its address, anything else as a line", () => {
  const { controller, list, made, imageOf } = fixture()
  const png = picture()
  const svg = picture("logo.svg", "image/svg+xml")
  const text = textFile()

  controller.add([png, svg, text])

  assert.equal(list.children.length, 3)
  assert.equal(made.length, 1)
  assert.equal(made[0].file, png)
  assert.equal(imageOf(png).src, made[0].address)
  assert.equal(imageOf(svg), null)
  assert.equal(imageOf(text), null)
})

test("makes one address per picture, however often the list is drawn", () => {
  const { controller, made, imageOf } = fixture()
  const png = picture()

  controller.add([png])
  controller.add([textFile()])
  controller.render()

  assert.equal(made.length, 1)
  assert.equal(imageOf(png).src, made[0].address)
})

test("gives the address back when the picture is taken out, and keeps the others", () => {
  const { controller, made, revoked, imageOf } = fixture()
  const first = picture("eins.png")
  const second = picture("zwei.jpg", "image/jpeg")
  controller.add([first, second])

  controller.remove({ params: { index: 0 } })

  assert.deepEqual(revoked, [made[0].address])
  assert.equal(imageOf(second).src, made[1].address)
  assert.equal(controller.previews.has(first), false)
})

test("gives every address back when the form goes", () => {
  const { controller, made, revoked } = fixture()
  controller.add([picture("eins.png"), picture("zwei.gif", "image/gif")])

  controller.disconnect()

  assert.deepEqual(revoked.sort(), made.map(({ address }) => address).sort())
  assert.equal(controller.previews.size, 0)
})

test("turns a picture that does not draw into the line with its name, and makes it no new address", () => {
  const { controller, made, revoked, tileOf, imageOf } = fixture()
  const broken = picture("kaputt.png")
  controller.add([broken])
  const address = made[0].address

  imageOf(broken).fire("error")

  assert.equal(imageOf(broken), null)
  assert.equal(tileOf(broken).find("span").textContent, "kaputt.png")
  assert.deepEqual(revoked, [address])

  controller.add([textFile()])
  assert.equal(made.length, 1)
  assert.equal(imageOf(broken), null)
})

test("a decode error after the picture was taken out puts nothing back and gives nothing back twice", () => {
  const { controller, made, revoked, list } = fixture()
  const broken = picture("kaputt.png")
  controller.add([broken])
  const image = list.children[0].find("img")

  controller.remove({ params: { index: 0 } })
  image.fire("error")

  assert.equal(controller.previews.has(broken), false)
  assert.deepEqual(revoked, [made[0].address])
  assert.equal(list.children.length, 0)
})

test("a picture that does not draw becomes a line even when its old tile fails first", () => {
  const { controller, made, revoked, list, tileOf, imageOf } = fixture()
  const broken = picture("kaputt.png")
  controller.add([broken])
  const oldImage = imageOf(broken)
  // Another file comes before the decode failed: the list is drawn again, and the picture
  // gets a new tile with the same address.
  controller.add([textFile()])
  const newImage = imageOf(broken)
  assert.notEqual(newImage, oldImage)

  oldImage.fire("error")
  newImage.fire("error")

  assert.equal(imageOf(broken), null)
  assert.equal(tileOf(broken).find("span").textContent, "kaputt.png")
  assert.equal(list.children.length, 2)
  assert.deepEqual(revoked, [made[0].address])
})

test("a late error of a tile whose address was renewed leaves the new tile alone", () => {
  const { controller, made, revoked, imageOf } = fixture()
  const png = picture()
  controller.add([png])
  const oldImage = imageOf(png)

  // The form goes and comes back with the same files (a refused reply drawn again).
  controller.disconnect()
  controller.connect()
  controller.render()
  const fresh = made[1].address
  assert.equal(imageOf(png).src, fresh)

  oldImage.fire("error")

  assert.equal(controller.previews.get(png), fresh)
  assert.equal(imageOf(png).src, fresh)
  assert.deepEqual(revoked, [made[0].address])
})

// Written out, not read from the constant: a type dropped from PREVIEW_TYPES would drop
// out of a test that iterates over it, and a type added there is a decision of its own.
const DRAWN_TYPES = ["image/png", "image/jpeg", "image/gif", "image/webp", "image/avif", "image/bmp"]

test("draws every picture type a browser draws as a tile, and names no other", () => {
  const { Controller, controller, made, imageOf } = fixture()
  const pictures = DRAWN_TYPES.map((type, index) => picture(`bild-${index}`, type))

  controller.add(pictures)

  assert.equal(made.length, DRAWN_TYPES.length)
  pictures.forEach((file, index) => assert.equal(imageOf(file)?.src, made[index].address, file.type))
  assert.deepEqual([...Controller.PREVIEW_TYPES].sort(), [...DRAWN_TYPES].sort())
})

test("draws pictures of other types, and files without a type, as lines", () => {
  const { controller, made, imageOf } = fixture()
  const others = ["image/svg+xml", "image/heic", "image/tiff", "IMAGE/PNG", "", "application/pdf"]
    .map((type, index) => picture(`datei-${index}`, type))

  controller.add(others)

  assert.equal(made.length, 0)
  others.forEach((file) => assert.equal(imageOf(file), null, JSON.stringify(file.type)))
})

test("tells two pictures of one name apart: two addresses, and taking one out gives back its own", () => {
  const { controller, made, revoked, list } = fixture()
  const first = picture("foto.png")
  const second = picture("foto.png")

  controller.add([first, second])
  assert.equal(made.length, 2)
  assert.deepEqual(list.children.map((item) => item.find("img").src), made.map(({ address }) => address))

  controller.remove({ params: { index: 1 } })
  assert.deepEqual(revoked, [made[1].address])
  assert.equal(list.children[0].find("img").src, made[0].address)
})

test("names the picture of a tile for a screen reader, in its tooltip and on its cross", () => {
  const { controller, list } = fixture()
  controller.add([picture("urlaub.webp", "image/webp")])

  const tile = list.children[0]
  assert.equal(tile.title, "urlaub.webp")
  assert.equal(tile.find("img").alt, "")
  assert.equal(tile.find("span").textContent, "urlaub.webp")
  assert.match(tile.find("span").className, /\bsr-only\b/)
  const cross = tile.find("button")
  assert.equal(cross.attributes["aria-label"], "urlaub.webp entfernen")
  assert.equal(cross.dataset.action, "message-files#remove")
  assert.equal(cross.dataset.messageFilesIndexParam, "0")
})

test("draws tiles and lines without a cross where the input cannot be written", () => {
  const png = picture()
  const text = textFile()
  const { list, imageOf } = readOnlyFixture([png, text])

  assert.equal(list.children.length, 2)
  assert.ok(imageOf(png))
  assert.equal(list.children.some((item) => item.find("button")), false)
})

test("an error of a tile after the form went draws no line in its place", () => {
  const { controller, list, imageOf } = fixture()
  const png = picture()
  controller.add([png])
  const tile = list.children[0]
  const image = imageOf(png)

  // The form is gone and the tile still stands until the page draws something else: the
  // address was given back, which is what makes the image fail.
  controller.disconnect()
  image.fire("error")

  assert.equal(list.children[0], tile)
  assert.equal(controller.previews.has(png), false)
})
