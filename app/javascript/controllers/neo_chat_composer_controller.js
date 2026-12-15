import { Controller } from "@hotwired/stimulus"

// Chat composer behavior. Submit on Enter; Shift+Enter inserts a newline
// (standard chat UX). `isComposing` guards IME input (e.g. CJK) where Enter
// confirms a candidate instead of sending. The controller sits on the <form>,
// so this.element is it.
//
// The textarea starts single-line (rows=1) and grows with its content via
// `autogrow` up to MAX_HEIGHT_PX; beyond that it scrolls internally. The
// icon-only send button inside the field is shown only while there is content,
// a text or a file (`syncSend`, again whenever the files change). A fresh composer arrives via turbo_stream replace after each
// sent message, so field height and button visibility reset on their own.
//
// A field with the "+" of a message's files inside it (a `message-files-box`)
// stands in one of two layouts: one line with the "+" beside the text, or several
// lines with the text across the whole width and the "+" in a row below it
// (`syncStacked`). The choice is always measured in the one-line layout, so a
// text that fits there never flips back and forth between the two.
const MAX_HEIGHT_PX = 200
const STACKED = "message-files-box--stacked"

export default class extends Controller {
  static targets = ["field", "send"]

  connect() {
    // Browsers may restore form state (back navigation) — sync to the actual
    // content instead of assuming an empty field.
    this.syncStacked()
    this.syncSend()
  }

  submitOnEnter(event) {
    if (event.key !== "Enter" || event.shiftKey || event.isComposing) return

    event.preventDefault()
    // A held Enter repeats: only the first press sends.
    if (event.repeat) return
    if (this.empty()) return

    this.element.requestSubmit()
  }

  autogrow() {
    const field = this.fieldTarget
    this.syncStacked()
    // Collapse first so scrollHeight reflects the actual content height (it
    // never shrinks below the current CSS height otherwise).
    field.style.height = "auto"
    const borders = field.offsetHeight - field.clientHeight
    const fullHeight = field.scrollHeight + borders
    field.style.height = `${Math.min(fullHeight, MAX_HEIGHT_PX)}px`
    field.style.overflowY = fullHeight > MAX_HEIGHT_PX ? "auto" : "hidden"

    this.syncSend()
  }

  // Several lines in the one-line layout: the "+" moves below the text. Measured
  // with one row and the one-line padding, then the field's own height and rows
  // are put back (autogrow sets the height afterwards). An empty field stays one
  // line, whatever its placeholder needs.
  syncStacked() {
    if (!this.hasFieldTarget) return
    const field = this.fieldTarget
    const box = field.closest(".message-files-box")
    if (!box) return

    box.classList.remove(STACKED)
    if (field.value === "") return

    const { height } = field.style
    const { rows } = field
    field.style.height = "auto"
    field.rows = 1
    const style = getComputedStyle(field)
    const text = field.scrollHeight - parseFloat(style.paddingTop) - parseFloat(style.paddingBottom)
    const stacked = text > parseFloat(style.lineHeight) * 1.5
    field.rows = rows
    field.style.height = height
    box.classList.toggle(STACKED, stacked)
  }

  syncSend() {
    if (!this.hasSendTarget || !this.hasFieldTarget) return

    this.sendTarget.classList.toggle("hidden", this.empty())
  }

  // Empty: no text (whitespace is none) and no file. A field of the form that holds
  // files says how many (data-draft-count, the "+" button of message_files_controller).
  empty() {
    const noText = !this.hasFieldTarget || this.fieldTarget.value.trim() === ""
    return noText && this.fileCount() === 0
  }

  fileCount() {
    return Number(this.element.querySelector("[data-draft-count]")?.dataset.draftCount || 0)
  }
}
