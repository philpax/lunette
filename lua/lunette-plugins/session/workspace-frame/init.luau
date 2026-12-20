-- Provides the workspace frame, the recenter action that resets it and, where the runtime supports it, the runtime's
-- shared origin, and the lying-down toggle. The frame persists in its own store, so a restart restores it.
local plugin = require '@lunette-plugin'
local contract = require '@lunette-contracts/workspace-frame'
local frame = require '@lunette-contracts/frame'
local menu = require '@lunette-contracts/menu'
local inspection = require '@lunette-contracts/inspection'
local listeners = require '@lunette-plugins/registration/listeners'
local logging = require '@lunette-plugins/diagnostics/desktop-logging'
local protected = require '@lunette-plugins/diagnostics/protected-call'
local store = require '@lunette-plugins/session/workspace-frame-store'
local config = require '@self/config'
local recenter = require '@self/private/recenter'

export type Config = config.Config
export type Settings = config.Settings
export type Service = contract.Service

local RECENTER = 'workspace-frame/recenter'
local LYING_DOWN = 'workspace-frame/lying-down'

-- A target, drawn white so that a renderer's tint gives it its ink.
local RECENTER_ICON =
  [[<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" fill="none" stroke="#fff" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><circle cx="12" cy="12" r="7"/><circle cx="12" cy="12" r="1.5" fill="#fff"/><path d="M12 2v3M12 19v3M2 12h3M19 12h3"/></svg>]]
-- A figure lying on a bed.
local LYING_DOWN_ICON =
  [[<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" fill="none" stroke="#fff" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M2 6v13M2 15h20v4"/><circle cx="7" cy="10.5" r="2"/><path d="M11 12h7a4 4 0 0 1 4 4v-1"/></svg>]]

local function headTracked(): boolean
  local headset = lovr.headset
  return headset ~= nil and headset.isTracked 'head'
end

-- The frame in the store, and whether a recenter may replace the file. A newer or unreadable file is kept.
local function load(): (Mat4, boolean)
  local loaded = store.read()
  if loaded.kind == 'frame' then
    return loaded.frame, true
  elseif loaded.kind == 'fromTheFuture' then
    logging.report(
      `workspace frame: {store.FILE} is from a newer version ({loaded.found}), so a recenter does not save the frame`,
      'warn'
    )
    return lovr.math.newMat4(), false
  elseif loaded.kind == 'broken' then
    logging.report(
      `workspace frame: {store.FILE} is unreadable, so a recenter does not save the frame: {loaded.message}`,
      'warn'
    )
    return lovr.math.newMat4(), false
  end
  return lovr.math.newMat4(), true
end

local function build(context: plugin.Context, settings: Settings): Service
  local frameService: frame.Service = context:require(frame.capability)
  local held, writable = load()
  local lyingDown = settings.lyingDown
  local changes = listeners.new<<(contract.Change) -> ()>>(context)
  local pending = false
  local recenterAction: menu.Registration? = nil
  local lyingDownAction: menu.Registration? = nil
  local shownReason: string | false = false

  local function notify(kind: contract.ChangeKind): ()
    local change: contract.Change = table.freeze { kind = kind }
    changes:each('workspace frame: change listener', function(run: (contract.Change) -> ()): ()
      run(change)
    end)
  end

  local function reason(): string | false
    if pending then
      return 'Recenter is pending.'
    elseif not headTracked() then
      return 'Head tracking is unavailable.'
    end
    return false
  end

  local function refresh(): ()
    local action, wanted = recenterAction, reason()
    if action and wanted ~= shownReason then
      shownReason = wanted
      action:update { disabledReason = wanted }
    end
  end

  -- The head is sampled once, before a runtime recenter moves the origin, and the frame is computed against the new
  -- origin from that sample. A runtime that raises may already have moved its origin, so the change is reported
  -- before the error.
  local function perform(): ()
    local head = lovr.math.newMat4(lovr.headset.getPose 'head')
    local moved = false
    if settings.runtimeRecenter and lovr.headset.getRecenterStatus() == 'available' then
      local ok, result = pcall(lovr.headset.recenter)
      if not ok then
        notify 'origin'
        error(result, 0)
      end
      moved = result == true
    end
    held = if moved then recenter.relative(head, lyingDown) else recenter.frame(head, lyingDown)
    local saved: boolean, failure: unknown = true, nil
    if writable then
      saved, failure = pcall(store.write, held)
    end
    notify 'recenter'
    if not saved then
      protected.call('workspace frame: save', function(): ()
        error(failure, 0)
      end)
    end
  end

  local function setLyingDown(value: boolean): ()
    if value == lyingDown then
      return
    end
    lyingDown = value
    context:save { lyingDown = value }
    local action = lyingDownAction
    if action then
      action:update { selected = value }
    end
  end

  -- Actions register through an optional child, so the frame stays available while no menu provider runs.
  context:child(plugin.consumer<<{}, {}>>({
    name = 'workspace-frame/actions',
    requires = { menu.capability },
    init = function(child: plugin.Context, _settings: {}): ()
      local menus: menu.Service = child:require(menu.capability)
      shownReason = reason()
      local registered = menus:register(child, {
        id = RECENTER,
        label = 'Recenter',
        group = 'Session',
        icon = RECENTER_ICON,
        disabledReason = shownReason or nil,
        run = function(): ()
          if not context:active() or reason() then
            return
          end
          -- Pointing finishes in one coordinate frame; the next input phase recenters before scene work.
          pending = true
          refresh()
        end,
      })
      local toggle = menus:register(child, {
        id = LYING_DOWN,
        label = 'Lying down',
        group = 'Session',
        icon = LYING_DOWN_ICON,
        selected = lyingDown,
        run = function(): ()
          if context:active() then
            setLyingDown(not lyingDown)
          end
        end,
      })
      child:effect(function(): () -> ()
        recenterAction, lyingDownAction = registered, toggle
        return function(): ()
          recenterAction, lyingDownAction = nil, nil
        end
      end)
    end,
  }).definition)

  frameService:onUpdate(context, {
    phase = 'input',
    run = function(_dt: number): ()
      if not context:active() then
        return
      end
      local requested = pending
      pending = false
      if requested and headTracked() then
        perform()
      end
      refresh()
    end,
  })

  -- The runtime reports every origin change, including its own recenter and the one this provider requests. The frame
  -- is relative to the origin, so panels move with it and nothing is compensated.
  frameService:onRecenter(context, {
    run = function(): ()
      if context:active() then
        notify 'origin'
      end
    end,
  })

  local service: Service = {
    inspect = function(_self: Service): inspection.Snapshot
      local x, y, z, angle, ax, ay, az = held:getPose()
      return inspection.snapshot(changes:inspect 'workspaceFrame.onChange', {
        active = context:active(),
        lyingDown = lyingDown,
        runtimeRecenter = settings.runtimeRecenter,
        saves = writable,
        pending = pending,
        x = x,
        y = y,
        z = z,
        angle = angle,
        axisX = ax,
        axisY = ay,
        axisZ = az,
      })
    end,
    current = function(_self: Service): Mat4
      return lovr.math.newMat4(held)
    end,
    lyingDown = function(_self: Service): boolean
      return lyingDown
    end,
    onChange = function(_self: Service, owner: contract.Owner, listener: contract.ChangeListener): plugin.Effect
      listeners.check('workspace frame onChange', listener)
      return changes:add(owner, listener.run)
    end,
  }
  return service
end

return plugin.provider<<Config, Settings, Service>> {
  name = 'workspace-frame',
  capability = contract.capability,
  requires = { frame.capability },
  schema = config.schema,
  build = build,
}
