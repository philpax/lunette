-- Gives keyboard focus to a window that opens, so that the user can type into an application as soon as they start it.
-- lunette cannot tell what started an application, and one that already runs opens the window of a second start itself, so
-- every new window counts. An application that opens several windows as it starts, such as a browser that reopens them,
-- gives focus to the first alone.

local focusContract = require '@lunette-contracts/focus'
local frame = require '@lunette-contracts/frame'
local lunette = require '@lunette'
local panels = require '@lunette-contracts/panels'
local plugin = require '@lunette-plugin'

local opened = {}

-- How long after one window of a starting application another still belongs to its start, in seconds.
local BURST = 5
-- How long a window that opened can take to show before it no longer takes focus, in seconds.
local PATIENCE = 2
-- How long after its last window a starting application still passes focus on between its windows, in seconds.
local SETTLING = 30

export type Hooks = {
  -- Whether the keys must stay where they are for now, such as during a stroke or a drag.
  read busy: () -> boolean,
  -- Whether the keys belong to something that a new window does not take them from, such as an open menu.
  read kept: () -> boolean,
  read give: (panels.Panel, native: (lunette.Sink) -> boolean) -> boolean,
}

type Start = { last: number, windows: { lunette.Window }, focused: lunette.Window? }
type Pending = { read window: lunette.Window, read rest: boolean, read start: Start?, left: number }

function opened.attach(context: plugin.Context, hooks: Hooks): ()
  context:child(plugin.consumer<<{}, {}>>({
    name = 'desktop/keyboard-focus/opened',
    requires = { panels.capability, focusContract.capability, frame.capability },
    init = function(child: plugin.Context, _settings: {}): ()
      local native = child:require(panels.capability)
      local keys = child:require(focusContract.capability)
      local clock = 0
      -- The applications that are opening their first windows.
      local starts: { [string]: Start } = {}
      local pending: Pending? = nil
      local registered: focusContract.TargetHandle? = nil

      local function giveNative(sink: lunette.Sink): boolean
        local before = registered
        if before and not before.dead then
          before:destroy()
        end
        local target = keys:register(child, { kind = 'native', sink = sink })
        registered = target
        return target:focus()
      end

      local function instance(window: lunette.Window): string
        local process = window.process
        return `{if process then process.id else ''}\0{window.appId or ''}`
      end

      local function alone(window: lunette.Window, name: string): boolean
        for _, other in lunette.windows() do
          if other.id ~= window.id and not other.dead and instance(other) == name then
            return false
          end
        end
        return true
      end

      local function shown(window: lunette.Window): panels.Panel?
        local panel = if window.dead then nil else native:forSource(window)
        return if panel and not panel.dead and not panel.hidden then panel else nil
      end

      child:on {
        event = lunette.onWindowOpened,
        run = function(event: lunette.WindowOpenedEvent): ()
          local window = event.window
          local name = instance(window)
          local start: Start? = starts[name]
          if start and clock - start.last >= BURST then
            start = nil
          end
          local rest = start ~= nil
          if start then
            start.last = clock
          elseif alone(window, name) then
            local begun: Start = { last = clock, windows = {}, focused = nil }
            starts[name], start = begun, begun
          end
          if start then
            table.insert(start.windows, window)
          end
          -- A window of the same start does not replace the first one while that waits to show.
          if not rest or pending == nil then
            pending = { window = window, rest = rest, start = start, left = PATIENCE }
          end
        end,
      }

      local function take(current: Pending, dt: number): ()
        local panel = shown(current.window)
        if not panel then
          current.left -= dt
          if current.window.dead or current.left <= 0 then
            pending = nil
          end
          return
        end
        -- The launcher names the workspace of a window that the user just started, even when its application runs already.
        if (current.rest and panel.workspaceTarget == nil) or hooks.kept() then
          pending = nil
          return
        elseif hooks.busy() then
          return
        end
        pending = nil
        local start = current.start
        if hooks.give(panel, giveNative) and start then
          start.focused = current.window
        end
      end

      -- A splash screen closes, and a window that the arrangement recognises can go to another workspace. The keys then
      -- pass to the newest window that the application opened with it.
      local function pass(start: Start): ()
        local focused = start.focused
        if focused == nil or shown(focused) or keys:focused() ~= nil or hooks.busy() then
          return
        end
        start.focused = nil
        for index = #start.windows, 1, -1 do
          local panel = shown(start.windows[index])
          if panel and hooks.give(panel, giveNative) then
            start.focused = start.windows[index]
            return
          end
        end
      end

      child:require(frame.capability):onUpdate(child, {
        phase = 'overlay',
        run = function(dt: number): ()
          clock += dt
          local current = pending
          if current then
            take(current, dt)
          end
          for name, start in starts do
            if clock - start.last >= SETTLING then
              starts[name] = nil
            else
              pass(start)
            end
          end
        end,
      })
    end,
  }).definition)
end

return opened
