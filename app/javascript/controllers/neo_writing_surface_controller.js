import { Controller } from "@hotwired/stimulus"
import { snapshotEntries, VOLATILE_FIELDS } from "form_snapshot"

// The viewport-filling ticket form (doc/inline_bilder_paket_3_plan.md). Rendered into
// turbo-frame#writing_surface by tickets#new / tickets#edit; a successful save clears that frame
// by Turbo Stream, so this controller only has to handle the way OUT without saving:
// Escape and Cancel close an untouched form at once and ask first when the form changed.
// A form drawn again by a failed save counts as changed when the server says it holds
// something that is not stored (unsaved). A click beside the surface never closes it. Focus
// goes to the title.
export default class extends Controller {
  static targets = ["form", "title", "subscribers"]
  static values = { unsavedMessage: String, unsaved: Boolean }

  connect() {
    this.snapshot = this.currentSnapshot()
    if (this.hasTitleTarget && !this.titleTarget.value) this.titleTarget.focus()
  }

  // Rebuild from the complete assignee list so unassigning someone makes them
  // available again without silently opting them back in. The same rule draws the
  // first list in _writing_surface.html.erb.
  updateSubscribers({ currentTarget: assignees }) {
    if (!this.hasSubscribersTarget) return

    const subscribers = this.subscribersTarget
    const selected = new Set(Array.from(subscribers.selectedOptions, option => option.value))
    const options = Array.from(assignees.options)
      .filter(option => !option.selected && option.value !== subscribers.dataset.autoSubscriberId)
      .map(({ value, text }) => ({ value, text, selected: selected.has(value) }))

    if (subscribers.slim) {
      subscribers.slim.setData(options)
    } else {
      subscribers.replaceChildren(...options.map(o => new Option(o.text, o.value, false, o.selected)))
    }
  }

  // Escape owner (lib/escape_owner.js): the lane behind stays open while this is true.
  // The surface stands in the page only while it is open: closing removes it.
  ownsEscape() {
    return true
  }

  escape(event) {
    // Lexxy and the tag picker use Escape themselves; only react when nothing else did.
    if (event.defaultPrevented) return
    this.cancel(event)
  }

  cancel(event) {
    if (event) event.preventDefault()
    if (this.changed() && !window.confirm(this.unsavedMessageValue)) return
    this.close()
  }

  changed() {
    return this.unsavedValue || this.currentSnapshot() !== this.snapshot
  }

  currentSnapshot() {
    if (!this.hasFormTarget) return ""
    return snapshotEntries(new FormData(this.formTarget).entries(), { ignore: VOLATILE_FIELDS })
  }

  close() {
    const frame = this.element.closest("turbo-frame")
    if (frame) {
      frame.innerHTML = ""
    } else {
      this.element.remove()
    }
  }
}
