-- Session focus and traversal for host panels: each panel that needs keyboard input registers a local target with
-- the focus service, keys reach the focused node or drive traversal, and a controller's thumbstick and face buttons
-- traverse the panel that holds session focus while no ray points at a host panel.

local plugin = require '@lunette-plugin'
local focusContract = require '@lunette-contracts/focus'
local keys = require '@lunette-contracts/keys'
local vocabulary = require '@lunette-contracts/vocabulary'
local records = require './records'
local focus = require './focus'
local motion = require './motion'
local presentation = require './presentation'

local traversal = {}

-- Thumbstick deflection that counts as a direction, and the deflection it must fall below before it counts again.
local STICK_PRESS = 0.6
local STICK_RELEASE = 0.3

export type Traversal = {
  context: plugin.Context,
  service: focusContract.Service,
  env: records.Environment,
  panels: () -> { records.Panel },
  -- Edge state of the controller inputs, per hand.
  stick: { [string]: string? },
  buttons: { [string]: { [string]: boolean } },
  -- A field that was focused when a visibility effect withdrew its panel.
  withdrawn: { [records.Panel]: { nodeId: number, visible: boolean, wantsKeyboard: boolean } },
  -- The keyboard that the user types on, judged by how they last acted on a host panel. The mouse goes with the physical
  -- one, and a controller or a hand with the virtual one, which a text field then asks for.
  typing: focusContract.SourceKind,
}

function traversal.new(
  context: plugin.Context,
  service: focusContract.Service,
  env: records.Environment,
  panels: () -> { records.Panel }
): Traversal
  return {
    context = context,
    service = service,
    env = env,
    panels = panels,
    stick = {},
    buttons = {},
    withdrawn = setmetatable({}, { __mode = 'k' }) :: any,
    typing = 'virtual',
  }
end

-- Records the input method of a press on a host panel.
function traversal.pressed(state: Traversal, method: vocabulary.InteractorKind): ()
  state.typing = if method == 'mouse' then 'physical' else 'virtual'
end

-- Notes that the user types on a physical keyboard, whatever takes the key. A binding can give a field the keys before any
-- key reaches a panel.
function traversal.typed(state: Traversal): ()
  state.typing = 'physical'
end

-- Closes the innermost open overlay opened from the panel, or from an overlay of it.
local function dismiss(state: Traversal, panel: records.Panel): boolean
  local innermost: records.Panel? = nil
  for _, candidate in state.panels() do
    if candidate.overlay and not candidate.dead then
      local opener: records.Panel? = candidate.overlay.opener
      while opener do
        if opener == panel then
          innermost = candidate
          break
        end
        opener = if opener.overlay then opener.overlay.opener else nil
      end
    end
  end
  if innermost and innermost.overlay then
    innermost.overlay.portal.handle:emit 'onDismiss'
    return true
  end
  return false
end

local function actions(state: Traversal): focus.Actions
  return {
    dispatch = state.env.dispatch,
    move = function(node: records.Node): boolean
      return traversal.focusNode(state, node, true)
    end,
    clear = function(node: records.Node): ()
      traversal.blurNode(state, node)
    end,
    dismiss = function(panel: records.Panel): boolean
      return dismiss(state, panel)
    end,
    leave = function(panel: records.Panel): boolean
      local options = panel.options
      local onDismiss = if options then options.onDismiss else nil
      if not onDismiss then
        return false
      end
      state.env.protect(`ui: panel '{panel.name}' dismissal`, onDismiss)
      return true
    end,
  }
end

-- Registers the panel with the focus service, or registers it again when whether it wants the virtual keyboard changed. A
-- node is the one that the panel must still focus then; without one the panel takes keys whatever it focuses. `text` is
-- whether the panel takes them for a text field, whose blur ends the focus.
local function session(
  state: Traversal,
  panel: records.Panel,
  node: records.Node?,
  text: boolean,
  wantsKeyboard: boolean
): focusContract.TargetHandle?
  local current = panel.session
  local function lost(): boolean
    return panel.dead or (node ~= nil and (node.dead or panel.focused ~= node))
  end
  if lost() then
    return nil
  end
  if current and not current.handle.dead and current.wantsKeyboard == wantsKeyboard then
    current.text = text
    return current.handle
  end
  -- Disposal notifies focus listeners synchronously; they can close the panel or acquire replacement focus.
  panel.session = nil
  if current and not current.handle.dead then
    current.handle:destroy()
  end
  if lost() or panel.session ~= nil then
    return nil
  end
  local receiver: focusContract.Receiver = {
    key = function(event: focusContract.KeyEvent): boolean
      state.typing = event.source
      return focus.key(state.env, actions(state), panel, {
        kind = 'key',
        code = event.code,
        modifiers = event.modifiers,
        isRepeat = event.isRepeat,
        source = event.source,
      })
    end,
    text = function(text: string): boolean
      local focused = panel.focused
      if focused and not focused.dead then
        return state.env.dispatch(focused, { kind = 'text', text = text })
      end
      return false
    end,
  }
  local handle = state.service:register(state.context, {
    kind = 'local',
    receiver = receiver,
    keymapSeat = nil,
    wantsKeyboard = wantsKeyboard,
    surface = panel.surface,
  })
  if lost() or panel.session ~= nil or handle.dead then
    if not handle.dead then
      handle:destroy()
    end
    return nil
  end
  panel.session = { handle = handle, text = text, wantsKeyboard = wantsKeyboard }
  return handle
end

-- Whether the panel's target has the virtual keyboard: it wants it, and it holds focus or waits for it.
local function hasKeyboard(state: Traversal, panel: records.Panel): boolean
  local current = panel.session
  return current ~= nil
    and current.wantsKeyboard
    and not current.handle.dead
    and (current.handle.suspended or state.service:focused() == current.handle)
end

-- Focuses a node. A text node takes session focus so typing reaches it; a pointer node becomes the panel's focused
-- node without it, and does not take focus from a focused text node in its panel. A text node wants the virtual keyboard
-- when the user types on it, and keeps one that it already has.
function traversal.focusNode(state: Traversal, node: records.Node, visible: boolean): boolean
  local panel = node.panel
  if not motion.shown(panel) or node.dead then
    return false
  end
  local kept = panel.focused == node and hasKeyboard(state, panel)
  local policy = focus.policy(state.env, node)
  if policy == 'none' or panel.dead or node.dead then
    return false
  end
  local current = panel.focused
  if
    policy == 'pointer'
    and not visible
    and current
    and current ~= node
    and focus.policy(state.env, current) == 'text'
  then
    return false
  end
  local text = policy == 'text'
  local wantsKeyboard = text and (kept or state.typing == 'virtual')
  state.withdrawn[panel] = nil
  focus.set(panel, node, visible)
  if panel.dead or node.dead or panel.focused ~= node then
    return false
  end
  if text or visible then
    local handle = session(state, panel, node, text, wantsKeyboard)
    if not handle then
      return false
    end
    local accepted = handle:focus()
    local currentSession = panel.session
    return accepted
      and not panel.dead
      and not node.dead
      and panel.focused == node
      and not handle.dead
      and currentSession ~= nil
      and currentSession.handle == handle
  end
  return true
end

function traversal.blurNode(state: Traversal, node: records.Node): ()
  local panel = node.panel
  if panel.focused == node then
    focus.set(panel, nil, false)
    local current = panel.session
    if current and current.text and not current.handle.dead then
      current.handle:blur()
    end
  end
end

-- Gives a panel session focus because the mouse moved onto its content, and answers whether it has focus then. A panel
-- and the overlays opened from it are one panel to the user, so focus stays with whichever of them has it. A field that
-- the mouse left takes up where it was; otherwise the panel takes keys for traversal, without the virtual keyboard.
function traversal.follow(state: Traversal, panel: records.Panel): boolean
  local panels = state.panels()
  if
    panel.passive
    or panel.locked
    or panel.closing
    or not motion.shown(panel)
    or presentation.blocked(panel, panels)
  then
    return false
  end
  local owner = presentation.owner(panel)
  local focused = state.service:focused()
  local waiting: focusContract.TargetHandle? = nil
  for _, member in panels do
    local current = member.session
    local held: focusContract.TargetHandle? = if current then current.handle else nil
    if held and not held.dead and presentation.owner(member) == owner then
      if held == focused then
        return true
      elseif held.suspended and (waiting == nil or member == panel) then
        waiting = held
      end
    end
  end
  if waiting then
    return waiting:follow()
  end
  local saved = state.withdrawn[panel]
  local node = if saved then panel.nodes[saved.nodeId] else nil
  state.withdrawn[panel] = nil
  if saved and node and not node.dead and focus.policy(state.env, node) == 'text' then
    focus.set(panel, node, saved.visible)
    local handle = session(state, panel, node, true, saved.wantsKeyboard)
    return handle ~= nil and handle:follow()
  end
  local handle = session(state, panel, nil, false, false)
  return handle ~= nil and handle:follow()
end

-- Gives a panel the keys at its owner's request, for traversal and for backing out, and answers whether it has them.
function traversal.takeKeys(state: Traversal, panel: records.Panel): boolean
  if panel.dead or panel.closing or not motion.shown(panel) then
    return false
  end
  local handle = session(state, panel, nil, false, false)
  return handle ~= nil and handle:focus()
end

-- Ends the focus of a panel that no longer shows.
function traversal.withdraw(state: Traversal, panel: records.Panel, remember: boolean?): ()
  local node = panel.focused
  if node then
    local current = panel.session
    if remember and current and current.text and focus.policy(state.env, node) == 'text' then
      state.withdrawn[panel] = {
        nodeId = node.id,
        visible = node.host.focusVisible,
        wantsKeyboard = current.wantsKeyboard,
      }
    end
    traversal.blurNode(state, node)
  end
  local current = panel.session
  if current and not current.handle.dead then
    current.handle:blur()
  end
end

-- The panel whose target holds session focus, if a host panel holds it.
function traversal.active(state: Traversal): records.Panel?
  local focused = state.service:focused()
  if not focused then
    return nil
  end
  for _, panel in state.panels() do
    if panel.session and panel.session.handle == focused then
      return panel
    end
  end
  return nil
end

-- Delivers a traversal key to the panel holding session focus.
function traversal.key(
  state: Traversal,
  code: number,
  source: 'controller' | 'physical' | 'virtual',
  modifiers: { string }?
): boolean
  local panel = traversal.active(state)
  if not panel then
    return false
  end
  state.typing = if source == 'physical' then 'physical' else 'virtual'
  return focus.key(state.env, actions(state), panel, {
    kind = 'key',
    code = code,
    modifiers = modifiers or {},
    isRepeat = false,
    source = source,
  })
end

-- Moves session focus to the next panel that has a focusable node, focusing its first node visibly.
function traversal.nextPanel(state: Traversal): boolean
  local panels: { records.Panel } = {}
  for _, panel in state.panels() do
    if motion.shown(panel) and not panel.dead and panel.overlay == nil and #focus.order(state.env, panel) > 0 then
      table.insert(panels, panel)
    end
  end
  if #panels == 0 then
    return false
  end
  local current = traversal.active(state)
  local index = if current then table.find(panels, current) else nil
  local next = panels[if index then index % #panels + 1 else 1]
  local target = next.focused or focus.step(state.env, next, 1)
  if target then
    return traversal.focusNode(state, target, true)
  end
  return false
end

local function stickDirection(x: number, y: number): string?
  if math.max(math.abs(x), math.abs(y)) < STICK_PRESS then
    return nil
  end
  if math.abs(x) > math.abs(y) then
    return if x > 0 then 'right' else 'left'
  end
  return if y > 0 then 'up' else 'down'
end

local DIRECTION_CODES: { [string]: number } = {
  up = keys.CODES.up,
  down = keys.CODES.down,
  left = keys.CODES.left,
  right = keys.CODES.right,
}

-- What controller traversal reads beside the thumbstick: each hand's face buttons by role, through the laser's
-- mapping, whether each traversal binding applies, and whether a hand is free to traverse: its ray points at no surface
-- and no ray drives a session.
export type Controllers = {
  read face: (hand: 'left' | 'right', role: 'lower' | 'upper') -> boolean,
  read applies: (binding: string) -> boolean,
  read free: (hand: 'left' | 'right') -> boolean,
}

-- The face-button role that activates and the one that dismisses, with the binding each belongs to.
local FACES: { { role: 'lower' | 'upper', code: number, binding: string } } = {
  { role = 'lower', code = keys.CODES.enter, binding = 'activate' },
  { role = 'upper', code = keys.CODES.escape, binding = 'dismiss' },
}

-- Reads each controller's thumbstick and face buttons. A hand traverses only while a host panel holds session focus,
-- its ray points at no surface, and no ray drives a session, so traversal never takes the thumbstick or a face button
-- from pointing, scrolling, or a manipulation.
function traversal.controllers(state: Traversal, controllers: Controllers): ()
  local headset = lovr.headset
  if not headset or not headset.getAxis or not headset.isDown then
    return
  end
  local active = traversal.active(state)
  local hands: { 'left' | 'right' } = { 'left', 'right' }
  for _, hand in hands do
    local device: Device = if hand == 'left' then 'hand/left' else 'hand/right'
    local buttons = state.buttons[hand] or {}
    state.buttons[hand] = buttons
    local tracked = headset.isTracked(device)
    local x, y = 0, 0
    if tracked then
      x, y = headset.getAxis(device, 'thumbstick')
    end
    local direction = stickDirection(x or 0, y or 0)
    local previous = state.stick[hand]
    local free = active and controllers.free(hand)
    if direction and direction ~= previous then
      state.stick[hand] = direction
      if free and controllers.applies 'move-focus' then
        traversal.key(state, DIRECTION_CODES[direction], 'controller')
      end
    elseif not direction and math.max(math.abs(x or 0), math.abs(y or 0)) < STICK_RELEASE then
      state.stick[hand] = nil
    end
    for _, face in FACES do
      local down = tracked and controllers.face(hand, face.role)
      if down and not buttons[face.role] and free and controllers.applies(face.binding) then
        traversal.key(state, face.code, 'controller')
      end
      buttons[face.role] = down
    end
  end
end

-- Ends a panel's registration with the focus service.
function traversal.release(panel: records.Panel): ()
  local current = panel.session
  panel.session = nil
  if current and not current.handle.dead then
    -- The focus service tells its listeners of a blur, and of no end.
    current.handle:blur()
    current.handle:destroy()
  end
end

return traversal
