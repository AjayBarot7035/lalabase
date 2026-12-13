import { Controller } from "@hotwired/stimulus"

// The link that takes one's own file of a message back
// (AttachmentsHelper#conversation_file_withdraw_link). Turbo turns the link
// into a hidden form of its own after the question, so the link itself is no
// submitter Turbo could disable: a second click while the first request is
// on its way would ask again and send a second DELETE, which answers the 404
// of a file that is gone, and Turbo would draw that page in place of the
// conversation.
//
// So the link watches the submissions of the document: once a form with its
// address starts, the link is busy and swallows every click until that
// submission ends without success. On success the answer replaces the files of
// the message, and the link with them. The question comes before the start, so
// a "no" leaves the link as it was.
export default class extends Controller {
  connect() {
    this.started = this.started.bind(this)
    this.ended = this.ended.bind(this)
    document.addEventListener("turbo:submit-start", this.started)
    document.addEventListener("turbo:submit-end", this.ended)
  }

  disconnect() {
    document.removeEventListener("turbo:submit-start", this.started)
    document.removeEventListener("turbo:submit-end", this.ended)
  }

  click(event) {
    if (!this.busy) return

    event.preventDefault()
    event.stopImmediatePropagation()
  }

  started(event) {
    if (!this.mine(event)) return

    this.busy = true
    this.element.setAttribute("aria-disabled", "true")
  }

  ended(event) {
    if (!this.mine(event) || event.detail?.success) return

    this.busy = false
    this.element.removeAttribute("aria-disabled")
  }

  // Turbo moves the query of the link into fields of the form and keeps the
  // rest of the address as its action.
  mine(event) {
    const form = event.target
    if (!(form instanceof HTMLFormElement)) return false

    const address = new URL(this.element.href)
    address.search = ""
    return form.action === address.href
  }
}
