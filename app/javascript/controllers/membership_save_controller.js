import { Controller } from "@hotwired/stimulus"

// Turbo replaces both selects and the status with the server's answer.
// Without JavaScript the forms have explicit submit buttons, so omit the hint.
export default class extends Controller {
  static targets = ["status"]
  static values = { hint: String, saving: String, unconfirmed: String }

  connect() {
    if (this.statusTarget.getAttribute("role") === "alert") return

    if (this.statusTarget.textContent.trim()) {
      this.timer = setTimeout(() => this.showHint(), 3000)
    } else {
      this.showHint()
    }
  }

  disconnect() {
    clearTimeout(this.timer)
  }

  saving() {
    clearTimeout(this.timer)
    this.element.disabled = true
    this.show(this.savingValue, "arrow-repeat inline-block motion-safe:animate-spin")
  }

  finished({ target, detail }) {
    // Successful saves and validation errors both render a fresh lane.
    if (detail.success || detail.fetchResponse?.statusCode === 422) return

    target.reset()
    this.element.disabled = false
    this.show(this.unconfirmedValue, "exclamation-triangle", true)
    if (document.activeElement === document.body) target.querySelector("select").focus()
  }

  showHint() {
    this.show(this.hintValue, "cloud-arrow-up")
  }

  show(message, iconName, failed = false) {
    const icon = document.createElement("i")
    icon.className = "bi bi-" + iconName
    icon.setAttribute("aria-hidden", "true")
    const status = this.statusTarget
    status.setAttribute("role", failed ? "alert" : "status")
    status.classList.toggle("members-danger", failed)
    status.classList.toggle("text-muted", !failed)
    status.replaceChildren(icon, document.createTextNode(message))
  }
}
