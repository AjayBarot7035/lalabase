// The files chosen for a message of a conversation (message_files_controller.js): what
// a pick, a drop or a paste adds, what a click takes out, and what the field of the form
// can hold. Pure, so node:test can say what it does without a browser.
//
// A selection grows: every pick, drop and paste adds to it, in the order the files came.
// Two files of the same name are two files. An addition that would break a limit (how
// many, how large one, how large together; the numbers come from the server, from
// Lalabase::UploadLimits) adds nothing of what it brought, and says which file broke it:
// what was chosen before stays as it was, and no file goes missing without a word.

// => { files, refusal } where refusal is null or { kind, name }: kind one of "too_many",
// "too_large", "too_large_together", name the first file of the addition that broke it.
export function addFiles(current, incoming, limits) {
  const files = Array.from(current || [])
  const added = Array.from(incoming || [])
  if (added.length === 0) return { files, refusal: null }

  if (files.length + added.length > limits.maxFiles) {
    return { files, refusal: { kind: "too_many", name: added[Math.max(0, limits.maxFiles - files.length)].name } }
  }
  const tooLarge = added.find((file) => file.size > limits.maxFileBytes)
  if (tooLarge) return { files, refusal: { kind: "too_large", name: tooLarge.name } }

  let total = totalBytes(files)
  for (const file of added) {
    total += file.size
    if (total > limits.maxTotalBytes) return { files, refusal: { kind: "too_large_together", name: file.name } }
  }
  return { files: files.concat(added), refusal: null }
}

// The selection without the file at index; the others keep their order.
export function removeAt(files, index) {
  return Array.from(files || []).filter((_file, position) => position !== index)
}

export function totalBytes(files) {
  return Array.from(files || []).reduce((sum, file) => sum + (Number(file.size) || 0), 0)
}

// The files a paste brings, or none: a picture from the clipboard (a screenshot) is a
// file, but a copy that also carries text (an office program puts a picture of the
// selection beside it) pastes its text as before.
export function pastedFiles(clipboardData) {
  if (!clipboardData) return []
  const types = Array.from(clipboardData.types || [])
  if (types.includes("text/plain")) return []
  return Array.from(clipboardData.files || [])
}

// The index of the item that takes the focus after the item at index was removed from a
// list that had `length` items: the next one, else the one before, else none (-1).
export function focusAfterRemoval(index, length) {
  if (length <= 1) return -1
  return index < length - 1 ? index : index - 1
}

// A text of the server with the file's name in it. The name is the sender's: it is put
// into the page as text, never as markup.
export function fillName(template, name) {
  return String(template || "").split("%{name}").join(String(name ?? ""))
}

// The limits the "+" button names (data-max-files, data-max-file-bytes,
// data-max-total-bytes).
export function limitsOf(dataset) {
  return {
    maxFiles: Number(dataset?.maxFiles) || 0,
    maxFileBytes: Number(dataset?.maxFileBytes) || 0,
    maxTotalBytes: Number(dataset?.maxTotalBytes) || 0
  }
}

// Whether an answer of a refused form that was not drawn by the application says so to
// nobody: a 413 that is no Turbo Stream and no page (the plain text of a limit in front
// of the application). A stream (the flash of the body limit) or a page speaks itself.
export function silentTooLarge(statusCode, contentType) {
  if (Number(statusCode) !== 413) return false
  const type = String(contentType || "")
  return !type.includes("text/vnd.turbo-stream.html") && !type.includes("text/html")
}
