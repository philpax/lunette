-- Provides the workspace frame, the recenter action that resets it and, where the runtime supports it, the runtime's
-- shared origin, and the lying-down toggle. The frame persists in its own store, so a restart restores it.
local plugin = require '@lunette-plugin'
local contract = require '@lunette-contracts/workspace-frame'
local frame = require '@lunette-contracts/frame'
local menu = require '@lunette-contracts/menu'
local inspection = require '@lunette-contracts/inspection'
local listeners = require '@lunette-plugins/registration/listeners'
local protected = require '@lunette-plugins/diagnostics/protected-call'
local store = require '@lunette-plugins/session/workspace-frame-store'
local config = require '@self/config'
local countdown = require '@self/private/countdown'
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

local function report(message: string): ()
  protected.call('workspace frame', function(): ()
    error(message, 0)
  end)
end

-- What the store holds, and why a recenter may not replace the file, which is nil when it may. A newer or unreadable
-- file is reported and kept.
local function load(): (Mat4, number, string?)
  local loaded = store.read()
  if loaded.kind == 'frame' then
    return loaded.frame, loaded.eyeHeight, nil
  end
  local kept: string? = nil
  if loaded.kind == 'fromTheFuture' then
    kept = `{store.FILE} is from a newer version ({loaded.found}), so the frame is not saved`
  elseif loaded.kind == 'broken' then
    kept = `{store.FILE} is unreadable, so the frame is not saved: {loaded.message}`
  end
  if kept then
    report(kept)
  end
  return lovr.math.newMat4(), store.EYE_HEIGHT, kept
end

-- What the recenter action is doing. A request waits for the next input phase. A lying-down recenter then counts down,
-- because it takes the head's whole orientation and the user is looking at the wrist menu that requested it. After a
-- runtime recenter with the lying-down setting, the frame waits for a tracked head sample in the new runtime space,
-- because the runtime turns its origin to a heading of its own.
type Stage = 'idle' | 'requested' | 'counting' | 'settling'

local function build(context: plugin.Context, settings: Settings): Service
  local frameService: frame.Service = context:require(frame.capability)
  local held, eyeHeight, kept = load()
  local lyingDown = settings.lyingDown
  local changes = listeners.new<<(contract.Change) -> ()>>(context)
  local stage: Stage = 'idle'
  -- Seconds left of the countdown.
  local remaining = 0
  -- Origin changes that this provider's own runtime recenters have yet to report. Each successful runtime recenter
  -- reports exactly one, which is matched to it in order and is not a change made outside lunette.
  local ownReports = 0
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
    if stage == 'counting' then
      return `Recentering in {countdown.left(remaining)} s.`
    elseif stage ~= 'idle' then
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

  -- Holds exactly what a reader of the store decodes, so a provider that starts from the store is no change.
  local function adopt(frame: Mat4, eye: number): ()
    local stored = store.stored(frame, eye)
    held, eyeHeight = stored.frame, stored.eyeHeight
    local failure: string? = kept
    if not failure then
      local ok, raised = pcall(store.write, frame, eye)
      failure = if ok then nil else `{store.FILE} could not be saved: {tostring(raised)}`
    end
    notify 'recenter'
    if failure then
      report(failure)
    end
  end

  -- The head's height above the floor, which a gravity-aligned recenter measures for later lying-down recenters.
  local function measured(head: Mat4): number
    local _, y = head:getPosition()
    return if y > 0 then y else eyeHeight
  end

  local function sample(): Mat4
    return lovr.math.newMat4(lovr.headset.getPose 'head')
  end

  -- A runtime that raises may already have moved its origin, so the change is reported before the error.
  local function perform(): ()
    local head = sample()
    if settings.runtimeRecenter and lovr.headset.getRecenterStatus() == 'available' then
      local ok, result = pcall(lovr.headset.recenter)
      if not ok then
        notify 'origin'
        error(result, 0)
      end
      if result == true then
        ownReports += 1
        if lyingDown then
          notify 'origin'
          stage = 'settling'
        else
          -- The runtime's new origin is the gravity-aligned frame at the head, so the frame is the origin itself.
          adopt(lovr.math.newMat4(), measured(head))
        end
        return
      end
    end
    if lyingDown then
      adopt(recenter.lyingDown(head, eyeHeight), eyeHeight)
    else
      adopt(recenter.gravity(head), measured(head))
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
        group = 'View',
        order = 1,
        icon = RECENTER_ICON,
        disabledReason = shownReason or nil,
        run = function(): ()
          if not context:active() or reason() then
            return
          end
          -- Pointing finishes in one coordinate frame; the next input phase recenters before scene work.
          stage = 'requested'
          refresh()
        end,
      })
      local toggle = menus:register(child, {
        id = LYING_DOWN,
        label = 'Lying down',
        group = 'View',
        order = 2,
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
    run = function(dt: number): ()
      if not context:active() then
        return
      end
      if stage == 'requested' then
        stage = 'idle'
        if headTracked() then
          if lyingDown then
            stage, remaining = 'counting', countdown.SECONDS
          else
            perform()
          end
        end
      elseif stage == 'counting' then
        remaining = math.max(remaining - dt, 0)
        -- A head that lost tracking is sampled once it returns.
        if remaining == 0 and headTracked() then
          stage = 'idle'
          perform()
        end
      elseif stage == 'settling' and headTracked() then
        stage = 'idle'
        adopt(recenter.lyingDown(sample(), eyeHeight), eyeHeight)
      end
      refresh()
    end,
  })

  frameService:onDraw(context, {
    phase = 'feedback',
    run = function(pass: Pass): ()
      if stage == 'counting' and context:active() then
        countdown.draw(pass, sample(), remaining)
      end
    end,
  })

  -- The runtime reports every origin change, including the ones this provider requests, which have been handled. The
  -- frame is relative to the origin, so panels move with it and nothing is compensated.
  frameService:onRecenter(context, {
    run = function(): ()
      if not context:active() then
        return
      elseif ownReports > 0 then
        ownReports -= 1
        return
      end
      notify 'origin'
    end,
  })

  local service: Service = {
    inspect = function(_self: Service): inspection.Snapshot
      local x, y, z, angle, ax, ay, az = held:getPose()
      return inspection.snapshot(changes:inspect 'workspaceFrame.onChange', {
        active = context:active(),
        lyingDown = lyingDown,
        runtimeRecenter = settings.runtimeRecenter,
        saves = kept == nil,
        stage = stage,
        ownReports = ownReports,
        eyeHeight = eyeHeight,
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
