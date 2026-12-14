import { Controller } from "@hotwired/stimulus"
import {
  addFiles, removeAt, pastedFiles, focusAfterRemoval, fillName, limitsOf, silentTooLarge
} from "message_file_selection"

// The files of a message of a conversation, on the form that sends it (the reply,
// organisations/conversations/_composer, and the first message, _compose). The "+" button
// (_message_files_button) is a label around the real file input; the list
// (_message_files_list) shows what was chosen.
//
// One selection per form, which grows: the picker (several files at once, again and
// again), files dropped on the form and a picture pasted into one of its fields land in
// the same list, in their order. A button per file takes it out again, before anything
// is sent. The limits are the server's (the texts name them); an addition that breaks
// one adds nothing and says why (lib/message_file_selection.js).
//
// Where the files are kept: on the "+" button itself (holder.messageFiles), not in the
// input. The input is filled as the form is sent, before Turbo reads the form, and
// emptied once the answer came: so a snapshot Turbo takes of the page (a copy of the
// DOM) holds no file, and neither does a draft, a translation (it sends the text alone)
// or another form.
//
// A refused form keeps its files. The answer draws the "+" button again with the key the
// form sent (ConversationMessageFiles), and the page keeps the "+" button it holds: Turbo
// moves an element marked data-turbo-permanent into a page or a frame it draws, and this
// controller puts it back into a Turbo Stream, where Turbo would only copy it
// (streamRender). A message that was sent comes back with another key, and so with an
// empty "+" button.
//
// A picture a browser draws (PREVIEW_TYPES) shows as a small tile of itself, through an
// address of the page's own memory (URL.createObjectURL): nothing is sent for it. The
// address is given back once the file leaves the list or the form goes. A picture that
// does not draw after all falls back to the line with its name.
//
// Without a DataTransfer the input cannot be written: it stays the field the picker
// fills, one choice at a time, and a drop or a paste says that it cannot add.
export default class extends Controller {
  static targets = ["holder", "input", "list", "status", "reselect", "body"]

  initialize() {
    // The address of each picture's tile (null: a picture that did not draw).
    this.previews = new Map()
  }

  connect() {
    this.onStreamRender = this.streamRender.bind(this)
    this.onVisit = this.visitProposed.bind(this)
    document.addEventListener("turbo:before-stream-render", this.onStreamRender)
    window.addEventListener("turbo:before-visit", this.onVisit, true)
  }

  disconnect() {
    this.releasePreviews(new Set())
    document.removeEventListener("turbo:before-stream-render", this.onStreamRender)
    window.removeEventListener("turbo:before-visit", this.onVisit, true)
  }

  holderTargetConnected(holder) {
    if (!Array.isArray(holder.messageFiles)) holder.messageFiles = []
    if (holder.messageFiles.length > 0 && this.hasReselectTarget) this.reselectTarget.hidden = true
    this.render()
  }

  // Asked once per form, of the input the "+" button holds.
  get writable() {
    if (this.canWrite === undefined && this.hasInputTarget) this.canWrite = this.constructor.writable(this.inputTarget)
    return this.canWrite === true
  }

  get files() {
    if (!this.hasHolderTarget) return []
    if (!this.writable && this.hasInputTarget) return Array.from(this.inputTarget.files || [])
    return this.holderTarget.messageFiles || []
  }

  set files(list) {
    if (this.hasHolderTarget) this.holderTarget.messageFiles = list
  }

  // The picker closed. A dialog closed without a choice brings nothing and changes
  // nothing.
  picked() {
    if (!this.writable) return this.render()

    const chosen = Array.from(this.inputTarget.files || [])
    this.inputTarget.value = ""
    if (chosen.length > 0) this.add(chosen)
  }

  dragover(event) {
    if (!this.constructor.carriesFiles(event.dataTransfer)) return
    event.preventDefault()
    event.dataTransfer.dropEffect = this.disabled() ? "none" : "copy"
  }

  // A drop on the form: never the browser's (it would open the file in place of the page).
  drop(event) {
    const dropped = Array.from(event.dataTransfer?.files || [])
    if (dropped.length === 0) return
    event.preventDefault()
    if (this.disabled()) return
    if (!this.writable) return this.say(this.text("emptyFileList"))
    this.add(dropped)
  }

  // A paste into a field of the form that brings files and no text (a screenshot).
  paste(event) {
    const pasted = pastedFiles(event.clipboardData)
    if (pasted.length === 0) return
    event.preventDefault()
    if (this.disabled()) return
    if (!this.writable) return this.say(this.text("emptyFileList"))
    this.add(pasted)
  }

  remove(event) {
    const index = Number(event.params.index)
    const before = this.files.length
    this.files = removeAt(this.files, index)
    this.say("")
    this.render()
    this.changed()
    this.focusAfter(index, before)
  }

  // The form is sent: one request at a time (a second Enter while the first is under
  // way would make Turbo cancel the first, whose message the server may already have
  // written), and the files go into the input before Turbo reads the form.
  submit(event) {
    // Held back (the translate button waits for its answer): nothing leaves, and the
    // input stays empty for a snapshot of the page.
    if (event.defaultPrevented) return
    if (this.sent || this.element.getAttribute("aria-busy") === "true") {
      event.preventDefault()
      event.stopImmediatePropagation()
      return
    }
    this.sent = true
    if (this.writable && this.hasInputTarget) this.constructor.fill(this.inputTarget, this.files)
  }

  // The answer came: the input is emptied again (the files stay chosen until a sent
  // message draws a new "+" button). A 413 nobody explained (the plain text of a limit in
  // front of the application) is said here, so a refusal never looks like nothing.
  // Sent stays set after a success: Turbo marks the form idle when the answer arrives,
  // before it draws it, and a second Enter in that moment would send the same message
  // again. The answer of a sent message draws a new form (a new controller); a refusal
  // opens this one again, and so does a visit of the answer that was called off (below).
  submitted(event) {
    if (this.writable && this.hasInputTarget) this.inputTarget.value = ""
    if (event.detail?.success !== true) this.sent = false
    const response = event.detail?.fetchResponse
    if (event.detail?.success === false && response &&
        silentTooLarge(response.statusCode, response.header?.("Content-Type"))) {
      this.say(this.text("tooLargeRequest"))
    }
  }

  // The answer is visited as a page (a redirect, or an answer the frame of the form does
  // not hold), and a guard of the page called the visit off ("keep the draft"): nothing
  // was drawn, the form stays as it was, and the next Enter sends it again. Whether the
  // visit was called off is read once every listener of the event has run; the listener
  // captures, since the guard that calls a visit off stops the listeners behind it.
  visitProposed(event) {
    if (!this.sent) return
    setTimeout(() => {
      if (event.defaultPrevented && this.element.isConnected) this.sent = false
    }, 0)
  }

  // "In" changed from one organisation to another: the files were chosen for the one
  // before and do not move along unnoticed.
  moved(event) {
    const { from, to } = event.detail || {}
    if (!from || from === to || this.files.length === 0) return
    this.clear()
    this.say(this.text("moved"))
  }

  // The lane drops the draft (lane_draft_guard): the files go with the text.
  discard() {
    this.clear()
    this.say("")
  }

  clear() {
    this.files = []
    if (this.hasInputTarget) this.inputTarget.value = ""
    this.render()
    this.changed()
  }

  add(incoming) {
    const result = addFiles(this.files, incoming, limitsOf(this.holderTarget.dataset))
    if (result.refusal) {
      this.say(fillName(this.text(this.constructor.REFUSALS[result.refusal.kind]), result.refusal.name))
      return
    }
    this.say("")
    this.files = result.files
    this.render()
    this.changed()
  }

  // A stream that draws this form again with the "+" button it holds (the answer to a
  // refused reply, the lane above the organisations): Turbo copies a permanent element
  // into a stream, and a copy has no files. Once the stream is drawn, the copy gives way
  // to the "+" button itself.
  streamRender(event) {
    if (!this.hasHolderTarget) return
    const holder = this.holderTarget
    const content = event.target?.templateElement?.content
    if (!holder.id || !content?.getElementById?.(holder.id)) return

    const render = event.detail.render
    event.detail.render = async (stream) => {
      await render(stream)
      const drawn = document.getElementById(holder.id)
      if (drawn && drawn !== holder) drawn.replaceWith(holder)
    }
  }

  render() {
    if (!this.hasHolderTarget) return
    const files = this.files
    this.holderTarget.dataset.draftCount = String(files.length)
    if (this.hasBodyTarget) this.bodyTarget.required = files.length === 0
    if (!this.hasListTarget) return

    const removable = this.writable
    this.releasePreviews(new Set(files))
    this.listTarget.replaceChildren(...files.map((file, index) => this.item(file, index, removable)))
  }

  item(file, index, removable) {
    const preview = this.previewOf(file)
    return preview ? this.tile(file, index, removable, preview) : this.line(file, index, removable)
  }

  // A picture: the tile of itself, its name for a screen reader and in the tooltip, the
  // cross in its corner.
  tile(file, index, removable, preview) {
    const item = document.createElement("li")
    item.className = "relative h-16 w-16 shrink-0 overflow-hidden rounded-md border border-cream-300 bg-surface-raised"
    item.dataset.messageFile = ""
    item.title = file.name
    const image = document.createElement("img")
    image.className = "h-full w-full object-cover"
    image.alt = ""
    image.decoding = "async"
    image.src = preview
    image.addEventListener("error", () => {
      // The address is given back only while the map still holds it: a file taken out
      // (or a form gone) has given it back already and must not come back into the map.
      if (this.previews.get(file) === preview) {
        URL.revokeObjectURL(preview)
        this.previews.set(file, null)
      }
      // The tile in the list becomes the line, also when an older tile of the same
      // picture failed first; never a tile whose address was made anew.
      if (item.isConnected && this.previews.get(file) === null) item.replaceWith(this.line(file, index, removable))
    }, { once: true })
    const name = document.createElement("span")
    name.className = "sr-only"
    name.textContent = file.name
    item.append(image, name)
    if (removable) {
      item.append(this.removeButton(file, index,
        "absolute right-0.5 top-0.5 inline-flex h-6 w-6 items-center justify-center rounded-full bg-ink/70 text-xs text-white hover:bg-ink focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-white"))
    }
    return item
  }

  line(file, index, removable) {
    const item = document.createElement("li")
    item.className = "inline-flex min-w-0 max-w-full items-center gap-1.5 rounded-md border border-cream-300 bg-surface-raised py-0.5 pl-2 text-xs text-body"
    item.dataset.messageFile = ""
    const icon = document.createElement("i")
    icon.className = "bi bi-file-earmark shrink-0 text-muted"
    icon.setAttribute("aria-hidden", "true")
    const name = document.createElement("span")
    name.className = "min-w-0 max-w-[16rem] truncate"
    name.textContent = file.name
    name.title = file.name
    item.append(icon, name)
    if (removable) {
      item.append(this.removeButton(file, index,
        "inline-flex h-8 w-8 shrink-0 items-center justify-center rounded-md text-muted hover:bg-cream-100 hover:text-heading focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ink"))
    } else {
      item.classList.add("pr-2")
    }
    return item
  }

  removeButton(file, index, className) {
    const button = document.createElement("button")
    button.type = "button"
    button.className = className
    button.setAttribute("aria-label", fillName(this.text("remove"), file.name))
    button.dataset.action = "message-files#remove"
    button.dataset.messageFilesIndexParam = String(index)
    const cross = document.createElement("i")
    cross.className = "bi bi-x-lg"
    cross.setAttribute("aria-hidden", "true")
    button.append(cross)
    return button
  }

  // The address of a picture's tile, made once per file; none for anything else.
  previewOf(file) {
    if (!this.constructor.PREVIEW_TYPES.includes(file.type)) return null
    if (!this.previews.has(file)) this.previews.set(file, URL.createObjectURL(file))
    return this.previews.get(file)
  }

  // Gives back the address of every file that is no longer in the list.
  releasePreviews(kept) {
    for (const [file, address] of this.previews) {
      if (kept.has(file)) continue
      if (address) URL.revokeObjectURL(address)
      this.previews.delete(file)
    }
  }

  focusAfter(index, before) {
    const next = focusAfterRemoval(index, before)
    const buttons = this.hasListTarget ? this.listTarget.querySelectorAll("button") : []
    if (next >= 0 && buttons[next]) buttons[next].focus()
    else if (this.hasInputTarget) this.inputTarget.focus()
  }

  changed() {
    this.dispatch("changed", { detail: { count: this.files.length } })
  }

  say(text) {
    if (this.hasStatusTarget) this.statusTarget.textContent = text
  }

  text(name) {
    if (!this.hasHolderTarget) return ""
    return this.holderTarget.dataset[`text${name.charAt(0).toUpperCase()}${name.slice(1)}`] || ""
  }

  disabled() {
    return !this.hasInputTarget || this.inputTarget.matches(":disabled")
  }

  // Pictures every browser we serve draws; an SVG or a HEIC stays a line with its name.
  static PREVIEW_TYPES = ["image/png", "image/jpeg", "image/gif", "image/webp", "image/avif", "image/bmp"]

  static REFUSALS = { too_many: "tooMany", too_large: "tooLarge", too_large_together: "tooLargeTogether" }

  static carriesFiles(dataTransfer) {
    return Array.from(dataTransfer?.types || []).includes("Files")
  }

  // Whether the input takes a list of files from a script.
  static writable(input) {
    try {
      input.files = new DataTransfer().files
      return true
    } catch {
      return false
    }
  }

  static fill(input, files) {
    const transfer = new DataTransfer()
    for (const file of files) transfer.items.add(file)
    input.files = transfer.files
  }
}
