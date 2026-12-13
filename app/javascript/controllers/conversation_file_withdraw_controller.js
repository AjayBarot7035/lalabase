import { Controller } from "@hotwired/stimulus"

// The link that takes one's own file of a message back
// (AttachmentsHelper#conversation_file_withdraw_link). Turbo turns the link
// into a hidden form of its own and asks the question when that form starts.
// Three things Turbo does there are wrong for this link, and this controller
// keeps each away:
//
// * Turbo stops the submission in flight before it asks (Navigator#submitForm,
//   FrameController#formSubmitted). A click here while a reply with files
//   uploads cancelled the reply, also on "no", and the reply could arrive
//   anyway while the form still held it. So the link takes no click while any
//   form of the page is busy (Turbo marks a sending form aria-busy).
// * The link is no submitter Turbo could disable. Once a form with its
//   address starts, the link is busy and swallows every click until that
//   submission ends without success. On success the answer replaces the files
//   of the message, and the link with them. The question comes before the
//   start, so a "no" leaves the link as it was.
// * An answer that refuses (the 404 of a file another tab took back, or of a
//   reader who no longer reads the conversation) would be drawn as a page in
//   place of the conversation, with the draft in the reply field. It is not
//   drawn: the link leaves, the page stays, and its next full draw says what
//   is true.
export default class extends Controller {
  connect() {
    this.started = this.started.bind(this)
    this.ended = this.ended.bind(this)
    this.answered = this.answered.bind(this)
    document.addEventListener("turbo:submit-start", this.started)
    document.addEventListener("turbo:submit-end", this.ended)
    document.addEventListener("turbo:before-fetch-response", this.answered)
  }

  disconnect() {
    document.removeEventListener("turbo:submit-start", this.started)
    document.removeEventListener("turbo:submit-end", this.ended)
    document.removeEventListener("turbo:before-fetch-response", this.answered)
  }

  click(event) {
    if (!this.busy && !document.querySelector('form[aria-busy="true"]')) return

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

  answered(event) {
    if (!this.mine(event) || event.detail?.fetchResponse?.succeeded) return

    event.preventDefault()
    this.element.remove()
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
