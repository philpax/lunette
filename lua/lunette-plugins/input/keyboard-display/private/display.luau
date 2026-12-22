-- Visibility intent and focus identity belong here; keyboard layout and input remain the keyboard provider's.
local plugin = require '@lunette-plugin'
local contract = require '@lunette-contracts/keyboard-display'
local focus = require '@lunette-contracts/focus'
local frame = require '@lunette-contracts/frame'
local inspection = require '@lunette-contracts/inspection'
local keyboard = require '@lunette-contracts/keyboard'
local listeners = require '@lunette-plugins/registration/listeners'
local workspaceFrame = require '@lunette-plugins/session/workspace-frame-follower'
local config = require '../config'
local place = require './placement'

-- The keyboard panel's name, which placement memory and the properties store remember it by.
local NAME = 'desktop/keyboard'

return function(context: plugin.Context, settings: config.Settings): contract.Service
  local keys: keyboard.Service = context:require(keyboard.capability)
  local routes: focus.Service = context:require(focus.capability)
  local clock: frame.Service = context:require(frame.capability)
  local workspace = workspaceFrame.follow(context, 'desktop/keyboard/workspace-frame')
  local board: keyboard.Keyboard? = nil
  local stopped, visible, manual = false, false, false
  -- The local target whose focus requested automatic visibility.
  local auto: focus.TargetHandle? = nil
  local currentTarget: focus.TargetHandle? = nil
  -- Where a keyboard that has not been offered yet opened. Placement memory moves a surface to its saved placement the
  -- first time it is offered, which can be far from the user, so the next scene update puts the keyboard back here and
  -- keeps only the saved size. Nil for a keyboard restored at the start, which does return to where it was left.
  local opening: Mat4? = nil
  local revision = 0
  -- Live suppress effects; while any holds, a visible keyboard is out of sight and takes no input.
  local suppressors = 0
  local subscribers = listeners.new<<contract.Listener>>(context)
  local savedShown = settings.shown

  local function live(): boolean
    return not stopped and context:active()
  end
  local function notify(reason: contract.Reason): ()
    revision += 1
    local own = revision
    local change: contract.Change = table.freeze { visible = visible, reason = reason }
    -- A listener that changes visibility publishes a newer change, so later listeners skip this stale one.
    subscribers:each('keyboard-display: a change listener', function(listener: contract.Listener): ()
      listener.run(change)
    end, function(): boolean
      return revision == own
    end)
  end
  -- Blurs the local target only while it still holds focus or waits for it, so a newer focus is never blurred.
  local function blur(target: focus.TargetHandle?): ()
    if target and not target.dead and (target.suspended or routes:focused() == target) and not target:blur() then
      error('keyboard-display: current local target refused blur', 0)
    end
  end
  -- Shows the board when it is wanted and nothing suppresses it.
  local function apply(): ()
    local target = board
    if target and not target.dead then
      target:setVisible(live() and visible and suppressors == 0)
    end
  end
  local hide: (contract.Reason) -> boolean
  -- The session's one keyboard, and whether this call made it.
  local function ensure(): (keyboard.Keyboard, boolean)
    local existing = board
    if existing and not existing.dead then
      return existing, false
    end
    local created = keys:new(context, {
      name = NAME,
      onHide = function(): ()
        hide 'user-hide'
      end,
    })
    board = created
    return created, true
  end
  local function setVisible(show: boolean, reason: contract.Reason, restoring: boolean?): boolean
    if not live() then
      return false
    end
    if visible == show then
      return true
    end
    if show then
      local target, fresh = ensure()
      place(target.panel, settings.placement, workspace:current())
      if fresh or opening then
        opening = if restoring then nil else lovr.math.newMat4(target.panel:pose())
      end
    end
    visible = show
    apply()
    notify(reason)
    return live() and visible == show
  end
  local function show(restoring: boolean?): boolean
    if not live() then
      return false
    end
    manual = true
    return setVisible(true, 'show', restoring)
  end
  hide = function(reason: contract.Reason): boolean
    if not live() then
      return false
    end
    local shownFor = auto
    manual, auto = false, nil
    blur(currentTarget)
    blur(shownFor)
    return setVisible(false, reason) and not visible
  end

  context:effect(function(): () -> ()
    return function(): ()
      stopped, visible = true, false
      notify 'destroy'
      subscribers:clear()
    end
  end)
  routes:onChanged(context, {
    run = function(change: focus.Change): ()
      if not live() then
        return
      end
      local target = if change.kind == 'local' then change.target else nil
      currentTarget = target
      -- The keyboard stays for a field that the mouse only moved away from.
      local typed = if target and change.wantsKeyboard then target else change.suspended
      if typed and not typed.dead then
        auto = typed
        setVisible(true, 'show')
      elseif auto then
        auto = nil
        if not manual then
          setVisible(false, 'hide')
        end
      end
    end,
  })
  clock:onUpdate(context, {
    phase = 'scene',
    -- Placement memory has already run in this phase, at order 0.
    order = 1,
    run = function(_dt: number): ()
      local target = board
      if opening and target and not target.dead and target.visible then
        target.panel:setPose(opening)
        opening = nil
      end
      -- Saves whether the keyboard is shown manually; placement memory keeps where it was left.
      local shownNow = live() and visible and manual
      if shownNow ~= savedShown then
        savedShown = shownNow
        context:save { shown = shownNow }
      end
    end,
  })

  local service: contract.Service = {
    inspect = function(_self: contract.Service): inspection.Snapshot
      return inspection.snapshot(subscribers:inspect 'keyboard-display.onChanged', {
        visible = live() and visible,
        suppressed = suppressors > 0,
        manual = manual,
        automatic = auto ~= nil,
        made = board ~= nil,
      })
    end,
    show = function(_self: contract.Service): boolean
      return show()
    end,
    hide = function(_self: contract.Service): boolean
      return hide 'hide'
    end,
    toggle = function(_self: contract.Service): boolean
      return if visible then hide 'hide' else show()
    end,
    isVisible = function(_self: contract.Service): boolean
      return live() and visible
    end,
    suppress = function(_self: contract.Service, owner: contract.Owner): plugin.Effect
      context:checkOwner(owner)
      return context:acquire(owner, function(): () -> ()
        suppressors += 1
        apply()
        return function(): ()
          suppressors -= 1
          apply()
        end
      end)
    end,
    onChanged = function(_self: contract.Service, owner: contract.Owner, listener: contract.Listener): plugin.Effect
      context:checkOwner(owner)
      if not live() then
        error('keyboard-display onChanged: service is dead', 2)
      end
      listeners.check('keyboard-display onChanged', listener)
      return subscribers:add(owner, { run = listener.run })
    end,
  }
  -- A keyboard shown manually in the previous session or before a reload shows again, and placement memory returns it
  -- to where it was left.
  if settings.shown then
    show(true)
  end
  return table.freeze(service)
end
