-- Renders owner-scoped menu actions on a tracked wrist through the UI host and the standard kinds. A gauntlet stays on
-- the wrist with the shortcuts, the menu button, and the local time and date, and battery meters hang below it; the menu button opens the list beside it, as if
-- expanded out of it. Grabbing the open list tears it off the wrist: it stays where it is released, as a world panel,
-- until it is closed, when it returns beside the gauntlet. On the wrist, both fade as they turn away from the head.
local plugin = require '@lunette-plugin'
local uiHost = require '@lunette-contracts/ui-host'
local uiComponents = require '@lunette-contracts/ui-components'
local menu = require '@lunette-contracts/menu'
local frame = require '@lunette-contracts/frame'
local ui = require '@lunette-plugins/ui/react'
local workspaceFrame = require '@lunette-plugins/session/workspace-frame-follower'
local config = require '@self/config'
local rows = require '@self/private/rows'
local view = require '@self/private/view'
local facing = require '@self/private/facing'
local battery = require '@self/private/battery'
local kinds = require '@self/private/kinds'
local renamed = require '@self/private/shortcuts'
local registrations = require '@lunette-plugins/input/binding-registrations'

export type Config = config.Config
export type Settings = config.Settings

local TIME_FORMAT = '%H:%M:%S'
local DATE_FORMAT = '%a %d %b'
-- The torn-off menu's name for placement memory.
local PLACEMENT_KEY = 'desktop/menu'

-- Whether a grab moved the panel from the pose the menu last gave it.
local function moved(panel: uiHost.Panel, placed: { number }): boolean
  for index, value in { panel:pose():unpack(true) } do
    if math.abs(value - placed[index]) > 1e-6 then
      return true
    end
  end
  return false
end

-- The menu rolls this far counter-clockwise about its own face, so it reads level on a wrist turned towards the head.
local ROLL = 5 * math.pi / 16
-- Metres the menu stands out from the wrist, towards the viewer.
local LIFT = 0.03
-- The menu wraps the wrist as a strip would: bent away from the viewer along its long, vertical axis, around a cylinder
-- this many metres out from the wrist's centre. The cylinder's axis is therefore the panel's horizontal.
local WRIST_RADIUS = 0.035
local WRAP_CURVE = -1 / (WRIST_RADIUS + LIFT)
local WRAP_AXIS = math.pi / 2

-- The menu sits a button size below the offset, along its own face.
local function wristPose(device: Device, offset: vector, size: number): Mat4
  local x, y, z, angle, ax, ay, az = lovr.headset.getPose(device)
  local pose = lovr.math.newMat4(x, y, z, angle, ax, ay, az)
  return pose
    :translate(offset)
    :rotate(math.pi, -0.7071066, 0.0007963618, 0.7071066)
    :rotate(ROLL, 0, 0, 1)
    :translate(0, -size, LIFT)
end

-- Metres between the gauntlet's bottom edge and the battery meters.
local METER_GAP = 0.006

-- The pose of the meters, which hang below the gauntlet's bottom edge and face the way its centre does, rather than
-- following its wrap round the wrist to where they would be seen edge-on.
local function metersPose(pose: Mat4, gauntletHeight: number, metersHeight: number): Mat4
  local radius = WRIST_RADIUS + LIFT
  local angle = math.min(gauntletHeight / 2 / radius, math.pi / 2)
  local edge = radius * math.sin(angle)
  local depth = radius * (1 - math.cos(angle))
  return lovr.math.newMat4(pose):translate(0, -(edge + METER_GAP + metersHeight / 2), -depth)
end

-- Metres between the gauntlet's right edge and the list's left edge while the list is on the wrist.
local LIST_GAP = 0.01

-- Metres ahead of the head, and below eye level, at which the menu binding opens the list.
local FRONT_DISTANCE = 0.6
local FRONT_DROP = 0.1

-- A pose ahead of the head along its heading in the workspace frame, upright and turned to face the head.
local function inFront(head: Mat4): Mat4
  local position = vector.pack(head:getPosition())
  local fx, _, fz = head:mul(0, 0, -1, 0)
  local forward = vector.pack(fx, 0, fz)
  if vector.magnitude(forward) < 1e-6 then
    forward = vector.pack(0, 0, -1)
  else
    forward = vector.normalize(forward)
  end
  local x, _, z = vector.unpack(forward)
  local at = position + forward * FRONT_DISTANCE - vector.pack(0, FRONT_DROP, 0)
  return lovr.math.newMat4():translate(at):rotate(math.atan2(-x, -z), 0, 1, 0)
end

return plugin.consumer<<Config, Settings>> {
  name = 'desktop/menu',
  schema = config.schema,
  migrateSaved = renamed.migrateSaved,
  requires = { uiHost.capability, uiComponents.capability, frame.capability, menu.capability },
  init = function(context: plugin.Context, settings: Settings): ()
    local host = context:require(uiHost.capability)
    local components = context:require(uiComponents.capability)
    local menuService: menu.Service = context:require(menu.capability)
    local frameService: frame.Service = context:require(frame.capability)
    local workspace = workspaceFrame.follow(context, 'desktop/menu/workspace-frame')
    local shortcuts = renamed.current(settings.shortcuts) :: { string }
    local expanded = settings.expanded
    -- Both panels hold the control that brings hidden panels back, so they stay when panels are hidden.
    local gauntlet = host:newPanel(context, {
      name = 'desktop/menu',
      size = 'content',
      width = settings.size,
      height = settings.size * 2,
      grabbable = false,
      essential = true,
      passive = true,
      curve = WRAP_CURVE,
      curveAxis = WRAP_AXIS,
      visible = false,
    })
    local list = host:newPanel(context, {
      name = 'desktop/menu/list',
      size = 'content',
      width = expanded.width,
      height = expanded.height,
      grabbable = true,
      essential = true,
      visible = false,
    })
    local meters = host:newPanel(context, {
      name = 'desktop/menu/batteries',
      size = 'content',
      grabbable = false,
      essential = true,
      passive = true,
      visible = false,
    })
    local constructors = kinds.register(host, context)
    -- The list is keyed only while it is torn off, so placement memory never moves it on the wrist.
    list:setPlacementKey(nil)
    local device: Device = if settings.hand == 'left' then 'hand/left' else 'hand/right'
    local tracked = false
    -- Set while the open list is torn off the wrist.
    local detached = false
    local gauntletShown, listShown, metersShown = false, false, false
    -- The pose the menu last placed the list at beside the gauntlet, which a grab changes.
    local placed: { number }? = nil
    -- The pose the menu binding last opened the list at, until a grab moves it from there.
    local fronted: { number }? = nil
    -- Set from the menu binding until the shown list takes keyboard focus.
    local focusing = false
    local opened = ui.store(false)
    local snapshot = ui.store(menuService:list() :: rows.Snapshot)
    local time = ui.store(os.date(TIME_FORMAT))
    local date = ui.store(os.date(DATE_FORMAT))
    local batteries = ui.store(battery.read(lovr.headset))
    local sinceBatteries = 0
    local function live(): boolean
      return context:active() and not gauntlet.dead and not list.dead and not meters.dead
    end
    local function setOpened(value: boolean): ()
      if not live() then
        return
      end
      if not value then
        detached = false
        placed = nil
        fronted = nil
        focusing = false
        list:setPlacementKey(nil)
      end
      opened:set(value)
    end
    -- Opens the list torn off, ahead of the head, so every action is reachable without the wrist. The list is keyed
    -- for placement memory only once a grab moves it, so the memory never takes it from where it opened.
    local function openInFront(): ()
      local headset = lovr.headset
      if not live() or not headset or not headset.isTracked 'head' then
        return
      end
      local x, y, z, angle, ax, ay, az = headset.getPose 'head'
      local pose = inFront(workspace:toFrame(lovr.math.newMat4(x, y, z, angle, ax, ay, az)))
      setOpened(false)
      setOpened(true)
      detached = true
      list:setPose(pose)
      fronted = { pose:unpack(true) }
      focusing = true
    end
    -- Gives the list keyboard focus at its first action that runs, so the arrow keys and Return work at once.
    local function focusList(): ()
      for _, row in rows.rows(snapshot:get()) do
        if row.kind == 'action' and row.descriptor.enabled then
          -- A row takes focus on its face.
          local node = list:find('actions/' .. row.key .. '/face')
          focusing = node == nil or not node:focus()
          return
        end
      end
      focusing = false
    end
    registrations.connect(context, 'desktop/menu/bindings', {
      {
        name = 'open-list',
        title = 'Open the menu',
        description = "Opens the wrist menu's action list in front of the user, with keyboard focus on its first action.",
        context = 'always',
        keyboardMouse = { inputs = { { kind = 'key', controls = { 'm' }, modifiers = { 'lunette' } } } },
        run = openInFront,
      },
    })
    local function reachable(): boolean
      return tracked or detached
    end
    local function showList(value: boolean): ()
      if value ~= listShown then
        listShown = value
        list:setVisible(value)
      end
    end
    local function showMeters(value: boolean): ()
      if value ~= metersShown then
        metersShown = value
        meters:setVisible(value)
      end
    end
    local function showGauntlet(value: boolean): ()
      if value ~= gauntletShown then
        gauntletShown = value
        gauntlet:setVisible(value)
      end
    end
    ui.mount(
      gauntlet,
      view.Gauntlet {
        opened = opened,
        snapshot = snapshot,
        time = time,
        date = date,
        kinds = constructors,
        shortcuts = shortcuts,
        size = settings.size,
        toggle = function(): ()
          if tracked then
            setOpened(not opened:get())
          end
        end,
        shortcut = function(descriptor: menu.Descriptor): ()
          if live() and tracked then
            -- Failed results are already reported by the broker; unavailable registrations are inert.
            menuService:invoke(descriptor.id, descriptor.token)
          end
        end,
      },
      { components = components, owner = context }
    )
    ui.mount(
      meters,
      view.Batteries { batteries = batteries, kinds = constructors, size = settings.size },
      { components = components, owner = context }
    )
    ui.mount(
      list,
      view.List {
        snapshot = snapshot,
        time = time,
        width = expanded.width,
        height = expanded.height,
        close = function(): ()
          if reachable() then
            setOpened(false)
          end
        end,
        invoke = function(descriptor: menu.Descriptor): ()
          if live() and reachable() and opened:get() then
            menuService:invoke(descriptor.id, descriptor.token)
          end
        end,
      },
      { components = components, owner = context }
    )
    -- The saved state last written, so a change saves once.
    local savedOpen, savedDetached = settings.open, settings.detached
    local function remember(): ()
      local isOpen = opened:get()
      if isOpen ~= savedOpen or detached ~= savedDetached then
        savedOpen, savedDetached = isOpen, detached
        context:save { open = isOpen, detached = detached }
      end
    end
    -- A list left torn off returns torn off, and placement memory moves it to where it was left before it is first
    -- drawn. A list left open on the wrist opens again once the wrist is tracked.
    if settings.detached then
      setOpened(true)
      detached = true
      list:setPlacementKey(PLACEMENT_KEY)
      showList(true)
    elseif settings.open then
      setOpened(true)
    end
    menuService:onChanged(context, {
      run = function(): ()
        if live() then
          snapshot:set(menuService:list())
        end
      end,
    })
    frameService:onUpdate(context, {
      phase = 'scene',
      order = 1,
      run = function(dt: number): ()
        if not live() then
          return
        end
        if focusing and listShown then
          focusList()
        end
        remember()
        local now = os.date(TIME_FORMAT)
        if now ~= time:get() then
          time:set(now)
          date:set(os.date(DATE_FORMAT))
        end
        sinceBatteries += dt
        if sinceBatteries >= battery.INTERVAL then
          sinceBatteries = 0
          batteries:set(battery.read(lovr.headset))
        end
        if not detached and placed and opened:get() and moved(list, placed) then
          detached = true
          -- Keyed as it is torn off, so its drop is saved without moving it out of hand.
          list:setPlacementKey(PLACEMENT_KEY)
        end
        if detached and fronted and moved(list, fronted) then
          fronted = nil
          list:setPlacementKey(PLACEMENT_KEY)
        end
        local headset = lovr.headset
        tracked = headset ~= nil and headset.isTracked(device)
        if not tracked then
          showGauntlet(false)
          showMeters(false)
          -- A list on the wrist closes with it; a torn-off list stays.
          if not detached and opened:get() then
            setOpened(false)
          end
          placed = nil
          showList(opened:get() and detached)
          return
        end
        -- The wrist and the head are tracked in runtime space, and the menu is posed in the workspace frame.
        local wrist = wristPose(device, settings.offset, settings.size)
        local hx, hy, hz = lovr.headset.getPose 'head'
        local opacity = facing.opacity(facing.angle(wrist, vector.pack(hx, hy, hz)), settings.facing)
        local pose = workspace:toFrame(wrist)
        gauntlet:setPose(pose)
        gauntlet:setOpacity(opacity)
        showGauntlet(true)
        if #batteries:get() > 0 then
          local _, gauntletHeight = gauntlet:size()
          local _, metersHeight = meters:size()
          meters:setPose(metersPose(pose, gauntletHeight, metersHeight))
          meters:setOpacity(opacity)
          showMeters(true)
        else
          showMeters(false)
        end
        if detached then
          list:setOpacity(1)
        elseif opened:get() then
          local gauntletWidth = gauntlet:size()
          local listWidth = list:size()
          local listPose = lovr.math.newMat4(pose):translate(gauntletWidth / 2 + LIST_GAP + listWidth / 2, 0, 0)
          list:setPose(listPose)
          list:setOpacity(opacity)
          placed = { listPose:unpack(true) }
        end
        showList(opened:get())
      end,
    })
  end,
}
