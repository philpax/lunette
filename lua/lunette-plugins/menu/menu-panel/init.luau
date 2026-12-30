-- Shows the registered menu actions on a panel that stays where it is put, for the mouse and the keyboard, which have no
-- wrist to open the wrist menu on. It is open until the user closes it. The menu binding opens it, gives it keyboard
-- focus, and brings it in front of a user who looks elsewhere. See README.md.

local plugin = require '@lunette-plugin'
local bindings = require '@lunette-contracts/bindings'
local focus = require '@lunette-contracts/focus'
local frame = require '@lunette-contracts/frame'
local menu = require '@lunette-contracts/menu'
local uiComponents = require '@lunette-contracts/ui-components'
local uiHost = require '@lunette-contracts/ui-host'
local registrations = require '@lunette-plugins/input/binding-registrations'
local actionList = require '@lunette-plugins/menu/action-list'
local toggle = require '@lunette-plugins/menu/toggle'
local workspaceFrame = require '@lunette-plugins/session/workspace-frame-follower'
local ui = require '@lunette-plugins/ui/react'
local config = require '@self/config'

export type Config = config.Config
export type Settings = config.Settings

-- The panel's name, which placement memory and the properties store remember it by.
local NAME = 'desktop/menu-panel'

-- Metres ahead of the head, and below eye level, at which the menu binding places a panel that is out of view.
local FRONT_DISTANCE = 0.6
local FRONT_DROP = 0.1
-- The widest angle to either side of the head's heading at which the panel is in view, and the farthest that its rows can
-- be read.
local VIEW_ANGLE = math.rad(60)
local VIEW_DISTANCE = 2

local levelled: (Mat4) -> vector
local inView: (Mat4, Mat4) -> boolean
local inFront: (Mat4) -> Mat4

type PanelProps = {
  read snapshot: ui.Store<actionList.Snapshot>,
  read width: number,
  read height: number,
  read invoke: (menu.Descriptor) -> (),
  read submenus: actionList.Submenus,
  read close: () -> (),
}

local MenuPanel = ui.component('MenuPanel', function(props: PanelProps): ui.Child
  local c = ui.useComponents()
  return c.Panel {
    width = props.width,
    height = props.height,
    title = 'Menu',
    onClose = props.close,
    actionList.List { snapshot = props.snapshot, invoke = props.invoke, submenus = props.submenus },
  }
end)

local function init(context: plugin.Context, settings: Settings): ()
  local host: uiHost.Service = context:require(uiHost.capability)
  local components: uiComponents.Service = context:require(uiComponents.capability)
  local menus: menu.Service = context:require(menu.capability)
  local frames: frame.Service = context:require(frame.capability)
  local focused: focus.Service = context:require(focus.capability)
  local workspace = workspaceFrame.follow(context, NAME .. '/workspace-frame')

  local snapshot = ui.store(menus:list() :: actionList.Snapshot)
  local panel: uiHost.Panel? = nil
  -- Set from the menu binding until the panel takes keyboard focus.
  local summoned = false
  local control: toggle.Toggle
  local submenus = actionList.submenus(context, {
    menus = menus,
    frames = frames,
    panel = function(): uiHost.Panel?
      return panel
    end,
    -- A choice from a submenu closes the panel, so what it opens can take the panel's place.
    close = function(): ()
      control:set(false)
    end,
  })

  -- The toggle opens the panel before it registers its own action, so the panel hears of changes from the start.
  menus:onChanged(context, {
    run = function(): ()
      if panel then
        snapshot:set(menus:list())
      end
    end,
  })

  control = toggle.attach(context, menus, {
    id = NAME,
    label = 'Menu panel',
    group = 'Session',
    visible = settings.visible,
    show = function(_requested: boolean): ()
      snapshot:set(menus:list())
      local made = host:newPanel(context, {
        name = NAME,
        width = settings.width,
        height = settings.height,
        size = 'content',
        opens = { distance = settings.distance, drop = settings.drop, side = settings.side },
        -- It holds the action that brings hidden panels back.
        essential = true,
        -- The mouse passes over it on the way to a window.
        passive = true,
      })
      ui.mount(
        made,
        MenuPanel {
          snapshot = snapshot,
          submenus = submenus,
          width = settings.width,
          height = settings.height,
          invoke = function(descriptor: menu.Descriptor): ()
            -- Failed results are already reported by the broker; unavailable registrations are inert.
            menus:invoke(descriptor.id, descriptor.token)
          end,
          close = function(): ()
            control:set(false)
          end,
        },
        { components = components, owner = context }
      )
      panel = made
    end,
    hide = function(): ()
      local current = panel
      panel, summoned = nil, false
      submenus.dismiss()
      if current then
        current:destroy()
      end
    end,
  })

  registrations.connect(context, NAME .. '/bindings', {
    {
      name = 'summon',
      title = 'Open the menu',
      description = 'Opens the menu panel with keyboard focus on its first action, in front of a user who looks '
        .. 'elsewhere, and closes it while it has keyboard focus.',
      context = 'always',
      keyboardMouse = { inputs = { { kind = 'key', controls = { 'm' }, modifiers = { 'lunette' } } } },
      run = function(_press: bindings.Press): ()
        local current = panel
        local holder = focused:focusedSurface()
        if current and holder and holder == current:surface() then
          control:set(false)
          return
        end
        control:set(true)
        summoned = true
      end,
    },
  })

  -- The host has placed the panel, and placement memory has moved it, once its rows exist and this runs.
  frames:onUpdate(context, {
    phase = 'scene',
    order = 1,
    run = function(_dt: number): ()
      local current = panel
      if not summoned or not current then
        return
      end
      local node = actionList.first(current, snapshot:get())
      if not node then
        return
      end
      local headset = lovr.headset
      if headset and headset.isTracked 'head' then
        local x, y, z, angle, ax, ay, az = headset.getPose 'head'
        local head = workspace:toFrame(lovr.math.newMat4(x, y, z, angle, ax, ay, az))
        if not inView(head, current:pose()) then
          current:setPose(inFront(head))
        end
      end
      summoned = not node:focus()
    end,
  })
end

-- The head's heading, level in the workspace frame.
levelled = function(head: Mat4): vector
  local x, _, z = head:mul(0, 0, -1, 0)
  local heading = vector.create(x, 0, z)
  return if vector.magnitude(heading) < 1e-6 then vector.create(0, 0, -1) else vector.normalize(heading)
end

inView = function(head: Mat4, pose: Mat4): boolean
  local toward = vector.create(pose:getPosition()) - vector.create(head:getPosition())
  local across = vector.create(toward.x, 0, toward.z)
  return vector.magnitude(toward) <= VIEW_DISTANCE
    and vector.magnitude(across) > 1e-6
    and vector.angle(across, levelled(head)) <= VIEW_ANGLE
end

-- A pose ahead of the head along its heading, upright and turned to face the head.
inFront = function(head: Mat4): Mat4
  local heading = levelled(head)
  local at = vector.create(head:getPosition()) + heading * FRONT_DISTANCE - vector.create(0, FRONT_DROP, 0)
  return lovr.math.newMat4():translate(at):rotate(math.atan2(-heading.x, -heading.z), 0, 1, 0)
end

return plugin.consumer<<Config, Settings>> {
  name = NAME,
  schema = config.schema,
  requires = {
    focus.capability,
    frame.capability,
    menu.capability,
    uiHost.capability,
    uiComponents.capability,
  },
  init = init,
}
