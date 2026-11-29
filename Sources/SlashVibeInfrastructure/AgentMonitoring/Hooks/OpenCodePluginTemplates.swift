import Foundation

/// SlashVibe's OpenCode plugin file templates (installed to `~/.config/opencode/plugins/slashvibe/`).
///
/// Templates are embedded in code rather than app bundle resources: install, drift comparison and tests all depend only on this type and need no extra
/// build phase. Placeholders are substituted by `HookInstaller` at render time.
///
/// - `server.js` runs inside the OpenCode background service: forwards events through an allowlist, de-duplicates by event id, fills in fields,
///   delivers approval frames through a blocking relay, and after receiving `{"decision":…}` calls `ctx.permission.reply` inside the service process.
/// - `tui.js` runs inside each TUI process: reports "which session is being viewed + terminal location" to the viewer directory, and executes the switch command for jumps.
public enum OpenCodePluginTemplates {
    /// Marker every template file must carry: install overwrites and uninstall deletes only same-name files carrying the marker.
    public static let marker = "slashvibe-opencode-managed"

    /// For relay / socket path placeholders see `HookPluginFileInstaller`; this placeholder is substituted by Composition through
    /// `ProviderSpec.pluginSubstitutions`.
    public static let viewersDirectoryPlaceholder = "__SLASHVIBE_VIEWERS_DIR__"

    public static let files: [HookPluginFile] = [
        HookPluginFile(name: "server.js", template: server),
        HookPluginFile(name: "tui.js", template: tui),
    ]

    static let server = #"""
    // SlashVibe Agent Monitor: OpenCode server plugin. Forwards session events to SlashVibe and
    // relays tool approvals answered on the SlashVibe island. Registers no hooks.
    // Managed by SlashVibe (slashvibe-opencode-managed); turning OpenCode off in SlashVibe removes it.
    import { spawn } from "node:child_process"

    const RELAY_PATH = "__SLASHVIBE_RELAY_PATH__"
    const SOCKET_PATH = "__SLASHVIBE_SOCKET_PATH__"

    // Events SlashVibe consumes. Others only update the per-session state below.
    const FORWARDED = new Set([
      "session.created",
      "session.renamed",
      "session.moved",
      "session.archived",
      "session.unarchived",
      "session.deleted",
      "session.execution.started",
      "session.execution.succeeded",
      "session.execution.failed",
      "session.execution.interrupted",
      "session.tool.called",
      "session.tool.success",
      "session.tool.failed",
      "permission.asked",
      "permission.replied",
      "form.created",
      "form.replied",
      "form.cancelled",
    ])
    const TURN_END = new Set([
      "session.execution.succeeded",
      "session.execution.failed",
      "session.execution.interrupted",
    ])
    const TOOL_EVENTS = new Set(["session.tool.called", "session.tool.success", "session.tool.failed"])
    // A restarted service replays recorded durable events with their original timestamps; those
    // rebuild the state but are not forwarded again.
    const REPLAY_SLACK_MS = 5_000
    const MAX_STRING = 4_000
    const MAX_ARRAY = 200
    const MAX_SEEN = 10_000

    // Plugin instances of one service process share a JS realm, and a subscription without `types`
    // receives every location's events, so all state lives on globalThis and every event is handled
    // once per realm by id.
    const shared = (globalThis.__slashvibeOpenCode ??= {
      bootedAt: Date.now(),
      seen: new Set(),
      seenOrder: [],
      sessions: new Map(),
      tools: new Map(),
      pendingAsks: new Map(),
    })

    function session(id) {
      let state = shared.sessions.get(id)
      if (!state) {
        state = { directory: null, parentID: null, turnKey: null, turnActive: false, prompts: [], promptText: null, lastText: null, recovered: false }
        shared.sessions.set(id, state)
      }
      return state
    }

    function firstSeen(id) {
      if (shared.seen.has(id)) return false
      shared.seen.add(id)
      shared.seenOrder.push(id)
      if (shared.seenOrder.length > MAX_SEEN) shared.seen.delete(shared.seenOrder.shift())
      return true
    }

    function clip(value) {
      if (typeof value === "string") return value.length > MAX_STRING ? value.slice(0, MAX_STRING) : value
      if (typeof value === "bigint") return value.toString()
      if (Array.isArray(value)) return value.slice(0, MAX_ARRAY).map(clip)
      if (value && typeof value === "object") {
        const out = {}
        for (const [key, child] of Object.entries(value)) out[key] = clip(child)
        return out
      }
      return value
    }

    function eventSessionID(event) {
      return event.type === "form.created" ? event.data?.form?.sessionID : event.data?.sessionID
    }

    // Fills directory / parent / turn of a session first seen mid-life (plugin reload).
    async function recover(ctx, id, state) {
      if (state.recovered) return
      state.recovered = true
      try {
        const info = await ctx.session.get({ sessionID: id })
        state.directory ??= info?.location?.directory ?? info?.directory ?? null
        state.parentID ??= info?.parentID ?? null
        const busy = info?.time?.busy
        if (state.turnKey == null && busy != null) state.turnKey = String(busy)
      } catch {}
    }

    function relay(payload, blocking) {
      try {
        const args = ["--source", "opencode", "--socket-path", SOCKET_PATH]
        if (blocking) args.push("--blocking")
        const child = spawn(RELAY_PATH, args, { stdio: ["pipe", blocking ? "pipe" : "ignore", "ignore"] })
        child.on("error", () => {})
        child.stdin.on("error", () => {})
        child.stdin.end(JSON.stringify(payload))
        return child
      } catch {
        return null
      }
    }

    function forwardAsk(ctx, payload, data) {
      const child = relay(payload, true)
      if (!child) return
      shared.pendingAsks.set(data.id, child)
      let output = ""
      child.stdout?.on("data", (chunk) => (output += chunk))
      child.on("close", async () => {
        shared.pendingAsks.delete(data.id)
        let decision
        try {
          decision = JSON.parse(output.trim().split("\n")[0] || "null")?.decision
        } catch {}
        if (decision !== "once" && decision !== "reject") return
        // Answered elsewhere first: OpenCode returns PermissionNotFoundError, and the forwarded
        // permission.replied already closed the island card.
        try {
          await ctx.permission.reply({ sessionID: data.sessionID, requestID: data.id, decision })
        } catch {}
      })
    }

    async function handle(ctx, event) {
      const data = event.data ?? {}
      const sessionID = eventSessionID(event)
      const state = sessionID ? session(sessionID) : null

      switch (event.type) {
        case "session.created":
          state.directory = data.location?.directory ?? null
          state.parentID = data.parentID ?? null
          state.recovered = true
          break
        case "session.moved":
          state.directory = data.location?.directory ?? state.directory
          break
        case "session.inbox.enqueued":
          if (data.item?.type === "user" && (!state.turnActive || data.item?.delivery === "queue")) {
            state.prompts.push(clip(data.item?.payload?.text ?? null))
          }
          return
        case "session.execution.started":
          state.turnKey = String(event.created)
          state.turnActive = true
          state.promptText = state.prompts.shift() ?? null
          state.lastText = null
          break
        case "session.text.ended":
          state.lastText = clip(data.text ?? null)
          return
        case "session.tool.input.started":
          shared.tools.set(data.id, data.name)
          return
        case "permission.replied":
          shared.pendingAsks.get(data.requestID)?.kill("SIGTERM")
          shared.pendingAsks.delete(data.requestID)
          break
      }
      if (TURN_END.has(event.type)) state.turnActive = false
      if (!FORWARDED.has(event.type)) return
      if (event.created < shared.bootedAt - REPLAY_SLACK_MS) return

      if (state && !state.recovered) await recover(ctx, sessionID, state)
      const supplement = {}
      if (state?.turnKey != null) supplement.turnKey = state.turnKey
      if (TOOL_EVENTS.has(event.type)) supplement.toolName = shared.tools.get(data.id) ?? null
      if (state?.parentID) {
        supplement.parentSessionID = state.parentID
        supplement.parentTurnKey = shared.sessions.get(state.parentID)?.turnKey ?? null
      }
      if (event.type === "session.execution.started") supplement.promptText = state.promptText
      if (TURN_END.has(event.type)) supplement.lastText = state.lastText

      // Tool results carry the full tool output; SlashVibe only reads the error and the todo list.
      let forwardedData = data
      if (event.type === "session.tool.success") {
        forwardedData = { sessionID: data.sessionID, id: data.id, metadata: data.metadata?.todos ? { todos: data.metadata.todos } : undefined }
      } else if (event.type === "session.tool.failed") {
        forwardedData = { sessionID: data.sessionID, id: data.id, error: data.error }
      }
      const payload = clip({
        id: event.id,
        type: event.type,
        created: event.created,
        data: forwardedData,
        cwd: state?.directory ?? undefined,
        slashvibe: supplement,
      })

      if (event.type === "permission.asked") forwardAsk(ctx, payload, data)
      else relay(payload, false)
      if (event.type === "session.deleted") shared.sessions.delete(sessionID)
    }

    export default {
      id: "slashvibe",
      setup(ctx) {
        const controller = new AbortController()
        void (async () => {
          try {
            for await (const event of ctx.event.subscribe({ signal: controller.signal })) {
              if (!event?.id || !firstSeen(event.id)) continue
              try {
                await handle(ctx, event)
              } catch {}
            }
          } catch {}
        })()
        return () => controller.abort()
      },
    }
    """#

    static let tui = #"""
    // SlashVibe Agent Monitor: OpenCode TUI plugin. Reports which session this TUI shows and where its
    // terminal is, and switches sessions on SlashVibe's jump orders. Jumps rely only on
    // api.ui.router.current() / navigate(); everything else is optional.
    // Managed by SlashVibe (slashvibe-opencode-managed); turning OpenCode off in SlashVibe removes it.
    import { execFileSync } from "node:child_process"
    import fs from "node:fs"
    import path from "node:path"

    const VIEWERS_DIR = "__SLASHVIBE_VIEWERS_DIR__"
    const POLL_MS = 1_000
    // A jump order is {"select": "<sessionID>", "issuedAt": <epoch ms>} and expires after 10 s.
    const COMMAND_TTL_MS = 10_000

    function controllingTty() {
      try {
        const name = execFileSync("/bin/ps", ["-o", "tty=", "-p", String(process.pid)], { timeout: 1000 })
          .toString()
          .trim()
        return name && name !== "??" ? `/dev/${name}` : null
      } catch {
        return null
      }
    }

    function writeAtomic(file, record) {
      try {
        fs.mkdirSync(path.dirname(file), { recursive: true, mode: 0o700 })
        const partial = `${file}.partial`
        fs.writeFileSync(partial, JSON.stringify(record), { mode: 0o600 })
        fs.renameSync(partial, file)
      } catch {}
    }

    export default {
      id: "slashvibe-tui",
      setup(api) {
        const recordFile = path.join(VIEWERS_DIR, `${process.pid}.json`)
        const commandFile = path.join(VIEWERS_DIR, `${process.pid}.cmd.json`)
        const env = process.env
        const base = {
          pid: process.pid,
          startedAt: Math.round(Date.now() - process.uptime() * 1000),
          tty: controllingTty(),
          termProgram: env.TERM_PROGRAM ?? null,
          termSessionId: env.ITERM_SESSION_ID ?? env.TERM_SESSION_ID ?? null,
          tmuxPane: env.TMUX_PANE ?? null,
        }

        const consumeCommand = () => {
          if (!fs.existsSync(commandFile)) return
          const claimed = `${commandFile}.claimed`
          try {
            fs.renameSync(commandFile, claimed)
          } catch {
            return
          }
          try {
            const order = JSON.parse(fs.readFileSync(claimed, "utf8"))
            const age = Date.now() - Number(order?.issuedAt)
            if (typeof order?.select === "string" && age >= 0 && age <= COMMAND_TTL_MS) {
              api.ui.router.navigate({ type: "session", sessionID: order.select })
            }
          } catch {
          } finally {
            try {
              fs.unlinkSync(claimed)
            } catch {}
          }
        }

        let last
        const tick = () => {
          consumeCommand()
          let sessionID = null
          try {
            const route = api.ui.router.current()
            if (route?.type === "session" && typeof route.sessionID === "string") sessionID = route.sessionID
          } catch {}
          // A subagent page shows a child session whose island card belongs to the top-level session.
          // Without session.root the child id is reported as is; the jump still works.
          if (sessionID) {
            try {
              const root = api.data.session.root(sessionID)
              if (typeof root === "string" && root) sessionID = root
            } catch {}
          }
          if (sessionID === last) return
          last = sessionID
          writeAtomic(recordFile, { ...base, sessionID, updatedAt: Date.now() })
        }

        writeAtomic(recordFile, { ...base, sessionID: null, updatedAt: Date.now() })
        tick()
        const timer = setInterval(tick, POLL_MS)
        timer.unref?.()
        return () => {
          clearInterval(timer)
          for (const file of [recordFile, commandFile]) {
            try {
              fs.unlinkSync(file)
            } catch {}
          }
        }
      },
    }
    """#
}
