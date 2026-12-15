import { Controller } from "@hotwired/stimulus"

// Turbo keeps this module alive across a visit, including billing redirects.
// The previous page can supply the fragment and ticket number that a Referer omits.
let pending
// A reload can have no Referer, just like typing an account URL. This only
// describes the first document load, never subsequent Turbo visits.
let restoring = ["reload", "back_forward"].includes(performance.getEntriesByType("navigation")[0]?.type)

export default class extends Controller {
  static targets = ["layer", "link"]

  connect() {
    if (document.documentElement.hasAttribute("data-turbo-preview")) return

    const origin = pending
    const restored = restoring
    restoring = false
    pending = null
    if (!this.hasLinkTarget) return // Still on a work page, with the layer.

    const { accountReturn: key, accountReturnUser: user, accountReturnEntry: entry } = this.linkTarget.dataset
    const storageKey = `account-return:${user}`
    const destination = origin?.user === user ? origin : (restored || !entry) && this.restore(storageKey)
    const fallback = { path: this.linkTarget.getAttribute("href"), key }
    const current = destination && this.show(destination) ? destination : fallback

    try {
      sessionStorage.setItem(storageKey, JSON.stringify(current))
    } catch {
      // The server-rendered link also works with browser storage disabled.
    }
  }

  remember({ detail: { url } }) {
    pending = null
    const links = this.layerTarget.querySelectorAll("[data-account-nav-list] a")
    if (!Array.from(links).some(link => link.href === url)) return

    const { pathname, search, hash } = window.location
    const { accountReturnSource: key, accountReturnUser: user } = this.layerTarget.dataset
    pending = { user, path: pathname + search + hash, key }
    if (key !== "tickets" && key !== "ticket") return

    const id = new URLSearchParams(search).get("ticket_id")
    if (!id && key !== "ticket") return

    pending.key = "ticket"
    const ticket = id ? document.getElementById(`ticket-content-${id}`) : document.querySelector("#ticket_display_frame .ticket-content")
    pending.number = ticket?.dataset.ticketNumber
  }

  restore(storageKey) {
    try {
      return JSON.parse(sessionStorage.getItem(storageKey))
    } catch {
      return null
    }
  }

  show({ path, key, number }) {
    if (typeof path !== "string" || !path.startsWith("/") || path.startsWith("//") || /[\\\x00-\x1f]/.test(path)) return

    const labels = JSON.parse(this.linkTarget.dataset.accountReturnLabels)
    if (typeof labels[key] !== "string") return

    const numbered = key === "ticket" && /^\d+$/.test(number)
    const label = numbered ? labels.numbered_ticket.replace("%{number}", number) : labels[key]
    for (const link of this.linkTargets) {
      link.setAttribute("href", path)
      link.dataset.accountReturn = key
      link.title = label
      link.querySelector("span").textContent = label
    }
    return true
  }
}
