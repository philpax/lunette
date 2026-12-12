-- Visibility intent and focus identity belong here; keyboard layout and input remain the keyboard provider's.
local plugin = require '@lunette-plugin'
local contract = require '@lunette-contracts/keyboard-display'
local focus = require '@lunette-contracts/focus'
local keyboard = require '@lunette-contracts/keyboard'
local frame = require '@lunette-contracts/frame'
local surfaces = require '@lunette-contracts/surfaces'
local uiHost = require '@lunette-contracts/ui-host'
local uiComponents = require '@lunette-contracts/ui-components'
local listeners = require '@lunette-plugins/registration/listeners'
local place = require './placement'
local titlebar = require './titlebar'
local config = require '../config'
local vocabulary = require '@lunette-contracts/vocabulary'
local inspection = require '@lunette-contracts/inspection'

-- The keyboard's name for placement memory.
local PLACEMENT_KEY = 'desktop/keyboard'

return function(context: plugin.Context, settings: config.Settings): contract.Service
  local keys: keyboard.Service = context:require(keyboard.capability)
  local routes: focus.Service = context:require(focus.capability)
  local offers: surfaces.Service = context:require(surfaces.capability)
  local clock: frame.Service = context:require(frame.capability)
  local host = context:require(uiHost.capability)
  local components = context:require(uiComponents.capability)
  local board: keyboard.Keyboard? = nil
  local bar: titlebar.Titlebar? = nil
  local stopped, visible, manual = false, false, false
  -- The local target whose focus requested automatic visibility.
  local auto: focus.TargetHandle? = nil
  local currentTarget: focus.TargetHandle? = nil
  -- Where a keyboard that has not been offered yet opened. Placement memory moves a surface to its saved placement the
  -- first time it is offered, which can be far from the user, so the next scene update puts the keyboard back here and
  -- keeps only the saved size. Nil for a keyboard restored at the start, which does return to where it was left.
  local opening: Mat4? = nil
  local revision = 0
  -- Live suppress effects; while any holds, a visible keyboard is neither drawn nor offered.
  local suppressors = 0
  local subscribers = listeners.new<<contract.Listener>>(context)
  local savedShown = settings.shown

  local function live(): boolean
    return not stopped and context:active()
  end
  local function shown(): boolean
    return live() and visible and suppressors == 0
  end
  local function notify(reason: keyboard.VisibilityReason): ()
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
  local function clearIntent(): ()
    manual, auto = false, nil
  end
  -- Blurs the local target only while it still holds focus, so a newer focus is never blurred.
  local function blur(target: focus.TargetHandle?): ()
    if target and not target.dead and routes:focused() == target and not target:blur() then
      error('keyboard-display: current local target refused blur', 0)
    end
  end
  local function boardChanged(change: keyboard.VisibilityChange): ()
    visible = change.visible
    if change.reason == 'user-hide' then
      clearIntent()
      blur(currentTarget)
      if live() and not visible then
        notify 'user-hide'
      end
    elseif change.reason == 'destroy' then
      board = nil
      if bar then
        local old = bar
        bar = nil
        old:destroy()
      end
      clearIntent()
      notify 'destroy'
    else
      notify(change.reason)
    end
  end
  local hide: () -> boolean
  -- Board events are ignored until the board is assigned, so creation hides it silently.
  local function newBoard(): keyboard.Keyboard
    local created: keyboard.Keyboard? = nil
    local target = keys:new(context, {
      placementKey = PLACEMENT_KEY,
      onVisibilityChanged = function(change: keyboard.VisibilityChange): ()
        if live() and created ~= nil and board == created then
          boardChanged(change)
        end
      end,
    })
    created = target
    target:setVisible(false)
    board = target
    bar = titlebar.new(context, host, components, target, function(): ()
      hide()
    end)
    return target
  end
  local function setVisible(show: boolean, restoring: boolean?): boolean
    if not live() then
      return false
    end
    local target = board
    local fresh = show and (not target or target.dead)
    if fresh then
      target = newBoard()
    end
    if not target or target.dead then
      return not show
    end
    if target.visible == show then
      visible = show
      return true
    end
    if show then
      place(target, settings.placement)
      if fresh or opening then
        opening = if restoring then nil else lovr.math.newMat4(target.pose)
      end
    end
    target:setVisible(show)
    return live() and not target.dead and target.visible == show
  end
  local function show(restoring: boolean?): boolean
    if not live() then
      return false
    end
    manual = true
    return setVisible(true, restoring)
  end
  hide = function(): boolean
    if not live() then
      return false
    end
    clearIntent()
    blur(currentTarget)
    return setVisible(false) and not visible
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
      if target and change.wantsKeyboard and not target.dead then
        auto = target
        setVisible(true)
      elseif auto then
        auto = nil
        if not manual then
          setVisible(false)
        end
      end
    end,
  })
  offers:offer(context, {
    name = 'keyboard-display',
    list = function(): { vocabulary.Surface }
      local target = board
      return if shown() and target and not target.dead then { target } else {}
    end,
  })
  -- The bar follows the board after pointing has moved either of them this frame.
  clock:onUpdate(context, {
    phase = 'scene',
    order = 1,
    run = function(_dt: number): ()
      local target = board
      -- Placement memory has already run in this phase, at order 0.
      if opening and shown() and target and not target.dead then
        target:setPose(opening)
        opening = nil
      end
      if bar then
        bar:sync(shown() and target ~= nil and not target.dead)
      end
    end,
  })
  clock:onDraw(context, {
    phase = 'scene',
    order = 1,
    run = function(pass: Pass): ()
      local target = board
      -- An opening keyboard waits for its saved size, so it does not change size after it appears.
      if shown() and not opening and target and not target.dead then
        target:draw(pass)
      end
    end,
  })

  -- Saves whether the keyboard is shown manually; placement memory keeps where it was left.
  clock:onUpdate(context, {
    phase = 'scene',
    order = 2,
    run = function(_dt: number): ()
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
      return hide()
    end,
    toggle = function(_self: contract.Service): boolean
      return if visible then hide() else show()
    end,
    isVisible = function(_self: contract.Service): boolean
      return live() and visible
    end,
    suppress = function(_self: contract.Service, owner: contract.Owner): plugin.Effect
      context:checkOwner(owner)
      return context:acquire(owner, function(): () -> ()
        suppressors += 1
        return function(): ()
          suppressors -= 1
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
