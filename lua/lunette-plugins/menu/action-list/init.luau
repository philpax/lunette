-- The registered menu actions as a list to press: a heading for each group, and a row for each action. An action
-- with a submenu opens it in a flyout to the right of the menu.
local ui = require '@lunette-plugins/ui/react'
local plugin = require '@lunette-plugin'
local menu = require '@lunette-contracts/menu'
local frame = require '@lunette-contracts/frame'
local keys = require '@lunette-contracts/keys'
local uiHost = require '@lunette-contracts/ui-host'
local rows = require '@self/private/rows'
local flyout = require '@self/private/flyout'

local actionList = {}

export type Snapshot = rows.Snapshot

export type Opened = {
  -- The action whose submenu is open.
  read action: string,
  read rows: { rows.ItemRow },
  read width: number,
  read height: number,
}

-- The submenu of one list: which is open, and what its rows and items do.
export type Submenus = {
  read opened: ui.Store<Opened?>,
  -- What the user has typed to filter the open submenu.
  read query: ui.WritableStore<string>,
  -- The submenu's text field, once it shows. It takes the keys then if the user has begun to type.
  read field: (uiHost.Ref) -> (),
  read press: (menu.Descriptor) -> (),
  read dismiss: () -> (),
  read choose: (menu.ItemDescriptor) -> (),
  -- The list answers where the pointers are on its rows and its submenu.
  read watch: (() -> flyout.Pointing) -> (),
}

export type SubmenuOptions = {
  read menus: menu.Service,
  read frames: frame.Service,
  -- The panel that shows the list, or nil while there is none.
  read panel: () -> uiHost.Panel?,
  -- Closes the menu, as an item that is chosen from it may.
  read close: () -> (),
  -- Whether the menu has the keys, so that typing opens its first submenu.
  read hasKeys: () -> boolean,
}

export type Props = {
  read snapshot: ui.Store<Snapshot>,
  read invoke: (menu.Descriptor) -> (),
  read submenus: Submenus,
}

-- The flyout's width as a share of the menu's.
local FLYOUT_WIDTH = 0.8
-- Metres of each row of a submenu, headings included, because the scroll view materialises rows of one height.
local ITEM_HEIGHT = 0.038

function actionList.submenus(context: plugin.Context, options: SubmenuOptions): Submenus
  local opened = ui.store(nil :: Opened?)
  local state = flyout.closed
  local shown: string? = nil
  local probe: (() -> flyout.Pointing)? = nil
  local query = ui.store ''
  local field: uiHost.Ref? = nil
  -- Set while what the user types waits for the field to show.
  local waiting = false

  local function apply(nextState: flyout.State): ()
    state = nextState
    local id = nextState.open
    if id == shown then
      return
    end
    shown = id
    field = nil
    if not id then
      waiting = false
      query:set ''
    end
    local panel = options.panel()
    if not id or not panel or panel.dead then
      opened:set(nil)
      return
    end
    local width, height = panel:size()
    opened:set {
      action = id,
      rows = rows.items(options.menus:listItems(id)),
      width = width * FLYOUT_WIDTH,
      height = height,
    }
  end

  local function fieldNode(): uiHost.Node?
    local node = if field then field.current else nil
    return if node and not node.dead then node else nil
  end

  -- The first action with a submenu, which typing into the menu opens.
  local function first(): string?
    for _, descriptor in options.menus:list() do
      if descriptor.submenu and descriptor.enabled then
        return descriptor.id
      end
    end
    return nil
  end

  -- Typing goes to the open submenu's field, whatever had the keys, or opens the submenu of a menu that has them. Both
  -- handlers run just before the keys are delivered, so the key that begins it reaches the field too.
  options.frames:onKey(context, {
    phase = 'delivery',
    order = -100,
    run = function(event: frame.HostKeyEvent): boolean?
      if #event.key ~= 1 or event.isRepeat or keys.commandChord(event.modifiers) then
        return nil
      end
      local node = fieldNode()
      if shown and node then
        if node.state.focused ~= true then
          node:focus()
        end
      elseif shown or options.hasKeys() then
        local id = shown or first()
        if id then
          waiting = true
          apply(flyout.press(id))
        end
      end
      return nil
    end,
  })
  options.frames:onText(context, {
    phase = 'delivery',
    order = -100,
    run = function(event: frame.HostTextEvent): boolean?
      if not waiting then
        return nil
      end
      query:set(query:get() .. event.text)
      return true
    end,
  })

  options.frames:onUpdate(context, {
    phase = 'scene',
    order = 2,
    run = function(dt: number): ()
      local node = if waiting then fieldNode() else nil
      if node and node:focus() then
        waiting = false
      end
      if probe then
        apply(flyout.step(state, probe(), dt))
      end
    end,
  })

  return table.freeze {
    opened = opened,
    query = query,
    field = function(ref: uiHost.Ref): ()
      field = ref
    end,
    press = function(descriptor: menu.Descriptor): ()
      apply(flyout.press(descriptor.id))
    end,
    dismiss = function(): ()
      apply(flyout.dismiss(state))
    end,
    choose = function(item: menu.ItemDescriptor): ()
      local panel = options.panel()
      if not panel or panel.dead or not shown then
        return
      end
      local pose = lovr.math.newMat4(panel:pose())
      apply(flyout.dismiss(state))
      -- A failed item is already reported by the broker.
      options.menus:invokeItem(item, { pose = pose, close = options.close })
    end,
    watch = function(answer: () -> flyout.Pointing): ()
      probe = answer
    end,
  }
end

local function hovered(ref: uiHost.Ref): boolean
  local node = ref.current
  if not node or node.dead then
    return false
  end
  local face = node:descendant 'face'
  return face ~= nil and face.state.hovered == true
end

local function newRef(): uiHost.Ref
  return { current = nil :: uiHost.Node? }
end

local function refFor(refs: { [any]: uiHost.Ref }, key: any): uiHost.Ref
  local ref: uiHost.Ref = refs[key] or newRef()
  refs[key] = ref
  return ref
end

-- Scrolls when it is longer than the space its panel gives it, so it sits directly in a panel of a fixed height.
actionList.List = ui.component('MenuActionList', function(props: Props): ui.Child
  local c = ui.useComponents()
  local list = rows.rows(ui.useStore(props.snapshot))
  local submenus = props.submenus
  local opened: Opened? = ui.useStore(submenus.opened)
  local faces = ui.useRef({} :: { [any]: uiHost.Ref }).current
  local itemFaces = ui.useRef({} :: { [any]: uiHost.Ref }).current
  local scroll = ui.useRef(newRef()).current
  local field = ui.useRef(newRef()).current
  local query = ui.useStore(submenus.query)

  submenus.watch(function(): flyout.Pointing
    local row: string? = nil
    local elsewhere = false
    for _, entry in list do
      if entry.kind == 'action' and hovered(refFor(faces, entry.key)) then
        if entry.descriptor.submenu and entry.descriptor.enabled then
          row = entry.descriptor.id
        else
          elsewhere = true
        end
      end
    end
    local view = scroll.current
    local inside = view ~= nil and not view.dead and view.state.hovered == true
    for _, ref in itemFaces do
      inside = inside or hovered(ref)
    end
    -- A submenu that the user types into stays, wherever the pointers are.
    local typing = field.current
    inside = inside or query ~= '' or (typing ~= nil and not typing.dead and typing.state.focused == true)
    return { row = row, inside = inside, elsewhere = elsewhere }
  end)

  local function submenu(shown: Opened): uiHost.Element
    submenus.field(field)
    local found = rows.matching(shown.rows, query)
    local top = found[1]
    return uiHost.element('lunette/portal', {
      key = 'submenu',
      placement = 'beside',
      -- The submenu stays where it opened while the pointer is on it, whatever the list beneath it does.
      sticky = true,
      onDismiss = submenus.dismiss,
      c.Panel {
        width = shown.width,
        height = shown.height,
        padding = 'sm',
        gap = 'sm',
        c.TextField {
          key = 'filter',
          ref = field,
          value = query,
          placeholder = 'Type to search',
          onChange = function(text: string): ()
            submenus.query:set(text)
            local view = scroll.current
            if view and not view.dead then
              view:scrollTo(0)
            end
          end,
          onSubmit = function(_text: string): ()
            if query ~= '' and top and top.kind == 'item' then
              submenus.choose(top.item)
            end
          end,
          onCancel = function(_text: string): ()
            submenus.dismiss()
          end,
        },
        if #found == 0
          then c.Text { key = 'nothing', text = 'Nothing matches.', style = 'caption', color = 'muted' }
          else nil,
        c.ScrollView {
          key = 'items',
          ref = scroll,
          grow = 1,
          count = #found,
          rowHeight = ITEM_HEIGHT,
          renderItem = function(index: number): uiHost.Child
            local entry = found[index]
            if entry.kind == 'group' then
              -- Every row has one height, so a heading stands at the foot of its row, next to what it heads.
              return c.Column {
                key = entry.key,
                height = ITEM_HEIGHT,
                justify = 'end',
                c.Text { key = 'heading', text = string.upper(entry.title), style = 'section', color = 'muted' },
              }
            end
            local item = entry.item
            return c.ListRow {
              key = entry.key,
              ref = refFor(itemFaces, index),
              title = entry.title,
              -- What Enter chooses.
              selected = query ~= '' and index == 1,
              onActivate = function(): ()
                submenus.choose(item)
              end,
            }
          end,
        },
      },
    })
  end

  return c.ScrollView {
    grow = 1,
    c.Column {
      padding = 'md',
      if #list == 0
        then c.Text { key = 'empty', text = 'No actions are registered.', style = 'caption', color = 'muted' }
        else c.List {
          key = 'actions',
          ui.map(list, function(row: rows.Row): ui.Child
            if row.kind == 'group' then
              return c.Text {
                key = row.key,
                text = string.upper(row.title),
                style = 'section',
                color = 'muted',
              }
            end
            local descriptor = row.descriptor
            local open = opened ~= nil and opened.action == descriptor.id
            local face = c.ListRow {
              key = if descriptor.submenu then nil else row.key,
              ref = refFor(faces, row.key),
              title = row.title,
              trailing = row.trailing,
              selected = descriptor.selected or open,
              disabledReason = descriptor.disabledReason,
              onActivate = if descriptor.enabled
                then function(): ()
                  if descriptor.submenu then
                    submenus.press(descriptor)
                  else
                    props.invoke(descriptor)
                  end
                end
                else nil,
            }
            if not descriptor.submenu then
              return face
            end
            -- The column is what the submenu is placed against, so a press on the row does not dismiss it.
            return c.Column {
              key = row.key,
              face,
              if opened and open then submenu(opened) else nil,
            }
          end),
        },
    },
  }
end)

-- The face of the first action that runs, which takes keyboard focus for the list, or nil while the panel does not show
-- one.
function actionList.first(panel: uiHost.Panel, snapshot: Snapshot): uiHost.Node?
  for _, row in rows.rows(snapshot) do
    if row.kind == 'action' and row.descriptor.enabled then
      return panel:find('actions/' .. row.key .. '/face')
    end
  end
  return nil
end

return actionList
