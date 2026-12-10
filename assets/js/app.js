// Include phoenix_html to handle method=PUT/DELETE in forms and buttons.
import "phoenix_html"
// Establish Phoenix Socket and LiveView configuration.
import {Socket} from "phoenix"
import {LiveSocket} from "phoenix_live_view"
import {hooks as colocatedHooks} from "phoenix-colocated/stop"
import topbar from "../vendor/topbar"

const csrfToken = document.querySelector("meta[name='csrf-token']").getAttribute("content")

// Safe localStorage wrappers (in-memory fallback for strict webviews / private mode)
const memoryStore = new Map()

function storageGet(key) {
  try {
    return window.localStorage.getItem(key)
  } catch (_err) {
    return memoryStore.get(key) ?? null
  }
}

function storageSet(key, val) {
  memoryStore.set(key, val)
  try {
    window.localStorage.setItem(key, val)
  } catch (_err) {
    // ignore quota / security errors
  }
}

function storageRemove(key) {
  memoryStore.delete(key)
  try {
    window.localStorage.removeItem(key)
  } catch (_err) {
    // ignore
  }
}

function getPlayerId() {
  let id = storageGet("stop:player_id")
  if (!id) {
    id = Math.random().toString(36).slice(2) + Date.now().toString(36)
    storageSet("stop:player_id", id)
  }
  return id
}

function getAvatar() {
  let a = storageGet("stop:avatar")
  if (!a) {
    const list = ["🦊","🐼","🦁","🐸","🐵","🦄","🐝","🦋","🐙","🦖","🍕","⚽️","🎸","🚀","🌵","🔥","💧","⭐️"]
    a = list[Math.floor(Math.random() * list.length)]
    storageSet("stop:avatar", a)
  }
  return a
}

function copyText(text) {
  if (navigator.clipboard && window.isSecureContext) {
    return navigator.clipboard.writeText(text)
  }
  return new Promise((resolve, reject) => {
    const ta = document.createElement("textarea")
    ta.value = text
    ta.style.position = "fixed"
    ta.style.opacity = "0"
    document.body.appendChild(ta)
    ta.focus()
    ta.select()
    try {
      document.execCommand("copy")
      resolve()
    } catch (err) {
      reject(err)
    } finally {
      document.body.removeChild(ta)
    }
  })
}

const Hooks = {
  LocalPlayer: {
    mounted() {
      if (this.el.id === "home-root") {
        const input = this.el.querySelector("input[name=nickname]")
        if (input) {
          const saved = storageGet("stop:nickname")
          if (saved && !input.value) {
            input.value = saved
            this.pushEvent("update_nick", {nickname: saved})
          }
          input.addEventListener("input", e => {
            storageSet("stop:nickname", e.target.value)
          })
        }
      }

      // Pressing Enter inside an answer input jumps to the next category field
      this._onKeyDown = (e) => {
        if (e.key !== "Enter") return
        const target = e.target
        if (!target || target.tagName !== "INPUT" || !target.dataset.cat) return
        e.preventDefault()
        const form = target.closest("form")
        if (!form) return
        const inputs = Array.from(form.querySelectorAll("input[data-cat]:not(:disabled)"))
        const idx = inputs.indexOf(target)
        if (idx >= 0 && idx < inputs.length - 1) {
          inputs[idx + 1].focus()
        } else {
          target.blur()
        }
      }
      this.el.addEventListener("keydown", this._onKeyDown)

      this.handleEvent("persist_player", (payload) => {
        if (typeof payload.player_id === "string" && payload.player_id) {
          storageSet("stop:player_id", payload.player_id)
        }
        if (typeof payload.nickname === "string") {
          storageSet("stop:nickname", payload.nickname)
        }
        if (typeof payload.avatar === "string" && payload.avatar) {
          storageSet("stop:avatar", payload.avatar)
        }
        if (payload.locale === "es" || payload.locale === "en") {
          storageSet("stop:locale", payload.locale)
          document.documentElement.setAttribute("lang", payload.locale)
        }
        if (payload.last_room === "" || payload.last_room === null) {
          storageRemove("stop:last_room")
        } else if (typeof payload.last_room === "string") {
          storageSet("stop:last_room", payload.last_room)
        }
      })
    },
    destroyed() {
      if (this._onKeyDown) {
        this.el.removeEventListener("keydown", this._onKeyDown)
      }
    }
  },

  CopyButton: {
    mounted() {
      this._timer = null
      this.el.addEventListener("click", () => {
        const text = this.el.dataset.copyText || ""
        const copiedLabel = this.el.dataset.copiedLabel || "Copied!"
        if (!text) return

        copyText(text).then(() => {
          const span = this.el.querySelector("span")
          if (!span) return
          if (!this._originalText) {
            this._originalText = span.textContent
          }
          span.textContent = copiedLabel
          clearTimeout(this._timer)
          this._timer = setTimeout(() => {
            span.textContent = this._originalText
          }, 1800)
        }).catch(() => {})
      })
    },
    destroyed() {
      clearTimeout(this._timer)
    }
  }
}

const liveSocket = new LiveSocket("/live", Socket, {
  longPollFallbackMs: 2500,
  params: () => ({
    _csrf_token: csrfToken,
    player_id: getPlayerId(),
    avatar: getAvatar(),
    nickname: storageGet("stop:nickname") || "",
    locale: storageGet("stop:locale") || "es",
    last_room: storageGet("stop:last_room") || ""
  }),
  hooks: {...colocatedHooks, ...Hooks},
})

// Show progress bar on live navigation and form submits
topbar.config({barColors: {0: "#2b59ff"}, shadowColor: "rgba(0, 0, 0, .2)"})
window.addEventListener("phx:page-loading-start", _info => topbar.show(300))
window.addEventListener("phx:page-loading-stop", _info => topbar.hide())

// connect if there are any LiveViews on the page
liveSocket.connect()

window.liveSocket = liveSocket

if (process.env.NODE_ENV === "development") {
  window.addEventListener("phx:live_reload:attached", ({detail: reloader}) => {
    reloader.enableServerLogs()

    let keyDown
    window.addEventListener("keydown", e => keyDown = e.key)
    window.addEventListener("keyup", _e => keyDown = null)
    window.addEventListener("click", e => {
      if(keyDown === "c"){
        e.preventDefault()
        e.stopImmediatePropagation()
        reloader.openEditorAtCaller(e.target)
      } else if(keyDown === "d"){
        e.preventDefault()
        e.stopImmediatePropagation()
        reloader.openEditorAtDef(e.target)
      }
    }, true)

    window.liveReloader = reloader
  })
}
