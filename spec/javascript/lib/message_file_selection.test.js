import { test } from "node:test"
import assert from "node:assert/strict"
import {
  addFiles, removeAt, totalBytes, pastedFiles, focusAfterRemoval, fillName, limitsOf, silentTooLarge
} from "message_file_selection"

// The files chosen for a message of a conversation (message_files_controller): a
// selection grows in the order the files came, an addition that breaks a limit adds
// nothing of what it brought and names the file that broke it, and a removal keeps the
// order of the others. The numbers here are made up: the real ones come from the server.

const limits = { maxFiles: 3, maxFileBytes: 100, maxTotalBytes: 250 }
const file = (name, size = 10) => ({ name, size })

test("an addition grows the selection in the order the files came", () => {
  const first = addFiles([], [file("a.txt"), file("b.txt")], limits)
  assert.equal(first.refusal, null)
  const second = addFiles(first.files, [file("c.txt")], limits)
  assert.deepEqual(second.files.map((each) => each.name), ["a.txt", "b.txt", "c.txt"])
})

test("two files of the same name are two files, each removable on its own", () => {
  const one = file("bericht.pdf", 10)
  const other = file("bericht.pdf", 20)
  const { files } = addFiles([one], [other], limits)
  assert.equal(files.length, 2)
  assert.deepEqual(removeAt(files, 0), [other])
  assert.deepEqual(removeAt(files, 1), [one])
})

test("an addition beyond the number adds nothing and names the first file over it", () => {
  const chosen = [file("a"), file("b")]
  const result = addFiles(chosen, [file("c"), file("d")], limits)
  assert.deepEqual(result.files, chosen)
  assert.deepEqual(result.refusal, { kind: "too_many", name: "d" })
  // Full already: the first file of the addition is the one over it.
  assert.deepEqual(addFiles([file("a"), file("b"), file("c")], [file("x")], limits).refusal, { kind: "too_many", name: "x" })
  // Exactly the number is allowed.
  assert.equal(addFiles(chosen, [file("c")], limits).refusal, null)
})

test("a file over the size of one adds nothing of its addition, at the limit it is allowed", () => {
  const chosen = [file("a")]
  const result = addFiles(chosen, [file("klein", 5), file("gross", 101)], limits)
  assert.deepEqual(result.files, chosen)
  assert.deepEqual(result.refusal, { kind: "too_large", name: "gross" })
  assert.equal(addFiles([], [file("genau", 100)], limits).refusal, null)
})

test("files over the size of all together add nothing and name the file that crossed it", () => {
  const chosen = [file("a", 100), file("b", 100)]
  const result = addFiles(chosen, [file("c", 51)], limits)
  assert.deepEqual(result.files, chosen)
  assert.deepEqual(result.refusal, { kind: "too_large_together", name: "c" })
  assert.equal(addFiles(chosen, [file("c", 50)], limits).refusal, null)
})

test("an empty addition (a dialog closed without a choice) changes nothing", () => {
  const chosen = [file("a")]
  const result = addFiles(chosen, [], limits)
  assert.deepEqual(result, { files: chosen, refusal: null })
})

test("adds up the bytes, removes by position", () => {
  assert.equal(totalBytes([file("a", 3), file("b", 4)]), 7)
  assert.equal(totalBytes([]), 0)
  assert.deepEqual(removeAt([file("a"), file("b"), file("c")], 1).map((each) => each.name), ["a", "c"])
})

test("a paste brings files only when it carries no text", () => {
  const picture = file("bildschirmfoto.png")
  assert.deepEqual(pastedFiles({ types: ["Files"], files: [picture] }), [picture])
  assert.deepEqual(pastedFiles({ types: ["text/plain", "text/html", "Files"], files: [picture] }), [])
  assert.deepEqual(pastedFiles({ types: ["text/plain"], files: [] }), [])
  assert.deepEqual(pastedFiles(null), [])
})

test("after a removal the focus goes to the next item, else the one before, else none", () => {
  assert.equal(focusAfterRemoval(0, 3), 0)
  assert.equal(focusAfterRemoval(1, 3), 1)
  assert.equal(focusAfterRemoval(2, 3), 1)
  assert.equal(focusAfterRemoval(0, 1), -1)
})

test("puts the name into a text as it is, every time it stands there", () => {
  assert.equal(fillName("%{name} entfernen", "<b>\"a\"</b>.txt"), "<b>\"a\"</b>.txt entfernen")
  assert.equal(fillName("%{name} / %{name}", "x"), "x / x")
  assert.equal(fillName("", "x"), "")
})

test("reads the limits from the "+" button", () => {
  assert.deepEqual(limitsOf({ maxFiles: "20", maxFileBytes: "7", maxTotalBytes: "9" }),
    { maxFiles: 20, maxFileBytes: 7, maxTotalBytes: 9 })
  assert.deepEqual(limitsOf(undefined), { maxFiles: 0, maxFileBytes: 0, maxTotalBytes: 0 })
})

// A number the page cannot read is no limit of 0 by accident but on purpose: read as NaN,
// every comparison with it is false, and the "+" button would take any number of files of
// any size, which the server then refuses only after the upload.
test("limits it cannot read take no file, rather than every file", () => {
  const limits = limitsOf({ maxFiles: "zwanzig", maxFileBytes: "", maxTotalBytes: "viel" })
  assert.deepEqual(limits, { maxFiles: 0, maxFileBytes: 0, maxTotalBytes: 0 })

  const result = addFiles([], [{ name: "a.txt", size: 1 }], limits)
  assert.deepEqual(result.files, [])
  assert.deepEqual(result.refusal, { kind: "too_many", name: "a.txt" })
})

test("a 413 nobody explained is plain text; a stream or a page speaks for itself", () => {
  assert.equal(silentTooLarge(413, "text/plain"), true)
  assert.equal(silentTooLarge(413, null), true)
  assert.equal(silentTooLarge(413, "text/vnd.turbo-stream.html; charset=utf-8"), false)
  assert.equal(silentTooLarge(413, "text/html; charset=utf-8"), false)
  assert.equal(silentTooLarge(422, "text/plain"), false)
})
