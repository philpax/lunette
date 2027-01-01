-- Renders owner-scoped menu actions on a tracked wrist through the UI host and the standard kinds. A gauntlet stays on
-- the wrist with the shortcuts, the menu button, and the local time and date, and battery meters hang below it; the menu button opens the list beside it, as if
-- expanded out of it. Grabbing the open list tears it off the wrist: it stays where it is released, as a world panel,
-- until it is closed, when it returns beside the gauntlet. On the wrist, both fade as they turn away from the head.
-- A secondary click on empty space brings the list to the mouse cursor, and the menu binding brings it in front of the
-- user. A primary click on empty space closes such a list until it is moved.
local plugin = require '@lunette-plugin'
local uiHost = require '@lunette-contracts/ui-host'
local uiComponents = require '@lunette-contracts/ui-components'
local menu = require '@lunette-contracts/menu'
local focus = require '@lunette-contracts/focus'
local frame = require '@lunette-contracts/frame'
local interaction = require '@lunette-contracts/interaction'
local surfaces = require '@lunette-contracts/surfaces'
local picking = require '@lunette-plugins/interaction/picking'
local ui = require '@lunette-plugins/ui/react'
local actionList = require '@lunette-plugins/menu/action-list'
local summoning = require '@lunette-plugins/menu/summoning'
local workspaceFrame = require '@lunette-plugins/session/workspace-frame-follower'
local config = require '@self/config'
local view = require '@self/private/view'
local facing = require '@self/private/facing'
local battery = require '@self/private/battery'
local kinds = require '@self/private/kinds'
local renamed = require '@self/private/shortcuts'
local cursorOpening = require '@self/private/cursor-opening'
local presence = require '@self/private/presence'
local selectionActions = require '@self/private/selection-actions'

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

-- A render, a layout, and the panel that takes its size each follow the one before by a frame.
local SETTLING = 3

-- Metres between the gauntlet's right edge and the list's left edge while the list is on the wrist.
local LIST_GAP = 0.01

return plugin.consumer<<Config, Settings>> {
  name = 'desktop/menu',
  schema = config.schema,
  migrateSaved = renamed.migrateSaved,
  requires = {
    uiHost.capability,
    uiComponents.capability,
    focus.capability,
    frame.capability,
    interaction.capability,
    menu.capability,
    surfaces.capability,
  },
  init = function(context: plugin.Context, settings: Settings): ()
    local host = context:require(uiHost.capability)
    local components = context:require(uiComponents.capability)
    local menuService: menu.Service = context:require(menu.capability)
    selectionActions.connect(context)
    local frameService: frame.Service = context:require(frame.capability)
    local focused: focus.Service = context:require(focus.capability)
    local offered: surfaces.Service = context:require(surfaces.capability)
    local workspace = workspaceFrame.follow(context, 'desktop/menu/workspace-frame')
    local shortcuts = renamed.current(settings.shortcuts) :: { string }
    local expanded, away = settings.expanded, settings.away
    -- Both panels hold the control that brings hidden panels back, so they stay when panels are hidden.
    local gauntlet = host:newPanel(context, {
      name = 'desktop/menu',
      size = 'content',
      width = settings.size,
      height = settings.size * 2,
      grabbable = false,
      essential = true,
      workspaceExcluded = true,
      openReason = 'restore',
      passive = true,
      curve = WRAP_CURVE,
      curveAxis = WRAP_AXIS,
      visible = false,
    })
    local list = host:newPanel(context, {
      name = 'desktop/menu/list',
      width = expanded.width,
      height = expanded.height,
      grabbable = true,
      essential = true,
      workspaceExcluded = true,
      openReason = 'restore',
      -- The mouse uses it without taking the keys from the window that the user types in.
      passive = true,
      visible = false,
    })
    local meters = host:newPanel(context, {
      name = 'desktop/menu/batteries',
      size = 'content',
      grabbable = false,
      essential = true,
      workspaceExcluded = true,
      openReason = 'restore',
      passive = true,
      visible = false,
    })
    local constructors = kinds.register(host, context)
    -- The list is keyed only while it is torn off, so placement memory never moves it on the wrist.
    list:setPlacementKey(nil)
    local device: Device = if settings.hand == 'left' then 'hand/left' else 'hand/right'
    local tracked = false
    local wristDevice = presence.new()
    -- Set while the open list is away from the wrist.
    local detached = false
    -- Set while the list is away from the wrist because a click or the menu binding brought it there, not because the
    -- user tore it off. Such a list is neither saved as open nor keyed for placement memory.
    local summoned = false
    -- Set once the user has moved a summoned list, which a click elsewhere then leaves open.
    local settled = false
    -- Set from the menu binding until the list takes keyboard focus.
    local focusing = false
    local gauntletShown, listShown, metersShown = false, false, false
    -- The pose the menu last placed the list at beside the gauntlet, which a grab changes.
    local placed: { number }? = nil
    local opened = ui.store(false)
    local snapshot = ui.store(menuService:list() :: actionList.Snapshot)
    local time = ui.store(os.date(TIME_FORMAT))
    local date = ui.store(os.date(DATE_FORMAT))
    local batteries = ui.store(battery.read(lovr.headset))
    local sinceBatteries = 0
    local function live(): boolean
      return context:active() and not gauntlet.dead and not list.dead and not meters.dead
    end
    -- Scales the list's content with it, as a scale handle does. One is its ordinary size.
    local function resize(factor: number): ()
      local surface = list:surface()
      local setSize = surface and surface.setSize
      if surface and setSize then
        local width = list:size()
        setSize(surface, width * factor)
      end
    end
    -- Frames for which the list waits for its content to take a new size before it shows.
    local settling = 0
    -- Lays the list out in a content size. The scale stays.
    local function layOut(size: { read width: number, read height: number }): ()
      local width, height = list:size()
      if width == size.width and height == size.height then
        return
      end
      list:setSize(size.width, size.height)
      settling = SETTLING
    end
    local function showList(value: boolean): ()
      if value ~= listShown then
        listShown = value
        list:setVisible(value)
      end
    end
    local function setOpened(value: boolean): ()
      if not live() then
        return
      end
      if not value then
        detached, summoned, settled, focusing = false, false, false, false
        placed = nil
        list:setPlacementKey(nil)
        resize(1)
        layOut(expanded)
        showList(false)
      end
      opened:set(value)
    end
    local function reachable(): boolean
      return tracked or detached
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
    -- Opens the list away from the wrist at a pose in the workspace frame, or moves it there. A list
    -- that the user tore off stays theirs: it closes and is saved as before.
    local function openListAt(pose: Mat4, head: vector): ()
      if not live() then
        return
      end
      summoned = summoned or not detached
      detached, settled = true, false
      if summoned then
        list:setPlacementKey(nil)
      end
      setOpened(true)
      resize(away.scale)
      layOut(away)
      list:setPose(pose)
      placed = { pose:unpack(true) }
      local x, y, z = pose:mul(-away.width * away.scale / 2, away.height * away.scale / 2, 0)
      local surface = list:surface()
      if surface then
        summoning.stands(surface, if summoned then vector.magnitude(vector.create(x, y, z) - head) else nil)
      end
      list:setOpacity(1)
      showList(settling == 0)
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
    local submenus = actionList.submenus(context, {
      menus = menuService,
      frames = frameService,
      panel = function(): uiHost.Panel?
        return list
      end,
      hasKeys = function(): boolean
        return listShown and focused:focusedSurface() == list:surface()
      end,
      -- A choice from a submenu closes the list, so what it opens can take the list's place.
      close = function(): ()
        setOpened(false)
      end,
    })
    opened:subscribe(function(value: boolean): ()
      if not value then
        submenus.dismiss()
      end
    end)
    ui.mount(
      list,
      view.List {
        snapshot = snapshot,
        submenus = submenus,
        time = time,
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
      local isOpen, isDetached = opened:get() and not summoned, detached and not summoned
      if isOpen ~= savedOpen or isDetached ~= savedDetached then
        savedOpen, savedDetached = isOpen, isDetached
        context:save { open = isOpen, detached = isDetached }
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
        settling = math.max(settling - 1, 0)
        if focusing and listShown then
          local first = actionList.first(list, snapshot:get())
          focusing = not (first and first:focus())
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
        -- A grab tears a list off the wrist, and makes a summoned one stay.
        if placed and opened:get() and moved(list, placed) then
          local surface = list:surface()
          if summoned then
            settled = true
            if surface then
              summoning.stands(surface, nil)
            end
          elseif not detached then
            detached = true
            -- Keyed as it is torn off, so its drop is saved without moving it out of hand.
            list:setPlacementKey(PLACEMENT_KEY)
          end
        end
        local headset = lovr.headset
        -- The desktop simulator's hands keep one pose until the mouse moves them.
        local moving = headset ~= nil and headset.isActive()
        tracked = headset ~= nil
          and presence.update(
            wristDevice,
            headset.isTracked(device),
            { headset.getPose(device) },
            if moving then dt else 0
          )
        if not tracked then
          showGauntlet(false)
          showMeters(false)
          -- A list on the wrist closes with it; a torn-off list stays.
          if not detached and opened:get() then
            setOpened(false)
          end
          if not detached then
            placed = nil
          end
          showList(opened:get() and detached and settling == 0)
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
        showList(opened:get() and settling == 0)
      end,
    })
    cursorOpening.watch(context, context:require(interaction.capability), frameService, {
      open = function(click: cursorOpening.Click): ()
        local head, corner = workspace:pointToFrame(click.head), workspace:pointToFrame(click.point)
        openListAt(summoning.pose(head, corner, away.width * away.scale, away.height * away.scale), head)
      end,
      dismiss = function(): ()
        if summoned and not settled then
          setOpened(false)
        end
      end,
      summon = function(): ()
        local headset = lovr.headset
        if listShown and focused:focusedSurface() == list:surface() then
          setOpened(false)
          return
        elseif not headset or not headset.isTracked 'head' then
          return
        end
        local x, y, z, angle, ax, ay, az = headset.getPose 'head'
        local eyes = lovr.math.newMat4(x, y, z, angle, ax, ay, az)
        local head = workspace:toFrame(eyes)
        -- A list that the user can see stays where it is and takes the keys.
        if not listShown or not summoning.inView(head, vector.create(list:pose():getPosition())) then
          local origin = vector.create(x, y, z)
          local _, _, _, distance = picking.pick(offered:all(), origin, summoning.sight(eyes), math.huge)
          openListAt(summoning.ahead(head, distance), vector.create(head:getPosition()))
        end
        focusing = true
      end,
    })
  end,
}
