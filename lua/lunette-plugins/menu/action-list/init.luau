-- The registered menu actions as a list to press: a heading for each group, and a row for each action. The wrist menu and
-- the menu panel show the same list, so an action registered with the menu service reaches both.
local ui = require '@lunette-plugins/ui/react'
local menu = require '@lunette-contracts/menu'
local uiHost = require '@lunette-contracts/ui-host'
local rows = require '@self/private/rows'

local actionList = {}

export type Snapshot = rows.Snapshot

export type Props = {
  read snapshot: ui.Store<Snapshot>,
  read invoke: (menu.Descriptor) -> (),
}

-- Scrolls when it is longer than the space its panel gives it, so it sits directly in a panel of a fixed height.
actionList.List = ui.component('MenuActionList', function(props: Props): ui.Child
  local c = ui.useComponents()
  local list = rows.rows(ui.useStore(props.snapshot))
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
            return c.ListRow {
              key = row.key,
              title = row.title,
              trailing = row.trailing,
              selected = descriptor.selected,
              disabledReason = descriptor.disabledReason,
              onActivate = if descriptor.enabled
                then function(): ()
                  props.invoke(descriptor)
                end
                else nil,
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
