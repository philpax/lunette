-- The menu control a titled panel shows in its header while a menu provider runs: a button that opens the panel's
-- context menu, which lists the panel actions that plugins contribute through the menu contract. The menu acts on the
-- panel that the header stands for, so an attached panel, such as a window's titlebar, lists the actions of the surface
-- it is attached to.

local uiHost = require '@lunette-contracts/ui-host'
local menu = require '@lunette-contracts/menu'
local vocabulary = require '@lunette-contracts/vocabulary'
local icons = require './icons'

local element = uiHost.element

local contextMenu = {}

-- The live menu service, or nil while no menu provider runs.
export type Menus = () -> menu.Service?

-- The surface whose actions the menu lists: the surface that an attached panel directs its grab to, or the panel's own.
local function subject(own: vocabulary.Surface?): vocabulary.Surface?
  if own == nil then
    return nil
  end
  local redirect = own.grabTarget
  local target = if redirect then redirect(own) else nil
  return target or own
end

local function row(descriptor: menu.PanelDescriptor, invoke: (menu.PanelDescriptor) -> ()): uiHost.Element
  local reason = descriptor.disabledReason
  return element('lunette/menu-item', {
    key = uiHost.keyOf(descriptor.id),
    disabled = not descriptor.enabled,
    disabledReason = reason,
    onActivate = function()
      invoke(descriptor)
    end,
    element('lunette/text', { key = 'label', text = descriptor.label, style = 'body', wrap = false }),
    if reason
      then element('lunette/text', { key = 'reason', text = reason, style = 'caption', color = 'muted', wrap = false })
      else nil,
  })
end

-- Draws the menu control and, while it is open, the context menu. The open state is the panel's own unless the caller
-- controls it through `menuOpen`, and `onMenuOpenChange` hears each change either way.
function contextMenu.control(
  props: uiHost.Props,
  state: { read [string]: any },
  act: uiHost.Actions,
  menus: Menus
): uiHost.Child
  if props.menuControl == false or menus() == nil then
    return nil
  end
  local controlled = props.menuOpen ~= nil
  local open = if controlled then props.menuOpen == true else state.menuOpen == true

  local function setOpen(value: boolean): ()
    if not controlled then
      act.setState { menuOpen = value }
    end
    act.emit('onMenuOpenChange', value)
  end

  -- A row whose action changed since the menu listed it applies nothing, so the menu lists the actions again and stays
  -- open. Any other answer closes it; the menu service reports an action that raised.
  local function invoke(descriptor: menu.PanelDescriptor): ()
    local service = menus()
    local surface = subject(act.surface())
    local result = if service and surface then service:invokePanel(descriptor.id, surface, descriptor.token) else nil
    if result and result.kind == 'unavailable' then
      act.setState(function(current: { read [string]: any }): { [string]: any }
        return { menuRevision = (current.menuRevision or 0) + 1 }
      end)
    else
      setOpen(false)
    end
  end

  local popup: uiHost.Element? = nil
  if open then
    local service = menus()
    local surface = subject(act.surface())
    local listed = if service and surface and not surface.dead then service:listPanel(surface) else {}
    local rows: { uiHost.Element } = {}
    local group: string? = nil
    for _, descriptor in listed do
      if group ~= nil and descriptor.group ~= group then
        rows[#rows + 1] = element('lunette/separator', { key = 'after-' .. uiHost.keyOf(group) })
      end
      group = descriptor.group
      rows[#rows + 1] = row(descriptor, invoke)
    end
    if #rows == 0 then
      rows[1] = element('lunette/text', { key = 'empty', text = 'No actions', style = 'caption', color = 'muted' })
    end
    popup = element('lunette/portal', {
      key = 'popup',
      placement = 'below',
      handoff = true,
      -- The menu is parented to the panel, as the Settings popup is, so a bend does not move the row under the hand.
      sticky = true,
      onDismiss = function()
        setOpen(false)
      end,
      element('lunette/menu', { rows }),
    })
  end

  return element('lunette/row', {
    key = 'menu',
    align = 'center',
    element('lunette/button', {
      key = 'control',
      label = 'Menu',
      icon = icons.menu,
      active = open,
      variant = 'band',
      onActivate = function()
        setOpen(not open)
      end,
    }),
    popup,
  })
end

return contextMenu
