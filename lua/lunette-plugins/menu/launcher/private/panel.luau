-- The launcher as a panel of its own, which its binding opens at the mouse cursor with the keys in its text field, or
-- ahead of the head where there is no cursor in view. It is there for one choice: choosing an application, Escape, a
-- press elsewhere, and the binding again each close it.
local plugin = require '@lunette-plugin'
local bindings = require '@lunette-contracts/bindings'
local frame = require '@lunette-contracts/frame'
local interaction = require '@lunette-contracts/interaction'
local menu = require '@lunette-contracts/menu'
local surfaces = require '@lunette-contracts/surfaces'
local uiComponents = require '@lunette-contracts/ui-components'
local uiHost = require '@lunette-contracts/ui-host'
local picking = require '@lunette-plugins/interaction/picking'
local registrations = require '@lunette-plugins/input/binding-registrations'
local actionList = require '@lunette-plugins/menu/action-list'
local summoning = require '@lunette-plugins/menu/summoning'
local workspaceFrame = require '@lunette-plugins/session/workspace-frame-follower'
local ui = require '@lunette-plugins/ui/react'

local panel = {}

-- The content size in metres at a scale of one, and the scale, which are those of the menu's list away from the wrist.
local WIDTH, HEIGHT, SCALE = 0.42, 0.6, 1.25
-- How far ahead of the head a terminal opens where there is no cursor in view, in metres. An application's window is
-- several times larger than the list, so it stands farther away.
local WINDOW_AHEAD = 2

type ViewProps = {
  read rows: { actionList.ItemRow },
  read query: ui.WritableStore<string>,
  read field: uiHost.Ref,
  read choose: (menu.ItemDescriptor) -> (),
  read close: () -> (),
}

local View = ui.component('Launcher', function(props: ViewProps): ui.Child
  local c = ui.useComponents()
  local scroll: uiHost.Ref = ui.useRef({ current = nil :: uiHost.Node? }).current
  local faces = ui.useRef({} :: { [number]: uiHost.Ref }).current
  return c.Panel {
    -- A zero height lets the list fill the panel, whatever size it is given.
    height = 0,
    title = 'Applications',
    onClose = props.close,
    c.Column {
      grow = 1,
      height = 0,
      padding = 'sm',
      actionList.Search {
        rows = props.rows,
        query = props.query,
        field = props.field,
        scroll = scroll,
        face = function(index: number): uiHost.Ref
          local ref: uiHost.Ref = faces[index] or { current = nil }
          faces[index] = ref
          return ref
        end,
        choose = props.choose,
        cancel = props.close,
      },
    },
  }
end)

-- Opens the panel for the menu action whose items it lists. `openTerminal` takes the place where the panel would open.
function panel.attach(context: plugin.Context, action: string, openTerminal: (Mat4?) -> ()): ()
  local host: uiHost.Service = context:require(uiHost.capability)
  local components: uiComponents.Service = context:require(uiComponents.capability)
  local menus: menu.Service = context:require(menu.capability)
  local frames: frame.Service = context:require(frame.capability)
  local pointing: interaction.Service = context:require(interaction.capability)
  local offered: surfaces.Service = context:require(surfaces.capability)
  local workspace = workspaceFrame.follow(context, action .. '/workspace-frame')
  local depth = summoning.depth()
  local query = ui.store ''
  local field: uiHost.Ref = { current = nil }
  local shown: uiHost.Panel? = nil
  local typing: actionList.Typing

  local function close(): ()
    local current = shown
    shown = nil
    typing.forget()
    query:set ''
    if current and not current.dead then
      current:destroy()
    end
  end

  -- Where the panel opens, in the workspace frame, and how far from the head its corner is when that is the cursor. A
  -- window, whose size is not known yet, has its centre at the cursor instead.
  local function place(window: boolean?): (Mat4?, number?)
    local headset = lovr.headset
    if not headset or not headset.isTracked 'head' then
      return nil, nil
    end
    local x, y, z, angle, ax, ay, az = headset.getPose 'head'
    local eyes = lovr.math.newMat4(x, y, z, angle, ax, ay, az)
    local aim = pointing:aimOf 'mouse'
    if aim and summoning.inView(eyes, aim.origin + aim.direction) then
      local along = depth.at(aim.depth)
      local head, corner =
        workspace:pointToFrame(aim.origin), workspace:pointToFrame(aim.origin + aim.direction * along)
      if window then
        return summoning.pose(head, corner, 0, 0), along
      end
      return summoning.pose(head, corner, WIDTH * SCALE, HEIGHT * SCALE), along
    end
    local _, _, _, clear = picking.pick(offered:all(), vector.create(x, y, z), summoning.sight(eyes), math.huge)
    return summoning.ahead(workspace:toFrame(eyes), clear, if window then WINDOW_AHEAD else nil), nil
  end

  local function open(): ()
    local pose, along = place()
    if not pose then
      return
    end
    local made = host:newPanel(context, {
      name = action,
      workspaceExcluded = true,
      width = WIDTH,
      height = HEIGHT,
      pose = pose,
      grabbable = true,
      essential = true,
      -- The mouse passes over it without taking the keys from its field.
      passive = true,
    })
    made:setPlacementKey(nil)
    shown = made
    local surface = made:surface()
    if surface then
      local setSize = surface.setSize
      if setSize then
        setSize(surface, WIDTH * SCALE)
      end
      summoning.stands(surface, along)
    end
    ui.mount(
      made,
      View {
        rows = actionList.itemRows(menus:listItems(action)),
        query = query,
        field = field,
        choose = function(item: menu.ItemDescriptor): ()
          -- A failed item is already reported by the broker.
          menus:invokeItem(item, { pose = lovr.math.newMat4(made:pose()), close = close })
        end,
        close = close,
      },
      { components = components, owner = context }
    )
    typing.focus()
  end

  typing = actionList.typing(context, {
    frames = frames,
    query = query,
    takes = function(): boolean
      return shown ~= nil
    end,
    field = function(): uiHost.Node?
      local node = field.current
      return if shown and node and not node.dead then node else nil
    end,
    begin = function(): () end,
  })

  -- Whether a surface is the panel or stands over it, as its Settings popup does.
  local function belongs(surface: interaction.Surface?): boolean
    local own = if shown then shown:surface() else nil
    local at = surface
    while at do
      local owner = if at.grabTarget then at.grabTarget(at) else nil
      if at == own or owner == own then
        return own ~= nil
      end
      at = at.above
    end
    return false
  end
  pointing:onPress(context, {
    run = function(surface: interaction.Surface?): ()
      if shown and not belongs(surface) then
        close()
      end
    end,
  })
  frames:onMouse(context, {
    run = function(event: frame.HostMouseEvent): ()
      if event.kind == 'wheel' and pointing:under 'mouse' == nil then
        depth.moved()
      end
    end,
  })
  frames:onUpdate(context, {
    phase = 'scene',
    run = function(_dt: number): ()
      local under = pointing:under 'mouse'
      depth.over(if under then under.panel else nil)
    end,
  })

  registrations.connect(context, action .. '/bindings', {
    {
      name = 'open',
      title = 'Search applications',
      description = 'Opens the launcher at the mouse cursor with the keys in its text field, or closes it.',
      context = 'always',
      keyboardMouse = { inputs = { { kind = 'key', controls = { 'd' }, modifiers = { 'lunette' } } } },
      run = function(_press: bindings.Press): ()
        if shown then
          close()
        else
          open()
        end
      end,
    },
    {
      name = 'terminal',
      title = 'Open a terminal',
      description = 'Opens a terminal at the mouse cursor, or ahead of the head when the cursor is out of view.',
      context = 'always',
      keyboardMouse = {
        label = 'Super+Enter',
        inputs = { { kind = 'key', controls = { 'return', 'kpenter' }, modifiers = { 'lunette' } } },
      },
      run = function(_press: bindings.Press): ()
        close()
        openTerminal((place(true)))
      end,
    },
  })
end

return panel
